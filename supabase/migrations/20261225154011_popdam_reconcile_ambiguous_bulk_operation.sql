-- popcre/shared-db#7351 — reconcile ambiguous PopDAM bulk operations.
--
-- Owner request (Albert, 2026-12-01): "how do we fix the old stuck PopDAM job
-- and prevent that from ever happening again?"
--
-- update_bulk_operation marks an external_job 'ambiguous_submission' when a
-- submission lease expires before a provider_batch_id is saved, and then refuses
-- every clear, so a replay can never double-bill. That protection had no exit:
-- ai-tag-untagged has been stuck since 2026-10-13.
--
-- An idless ai-tag-untagged submission can be retired when the revision matches
-- and every asset on its pending page was tagged after the ambiguity was recorded.
-- This proves the page no longer needs tagging. The original run is failed with
-- its cursor intact, and provider acceptance, billing and remaining pages are
-- unresolved. Age alone supplies no evidence about the provider.
-- The worker polls a bound provider ID and its acknowledgement requires the
-- matching revision and submitting lease. The prior job in the receipt is
-- audit data. Reconciliation neither applies results nor resubmits work.
--
-- Prevention: sweep_ambiguous_bulk_operations() applies the same rule to every
-- qualifying op every 15 minutes through pg_cron.

create or replace function public._reconcile_ambiguous_bulk_operation_core(
  p_op_key text,
  p_expected_revision bigint,
  p_reason text,
  p_actor text
) returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $fn$
declare
  v_all      jsonb;
  v_op       jsonb;
  v_job      jsonb;
  v_rev      bigint;
  v_prepared timestamptz;
  v_since    timestamptz;
  v_now      timestamptz := now();
  v_audit_run_id text;
  v_new      jsonb;
  v_msg      text;
begin
  if coalesce(btrim(p_op_key), '') = '' or p_expected_revision is null
     or coalesce(btrim(p_reason), '') = '' then
    return jsonb_build_object('ok', false, 'reason', 'missing_argument');
  end if;

  -- Match the bulk writers' lock order, including when called by the sweep.
  perform pg_advisory_xact_lock(hashtext('BULK_OPERATIONS'));
  select value into v_all from admin_config where key = 'BULK_OPERATIONS' for update;
  v_op := v_all -> p_op_key;
  if v_op is null or jsonb_typeof(v_op) <> 'object' then
    return jsonb_build_object('ok', false, 'reason', 'operation_not_found');
  end if;

  v_job := v_op -> 'external_job';
  if v_job is null or jsonb_typeof(v_job) <> 'object'
     or v_job ->> 'phase' is distinct from 'ambiguous_submission' then
    return jsonb_build_object('ok', false, 'reason', 'not_ambiguous_submission');
  end if;
  if coalesce(btrim(v_job ->> 'provider_batch_id'), '') <> '' then
    return jsonb_build_object('ok', false, 'reason', 'provider_batch_id_present');
  end if;

  v_rev := coalesce(nullif(v_op ->> 'state_revision', '')::bigint, 0);
  if v_rev <> p_expected_revision then
    return jsonb_build_object('ok', false, 'reason', 'revision_mismatch',
                              'state_revision', v_rev);
  end if;

  begin
    v_prepared := nullif(v_job ->> 'prepared_at', '')::timestamptz;
  exception when others then v_prepared := null;
  end;
  begin
    v_since := nullif(v_job ->> 'ambiguous_since', '')::timestamptz;
  exception when others then v_since := null;
  end;

  -- Other operations can require specific tagging or a different kind of result.
  if p_op_key <> 'ai-tag-untagged' or v_prepared is null or v_since is null
     or not isfinite(v_prepared) or v_since < v_prepared or v_since >= v_now
     or jsonb_typeof(v_job -> 'items') is distinct from 'array' then
    return jsonb_build_object('ok', false, 'reason', 'not_provable',
                              'state_revision', v_rev);
  end if;

  if jsonb_array_length(v_job -> 'items') = 0 or exists (
    select 1
      from jsonb_array_elements(v_job -> 'items') i
      left join public.assets a
        on a.id = case when pg_input_is_valid(i ->> 'asset_id', 'uuid')
                       then (i ->> 'asset_id')::uuid end
       and a.status = 'tagged'
       and a.ai_tagged_at > v_since
       and a.ai_tagged_at <= v_now
     where a.id is null
  ) then
    return jsonb_build_object('ok', false, 'reason', 'not_provable',
                              'state_revision', v_rev);
  end if;

  v_msg := format('Ambiguous submission retired for run %s: pending page already tagged. %s',
                  coalesce(v_op ->> 'run_id', '(unknown)'), p_reason);
  -- Give this audit event its own identity so an existing run outcome stays immutable.
  v_audit_run_id := 'reconciled_ambiguous:' || gen_random_uuid()::text;
  v_new := (v_op - 'external_job' - 'interruption_reason_code')
           || jsonb_build_object(
                'status', 'failed',
                'error', v_msg,
                'state_revision', v_rev + 1,
                'updated_at', v_now,
                'reconciled_ambiguous', jsonb_build_object(
                  'reconciled_at', v_now,
                  'basis', 'items_proven_tagged',
                  'reason', p_reason,
                  'actor', p_actor,
                  'audit_run_id', v_audit_run_id,
                  'prior_run_id', v_op -> 'run_id',
                  'prior_status', v_op -> 'status',
                  'prior_state_revision', v_rev,
                  'prior_external_job', v_job));

  update admin_config
     set value = jsonb_set(value, array[p_op_key], v_new),
         updated_at = v_now
   where key = 'BULK_OPERATIONS';

  insert into public.bulk_operation_runs
    (operation, run_id, status, stage, error, reason_code, progress,
     started_at, ended_at, source_status)
  values
    (p_op_key,
     v_audit_run_id,
     'failed', 'reconciled_ambiguous', v_msg, 'reconciled_ambiguous',
     case when jsonb_typeof(v_op -> 'progress') = 'object' then v_op -> 'progress'
          else '{}'::jsonb end,
     v_now, v_now,
     nullif(btrim(v_op ->> 'status'), ''));
  if not found then
    raise exception 'Ambiguous submission reconciliation audit was not written for %', p_op_key;
  end if;

  return jsonb_build_object('ok', true, 'basis', 'items_proven_tagged',
                            'state_revision', v_rev + 1, 'status', 'failed');
