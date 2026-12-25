-- popcre/shared-db#8269, u2giants/popdam3#2201.
-- Part 1 rolls back. Part 2 races two real sessions, so its synthetic entries commit and
-- are removed again at the end.
begin;

do $grants$
declare
  f constant text := 'public.purge_finished_single_tag_operations(interval)';
begin
  if has_function_privilege('anon', f, 'execute')
     or has_function_privilege('authenticated', f, 'execute')
     or not has_function_privilege('service_role', f, 'execute') then
    raise exception 'grants drifted: only service_role may purge';
  end if;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if (select count(*) from cron.job
         where jobname = 'popdam-purge-finished-single-tag-jobs' and schedule = '45 3 * * *'
           and command like '%purge_finished_single_tag_operations()%') <> 1 then
      raise exception 'daily purge is not scheduled exactly once';
    end if;
  end if;
end;
$grants$;

create temp table purge_case (name text primary key, op_key text, gone boolean, state jsonb) on commit drop;

insert into purge_case
select c.name, 'ai-tag-single-00000000-0000-4000-8000-' || lpad((row_number() over ())::text, 12, '0'),
       c.gone,
       jsonb_build_object('status', 'completed', 'state_revision', 4,
                          'updated_at', now() - interval '15 days') || c.patch
from (values
  ('completed',          true,  '{}'::jsonb),
  ('failed',             true,  '{"status":"failed"}'),
  ('user stop',          true,  '{"status":"interrupted","interruption_reason_code":"user_stop"}'),
  ('null attempt',       true,  '{"meta_tag_attempt":null}'),
  ('zulu date',          true,  '{"updated_at":"2026-01-02T03:04:05.678Z"}'),
  ('recent',             false, jsonb_build_object('updated_at', now() - interval '13 days')),
  ('running',            false, '{"status":"running"}'),
  ('queued',             false, '{"status":"queued"}'),
  ('idle',               false, '{"status":"idle"}'),
  ('unknown status',     false, '{"status":"archived"}'),
  ('null status',        false, '{"status":null}'),
  ('provider pointer',   false, '{"status":"interrupted","external_job":{"phase":"pending","provider_batch_id":"b1"}}'),
  ('null provider job',  false, '{"external_job":null}'),
  ('leased',             false, '{"status":"failed","external_job":{"phase":"submitting","submission_owner":"w"}}'),
  ('top-level lease',    false, '{"submission_owner":"w"}'),
  ('ambiguous',          false, '{"status":"failed","external_job":{"phase":"ambiguous_submission"}}'),
  ('ambiguous mark',     false, '{"ambiguous_since":"2026-01-02T03:04:05Z"}'),
  ('reconciled',         false, '{"status":"failed","reconciled_ambiguous":{"basis":"x"}}'),
  ('lost submission',    false, '{"status":"interrupted","lost_submission":{"count":1}}'),
  ('unfinished attempt', false, '{"status":"failed","meta_tag_attempt":{"method_index":1}}'),
  ('null date',          false, '{"updated_at":null}'),
  ('empty date',         false, '{"updated_at":""}'),
  ('word date',          false, '{"updated_at":"yesterday"}'),
  ('epoch date',         false, '{"updated_at":"epoch"}'),
  ('impossible date',    false, '{"updated_at":"2026-02-31T00:00:00Z"}'),
  ('zone-less date',     false, '{"updated_at":"2026-01-02T03:04:05"}'),
  ('numeric date',       false, '{"updated_at":1767322800}'),
  ('future date',        false, jsonb_build_object('updated_at', now() + interval '400 days'))
) c(name, gone, patch);

insert into purge_case
select 'missing date', 'ai-tag-single-00000000-0000-4000-8000-0000000000aa', false, state - 'updated_at'
  from purge_case where name = 'completed'
