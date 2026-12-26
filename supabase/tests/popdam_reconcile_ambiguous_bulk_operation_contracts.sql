-- popcre/shared-db#7351, #7353; released at once since u2giants/popdam3#2091. Every fixture write rolls back.
begin;

do $fixture$
declare
  v_ft text;
begin
  if to_regprocedure('public.reconcile_ambiguous_bulk_operation(text,bigint,text)') is null
     or to_regprocedure('public.sweep_ambiguous_bulk_operations()') is null then
    raise exception 'reconcile/sweep functions missing';
  end if;
  if has_function_privilege('anon', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute')
     or has_function_privilege('authenticated', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute')
     or has_function_privilege('authenticated', 'public.sweep_ambiguous_bulk_operations()', 'execute')
     or has_function_privilege('service_role', 'public._reconcile_ambiguous_bulk_operation_core(text,bigint,text,text)', 'execute')
     or not has_function_privilege('service_role', 'public.reconcile_ambiguous_bulk_operation(text,bigint,text)', 'execute') then
    raise exception 'grants drifted: only service_role may reconcile or sweep';
  end if;

  set local session_replication_role = replica;
  select e.enumlabel into v_ft from pg_enum e
   where e.enumtypid = to_regtype('public.file_type') order by e.enumsortorder limit 1;
  execute format(
    'insert into public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, status, ai_tagged_at)
     values (%L, %L, %L, %L, %L, now(), %L, %L), (%L, %L, %L, %L, %L, now(), %L, %L)',
    '00000000-0000-4000-8000-000000007351', 't.psd', 't/t.psd', v_ft, 'h1', 'tagged', '2026-01-02T00:00:00Z',
    '00000000-0000-4000-8000-000000007352', 'u.psd', 'u/u.psd', v_ft, 'h2', 'tagged', '2025-12-01T00:00:00Z');
  set local session_replication_role = origin;

  insert into public.admin_config (key, value, updated_at)
  values ('BULK_OPERATIONS', '{}'::jsonb, now())
  on conflict (key) do nothing;
  update public.admin_config set value = value || jsonb_build_object(
    'proven', jsonb_build_object('status','running','state_revision',5,'run_id','r1','cursor',0,
      'started_at','2026-01-01T00:00:00Z','updated_at', now(),
      'external_job', jsonb_build_object('phase','ambiguous_submission','page_cursor',0,'next_cursor',1,
        'prepared_at','2026-01-01T00:00:00Z','ambiguous_since', now(),
        'items', jsonb_build_array(jsonb_build_object('asset_id','00000000-0000-4000-8000-000000007351')))),
    'lost', jsonb_build_object('status','running','state_revision',7,'run_id','r2','cursor',4,'updated_at', now(),
      'meta_tag_attempt', jsonb_build_object('asset_id','x'), 'progress', jsonb_build_object('tagged',3),
      'external_job', jsonb_build_object('phase','ambiguous_submission','page_cursor',4,'next_cursor',5,
        'prepared_at','2026-01-01T00:00:00Z','ambiguous_since', now(),
        'items', jsonb_build_array(jsonb_build_object('asset_id','00000000-0000-4000-8000-000000007352')))),
    'swept', jsonb_build_object('status','interrupted','state_revision',9,'run_id','r3',
      'updated_at', now() - interval '2 hours',
      'external_job', jsonb_build_object('phase','ambiguous_submission','ambiguous_since', now())),
    'dead', jsonb_build_object('status','interrupted','state_revision',3,'run_id','r4',
      'updated_at', now() - interval '31 minutes',
      'external_job', jsonb_build_object('phase','pending','provider_batch_id','b1')),
    'recent', jsonb_build_object('status','interrupted','state_revision',3,'run_id','r5',
      'updated_at', now() - interval '5 minutes',
      'external_job', jsonb_build_object('phase','pending','provider_batch_id','b2')),
    'live', jsonb_build_object('status','running','state_revision',3,'run_id','r6',
      'updated_at', now() - interval '3 hours',
      'external_job', jsonb_build_object('phase','pending','provider_batch_id','b3')),
    'stopped_lost', jsonb_build_object('status','interrupted','interruption_reason_code','user_stop',
      'state_revision',3,'run_id','r8','updated_at', now() - interval '9 days',
      'external_job', jsonb_build_object('phase','ambiguous_submission')),
    'stopped', jsonb_build_object('status','interrupted','interruption_reason_code','user_stop',
      'state_revision',3,'run_id','r7','updated_at', now() - interval '9 days',
      'external_job', jsonb_build_object('phase','pending','provider_batch_id','b4'))
  ) where key = 'BULK_OPERATIONS';
end;
$fixture$;

set local role service_role;
do $behaviour$
declare
  r jsonb;
  op jsonb;
begin
  r := public.reconcile_ambiguous_bulk_operation('proven', 4, 'test');
  if r ->> 'reason' is distinct from 'revision_mismatch' then raise exception 'stale revision accepted: %', r; end if;
  r := public.reconcile_ambiguous_bulk_operation('live', 3, 'test');
  if r ->> 'reason' is distinct from 'not_releasable' then raise exception 'running provider job released: %', r; end if;
  r := public.reconcile_ambiguous_bulk_operation('recent', 3, 'test');
  if r ->> 'reason' is distinct from 'not_releasable' then raise exception 'recently stopped job released: %', r; end if;
  r := public.reconcile_ambiguous_bulk_operation('stopped', 3, 'test');
  if r ->> 'reason' is distinct from 'not_releasable' then raise exception 'user stop overridden: %', r; end if;

  -- proven: moves on past the page
  r := public.reconcile_ambiguous_bulk_operation('proven', 5, 'test');
  select value -> 'proven' into op from public.admin_config where key = 'BULK_OPERATIONS';
  if r ->> 'basis' is distinct from 'items_proven_tagged' or op ? 'external_job'
     or op ->> 'cursor' is distinct from '1'
     or op ->> 'interruption_reason_code' is distinct from 'lost_submission'
     or op ->> 'state_revision' is distinct from '6'
     or op -> 'reconciled_ambiguous' -> 'prior_external_job' ->> 'phase' is distinct from 'ambiguous_submission' then
    raise exception 'proven op state wrong: % %', r, op;
  end if;

  -- first loss: the same page again at once
  r := public.reconcile_ambiguous_bulk_operation('lost', 7, 'test');
  select value -> 'lost' into op from public.admin_config where key = 'BULK_OPERATIONS';
  if r ->> 'basis' is distinct from 'lost_retry' or op ? 'external_job'
     or op ->> 'cursor' is distinct from '4' or op ->> 'status' is distinct from 'interrupted'
     or op ->> 'interruption_reason_code' is distinct from 'lost_submission'
     or (op ->> 'next_auto_resume_at')::timestamptz > now() or op ? 'meta_tag_attempt' then
    raise exception 'first loss state wrong: % %', r, op;
  end if;
end;
$behaviour$;
reset role;

-- second loss of the same page: skipped, counted as failed, and the run continues
update public.admin_config set value = jsonb_set(value, '{lost}', (value -> 'lost') || jsonb_build_object(
  'status','running','external_job', jsonb_build_object('phase','ambiguous_submission','page_cursor',4,'next_cursor',5,
    'items', jsonb_build_array(jsonb_build_object('asset_id','00000000-0000-4000-8000-000000007352')))))
 where key = 'BULK_OPERATIONS';
do $second$
declare
  r jsonb;
  op jsonb;
begin
  r := public.reconcile_ambiguous_bulk_operation('lost', 8, 'test');
  select value -> 'lost' into op from public.admin_config where key = 'BULK_OPERATIONS';
  if r ->> 'basis' is distinct from 'lost_twice_skipped' or op ->> 'cursor' is distinct from '5'
     or op ? 'meta_tag_attempt' or op -> 'progress' ->> 'failed' is distinct from '1'
     or op -> 'progress' ->> 'tagged' is distinct from '3'
     or op ->> 'status' is distinct from 'interrupted' then
    raise exception 'second loss state wrong: % %', r, op;
  end if;
end;
$second$;

-- the scheduled sweep frees stopped operations and leaves live, recent and user-stopped ones
do $sweep$
declare
  v jsonb;
begin
  perform public.sweep_ambiguous_bulk_operations();
  select value into v from public.admin_config where key = 'BULK_OPERATIONS';
  if v -> 'swept' ? 'external_job' or v -> 'swept' ->> 'status' is distinct from 'failed'
     or (v -> 'swept' ->> 'updated_at')::timestamptz > now() - interval '1 hour'
     or v -> 'dead' ? 'external_job' or v -> 'dead' ->> 'status' is distinct from 'failed' then
    raise exception 'sweep left a stopped op held: %', v;
  end if;
  if not (v -> 'recent' ? 'external_job') or not (v -> 'live' ? 'external_job')
     or not (v -> 'stopped' ? 'external_job') or not (v -> 'stopped_lost' ? 'external_job') then
    raise exception 'sweep released a job it must leave alone';
  end if;
end;
$sweep$;

do $audit$
begin
  if exists (select 1 from public.bulk_operation_runs
              where operation in ('proven','lost') and run_id like '%:reconciled-ambiguous:%') then
    raise exception 'automatic resume recorded as a terminal run';
  end if;
  if (select count(*) from public.bulk_operation_runs
       where reason_code = 'reconciled_ambiguous' and operation in ('swept','dead') and status = 'failed'
         and run_id like '%:reconciled-ambiguous:%') <> 2 then
    raise exception 'audit rows missing';
  end if;
end;
$audit$;

rollback;