end;
$fn$;

revoke all on function public._reconcile_ambiguous_bulk_operation_core(text, bigint, text, text)
  from public, anon, authenticated, service_role;

create or replace function public.reconcile_ambiguous_bulk_operation(
  p_op_key text,
  p_expected_revision bigint,
  p_reason text
) returns jsonb
language sql
volatile
security definer
set search_path = public, pg_temp
as $fn$
  select public._reconcile_ambiguous_bulk_operation_core(
    p_op_key, p_expected_revision, p_reason, 'rpc:' || current_user);
$fn$;

revoke all on function public.reconcile_ambiguous_bulk_operation(text, bigint, text)
  from public, anon, authenticated;
grant execute on function public.reconcile_ambiguous_bulk_operation(text, bigint, text)
  to service_role;

create or replace function public.sweep_ambiguous_bulk_operations()
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $fn$
declare
  r record;
  v_out jsonb := '[]'::jsonb;
  v_res jsonb;
begin
  for r in
    select e.key as op_key,
           coalesce(nullif(e.value ->> 'state_revision', '')::bigint, 0) as rev
      from admin_config c, jsonb_each(c.value) e
     where c.key = 'BULK_OPERATIONS'
       and jsonb_typeof(e.value) = 'object'
       and e.value -> 'external_job' ->> 'phase' = 'ambiguous_submission'
       and coalesce(btrim(e.value -> 'external_job' ->> 'provider_batch_id'), '') = ''
  loop
    v_res := public._reconcile_ambiguous_bulk_operation_core(
      r.op_key, r.rev, 'automatic sweep', 'sweep');
    v_out := v_out || jsonb_build_array(jsonb_build_object('op_key', r.op_key) || v_res);
  end loop;
  return jsonb_build_object('ok', true, 'results', v_out);
end;
$fn$;

revoke all on function public.sweep_ambiguous_bulk_operations()
  from public, anon, authenticated;
grant execute on function public.sweep_ambiguous_bulk_operations() to service_role;

do $cron$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(j.jobid) from cron.job j
     where j.jobname = 'popdam-ambiguous-bulk-op-sweep';
    perform cron.schedule('popdam-ambiguous-bulk-op-sweep', '*/15 * * * *',
      $job$select public.sweep_ambiguous_bulk_operations()$job$);
  end if;
end;
$cron$;