union all
-- keys that only look like a one-picture job
select k, k, false, state
  from purge_case, unnest(array['ai-tag-all', 'ai-tag-single', 'ai-tag-single-', 'ai-tag-single-report',
    'ai-tag-single-00000000-0000-4000-8000-0000000000bb-x',
    'x-ai-tag-single-00000000-0000-4000-8000-0000000000cc']) k
 where name = 'completed'
union all
select 'not an object', 'ai-tag-single-00000000-0000-4000-8000-0000000000dd', false, '"completed"'::jsonb;

insert into public.admin_config (key, value, updated_at)
select 'BULK_OPERATIONS', jsonb_object_agg(op_key, state), now() - interval '1 hour' from purge_case
on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;

grant select on purge_case to service_role;
set local role service_role;

do $behaviour$
declare
  v_age     interval;
  v_before  jsonb;
  v_after   jsonb;
  v_removed integer;
  v_refused boolean;
  v_bad     text;
  r         jsonb;
begin
  select value into v_before from public.admin_config where key = 'BULK_OPERATIONS';

  foreach v_age in array array[interval '0', interval '-14 days', interval '23 hours 59 minutes', null] loop
    v_refused := false;
    begin
      perform public.purge_finished_single_tag_operations(v_age);
    exception when invalid_parameter_value then v_refused := true;
    end;
    if not v_refused then raise exception 'age % was accepted', v_age; end if;
  end loop;
  if (select value from public.admin_config where key = 'BULK_OPERATIONS') is distinct from v_before then
    raise exception 'a refused age changed the record';
  end if;

  v_removed := public.purge_finished_single_tag_operations();
  select value into v_after from public.admin_config where key = 'BULK_OPERATIONS';

  select string_agg(name, ', ') into v_bad from purge_case where gone = (v_after ? op_key);
  if v_bad is not null then raise exception 'wrong outcome for: %', v_bad; end if;
  select string_agg(name, ', ') into v_bad from purge_case
   where not gone and v_after -> op_key is distinct from state;
  if v_bad is not null then raise exception 'kept entries were altered: %', v_bad; end if;
  if v_removed <> (select count(*) from purge_case where gone) then
    raise exception 'returned % removed', v_removed;
  end if;
  if (select updated_at from public.admin_config where key = 'BULK_OPERATIONS') <> now() then
    raise exception 'the record was not stamped';
  end if;

  if public.purge_finished_single_tag_operations() <> 0 then
    raise exception 'a second run removed something';
  end if;

  -- a guarded save made against the removed entry's old revision is refused
  r := public.update_bulk_operation((select op_key from purge_case where name = 'completed'),
         '{"status":"running"}'::jsonb, null, 4);
  if (r ->> 'ok')::boolean is distinct from false or r ->> 'reason' is distinct from 'revision_conflict' then
    raise exception 'stale save after removal was not refused: %', r;
  end if;
  -- a guarded save on a kept entry still matches its revision
  r := public.update_bulk_operation((select op_key from purge_case where name = 'running'),
         '{"status":"running","cursor":1}'::jsonb, null, 4);
  if (r ->> 'ok')::boolean is distinct from true or r ->> 'state_revision' is distinct from '5' then
    raise exception 'a kept entry lost its revision: %', r;
  end if;
end;
$behaviour$;

reset role;
delete from public.admin_config where key = 'BULK_OPERATIONS';
do $absent$
begin
  if public.purge_finished_single_tag_operations() <> 0 then raise exception 'absent record not handled'; end if;
end;
$absent$;

rollback;

-- ---------------------------------------------------------------------------------------
-- Part 2. A save and the removal at the same moment: both changes must survive.
-- ---------------------------------------------------------------------------------------
select 'ai-tag-single-' || gen_random_uuid() as old1, 'ai-tag-single-' || gen_random_uuid() as old2,
       'purge-race-' || gen_random_uuid() as save1, 'purge-race-' || gen_random_uuid() as save2 \gset
\setenv PURGE_SAVE1 :save1

