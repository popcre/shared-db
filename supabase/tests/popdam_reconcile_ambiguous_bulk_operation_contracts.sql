-- popcre/shared-db#7351. Every fixture write rolls back.
begin;

do $fixture$
declare
  v_ft text;
  v_op jsonb;
begin
  if to_regprocedure('public.reconcile_ambiguous_bulk_operation(text,bigint,text)') is null
     or to_regprocedure('public.sweep_ambiguous_bulk_operations()') is null then
    raise exception 'reconcile/sweep functions missing';
  end if;
  if has_function_privilege('anon', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute')
     or has_function_privilege('authenticated', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute')
     or has_function_privilege('authenticated', 'public.sweep_ambiguous_bulk_operations()', 'execute')
     or has_function_privilege('service_role', 'public._reconcile_ambiguous_bulk_operation_core(text,bigint,text,text)', 'execute')
     or not has_function_privilege('service_role', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute')
     or not has_function_privilege('service_role', 'public.sweep_ambiguous_bulk_operations()', 'execute') then
    raise exception 'grants drifted: only service_role may reconcile or sweep';
  end if;

  set local session_replication_role = replica;
  select e.enumlabel into v_ft from pg_enum e
   where e.enumtypid = to_regtype('public.file_type') order by e.enumsortorder limit 1;
  execute format(
    'insert into public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, status, ai_tagged_at)
     values (%L, %L, %L, %L, %L, now(), %L, %L), (%L, %L, %L, %L, %L, now(), %L, %L)',
    '00000000-0000-4000-8000-000000007351', 't.psd', 't/t.psd', v_ft, 'h1', 'tagged', now() - interval '1 day',
    '00000000-0000-4000-8000-000000007352', 'u.psd', 'u/u.psd', v_ft, 'h2', 'tagged', now() - interval '55 days');
  set local session_replication_role = origin;

  -- Even a lookup that finds no operation must lock before reading the state row.
  perform public.reconcile_ambiguous_bulk_operation('test-missing-7351', 0, 'lock test');
  if not exists (
    select from pg_locks
     where pid = pg_backend_pid() and locktype = 'advisory' and granted
       and objsubid = 1
       and objid::bigint = (hashtext('BULK_OPERATIONS')::bigint & 4294967295)
  ) then
    raise exception 'reconciliation did not acquire the shared bulk-writer lock';
  end if;
  insert into public.admin_config (key, value, updated_at)
  values ('BULK_OPERATIONS', '{}'::jsonb, now())
  on conflict (key) do nothing;

  v_op := jsonb_build_object('status','interrupted','state_revision',5,'run_id','7351-run',
    'cursor',64,'started_at', now() - interval '60 days',
    'external_job', jsonb_build_object('phase','ambiguous_submission',
      'prepared_at',now() - interval '60 days','ambiguous_since',now() - interval '46 days',
      'items', jsonb_build_array(jsonb_build_object('asset_id','00000000-0000-4000-8000-000000007351'))));
  update public.admin_config set value = value || jsonb_build_object(
    'ai-tag-untagged', v_op,
    'ai-tag-all', v_op
  ) where key = 'BULK_OPERATIONS';

  insert into public.bulk_operation_runs (operation, run_id, status, started_at, reason_code)
  values ('ai-tag-untagged', '7351-run', 'interrupted', now() - interval '60 days', 'submission_interrupted');
end;
$fixture$;

do $unproven$
declare
  v_original jsonb;
  v_job jsonb;
  v_result jsonb;
begin
  select value -> 'ai-tag-untagged' into v_original from public.admin_config where key = 'BULK_OPERATIONS';
  for v_job in
    select v_original -> 'external_job' || jsonb_build_object('items', candidate.items)
      from (values
        ('[{"asset_id":"00000000-0000-4000-8000-000000007351"},{"asset_id":"00000000-0000-4000-8000-000000007352"}]'::jsonb),
        ('[{"asset_id":"00000000-0000-4000-8000-000000007351"},{}]'::jsonb),
        ('[{"asset_id":"00000000-0000-4000-8000-000000007351"},{"asset_id":"------------------------------------"}]'::jsonb),
        ('[]'::jsonb)) candidate(items)
  loop
    update public.admin_config set value = jsonb_set(value, '{ai-tag-untagged,external_job}', v_job)
      where key = 'BULK_OPERATIONS';
    v_result := public.reconcile_ambiguous_bulk_operation('ai-tag-untagged', 5, 'test');
    if v_result ->> 'reason' is distinct from 'not_provable' then
      raise exception 'incomplete evidence cleared an old job: %', v_result;
    end if;
    if (select value #> '{ai-tag-untagged,external_job}' from public.admin_config where key = 'BULK_OPERATIONS')
       is distinct from v_job then
      raise exception 'incomplete evidence changed the pending job';
    end if;
  end loop;

  update public.admin_config set value = jsonb_set(value, '{ai-tag-untagged,external_job}',
      v_original -> 'external_job' || '{"provider_batch_id":"test-bound-id"}'::jsonb)
    where key = 'BULK_OPERATIONS';
  v_result := public.reconcile_ambiguous_bulk_operation('ai-tag-untagged', 5, 'test');
  if v_result ->> 'reason' is distinct from 'provider_batch_id_present' then
    raise exception 'bound provider job cleared: %', v_result;
  end if;

  update public.admin_config set value = jsonb_set(value, '{ai-tag-untagged}', v_original)
    where key = 'BULK_OPERATIONS';
end;
$unproven$;

set local role service_role;
do $behaviour$
declare
  r jsonb;
  op jsonb;
begin
  r := public.reconcile_ambiguous_bulk_operation('ai-tag-untagged', 4, 'test');
  if r ->> 'reason' is distinct from 'revision_mismatch' then raise exception 'stale revision accepted: %', r; end if;

  r := public.sweep_ambiguous_bulk_operations();
  if not (r -> 'results') @> '[{"op_key":"ai-tag-untagged","ok":true,"basis":"items_proven_tagged"},
                              {"op_key":"ai-tag-all","ok":false,"reason":"not_provable"}]'::jsonb then
    raise exception 'sweep reported the wrong outcomes: %', r;
  end if;
  select value -> 'ai-tag-untagged' into op from public.admin_config where key = 'BULK_OPERATIONS';
  if op ? 'external_job' or op ->> 'status' is distinct from 'failed'
     or op ->> 'state_revision' is distinct from '6' or op ->> 'cursor' is distinct from '64'
     or op #>> '{reconciled_ambiguous,prior_external_job,phase}' is distinct from 'ambiguous_submission'
     or op #>> '{reconciled_ambiguous,prior_run_id}' is distinct from '7351-run' then
    raise exception 'reconciled op state wrong: %', op;
  end if;

  r := public.reconcile_ambiguous_bulk_operation('ai-tag-untagged', 5, 'retry');
  if r ->> 'reason' is distinct from 'not_ambiguous_submission' then
    raise exception 'already reconciled operation was accepted: %', r;
  end if;
end;
$behaviour$;
reset role;

do $audit$
declare
  v_audit_id text;
begin
  select value #>> '{ai-tag-untagged,reconciled_ambiguous,audit_run_id}' into v_audit_id
    from public.admin_config where key = 'BULK_OPERATIONS';
  if (select count(*) from public.bulk_operation_runs
       where reason_code = 'reconciled_ambiguous' and operation = 'ai-tag-untagged') <> 1
     or not exists (select from public.bulk_operation_runs
       where operation = 'ai-tag-untagged' and run_id = v_audit_id
         and status = 'failed' and not succeeded and reason_code = 'reconciled_ambiguous')
     or not exists (select from public.bulk_operation_runs
       where operation = 'ai-tag-untagged' and run_id = '7351-run'
         and status = 'interrupted' and reason_code = 'submission_interrupted') then
    raise exception 'audit missing or original run changed';
  end if;
end;
$audit$;

rollback;