select set_config('purge.old1', :'old1', false), set_config('purge.old2', :'old2', false),
       set_config('purge.save1', :'save1', false), set_config('purge.save2', :'save2', false);

insert into public.admin_config (key, value, updated_at) values ('BULK_OPERATIONS', '{}'::jsonb, now())
on conflict (key) do nothing;
select public.update_bulk_operation(:'old1',
  '{"status":"completed","updated_at":"2026-01-02T03:04:05Z"}'::jsonb) is not null as seeded;

-- Race A: another session has saved but not committed when the removal starts.
\! (psql -v ON_ERROR_STOP=1 -q --no-psqlrc -c "begin; select public.update_bulk_operation('$PURGE_SAVE1', jsonb_build_object('status', 'running', 'cursor', 7)) is not null; select pg_sleep(4); commit;" >/dev/null 2>&1 &)

do $race_a$
declare
  v_start timestamptz := clock_timestamp();
  v jsonb;
begin
  -- wait until the other session really holds the lock, so this can never pass by luck
  while not exists (select 1 from pg_locks
                     where locktype = 'advisory' and granted and pid <> pg_backend_pid()
                       and ((classid::bigint << 32) | objid::bigint) = hashtext('BULK_OPERATIONS')::bigint) loop
    if clock_timestamp() > v_start + interval '20 seconds' then
      raise exception 'the racing save never took the lock';
    end if;
    perform pg_sleep(0.05);
  end loop;
  select value into v from public.admin_config where key = 'BULK_OPERATIONS';
  if v ? current_setting('purge.save1') then raise exception 'race A did not overlap'; end if;
  if public.purge_finished_single_tag_operations() < 1 then raise exception 'race A removed nothing'; end if;
  select value into v from public.admin_config where key = 'BULK_OPERATIONS';
  if v ? current_setting('purge.old1') then raise exception 'race A kept the old entry'; end if;
  if v -> current_setting('purge.save1') ->> 'cursor' is distinct from '7' then
    raise exception 'race A lost the save';
  end if;
end;
$race_a$;

-- Race B: the removal has run but not committed when another session saves.
select public.update_bulk_operation(:'old2',
  '{"status":"completed","updated_at":"2026-01-02T03:04:05Z"}'::jsonb) is not null as seeded;
\! (psql -v ON_ERROR_STOP=1 -q --no-psqlrc -c "begin; select public.purge_finished_single_tag_operations(); select pg_sleep(4); commit;" >/dev/null 2>&1 &)

do $race_b$
declare
  v_start timestamptz := clock_timestamp();
  v jsonb;
begin
  while not exists (select 1 from pg_locks
                     where locktype = 'advisory' and granted and pid <> pg_backend_pid()
                       and ((classid::bigint << 32) | objid::bigint) = hashtext('BULK_OPERATIONS')::bigint) loop
    if clock_timestamp() > v_start + interval '20 seconds' then
      raise exception 'the racing removal never took the lock';
    end if;
    perform pg_sleep(0.05);
  end loop;
  select value into v from public.admin_config where key = 'BULK_OPERATIONS';
  if not v ? current_setting('purge.old2') then raise exception 'race B did not overlap'; end if;
  perform public.update_bulk_operation(current_setting('purge.save2'), '{"status":"running","cursor":9}'::jsonb);
  select value into v from public.admin_config where key = 'BULK_OPERATIONS';
  if v ? current_setting('purge.old2') then raise exception 'race B brought the removed entry back'; end if;
  if v -> current_setting('purge.save2') ->> 'cursor' is distinct from '9'
     or v -> current_setting('purge.save1') ->> 'cursor' is distinct from '7' then
    raise exception 'race B lost a save';
  end if;
end;
$race_b$;

update public.admin_config set value = value - array[:'old1', :'old2', :'save1', :'save2']
 where key = 'BULK_OPERATIONS';
