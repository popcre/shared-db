-- Disposable test database only. The rollback keeps the supplied fixture local.
begin;
do $$
declare
  k constant text := 'tag-popsg-files';
  old_state jsonb := '{"run_id":"old","status":"interrupted","state_revision":459,"cursor":"saved","params":{"rebuild":true},"progress":{"processed":91760},"started_at":"2026-12-25T00:00:00Z","requested_by":"fixture","error":"paused"}';
  resumed jsonb := (old_state - 'error') || '{"run_id":"new","status":"running","updated_at":"2026-12-31T20:00:00Z"}';
  stopped jsonb;
  r jsonb;
begin
  if has_function_privilege('authenticated','public.update_popsg_tag_run(text,jsonb,text,bigint,text)','execute')
     or has_function_privilege('anon','public.update_popsg_tag_run(text,jsonb,text,bigint,text)','execute') then
    raise exception 'unprivileged access';
  end if;
  insert into public.admin_config(key,value,updated_at) values ('BULK_OPERATIONS',jsonb_build_object(k,old_state),now())
    on conflict(key) do update set value=excluded.value;
  if public.update_popsg_tag_run(k,resumed,'interrupted',459,'stale')->>'reason' is distinct from 'run_conflict'
     or public.update_popsg_tag_run(k,resumed,'interrupted',458,'old')->>'reason' is distinct from 'revision_conflict'
     or public.update_popsg_tag_run(k,resumed || '{"cursor":"forged"}','interrupted',459,'old')->>'reason' is distinct from 'checkpoint_conflict'
     or public.update_popsg_tag_run(k,resumed || '{"progress":{}}','interrupted',459,'old')->>'reason' is distinct from 'checkpoint_conflict'
  then raise exception 'stale or altered resume accepted'; end if;
  perform public.update_popsg_tag_run(k,resumed,'interrupted',459,'old');
  select value->k into r from public.admin_config where key='BULK_OPERATIONS';
  if r is distinct from (resumed || '{"state_revision":460}') then raise exception 'resume mismatch'; end if;
  stopped := r || '{"status":"interrupted","updated_at":"2026-12-31T20:01:00Z","error":"Stopped by user","interruption_reason_code":"user_stop"}';
  if public.update_popsg_tag_run(k,stopped,'running',459,'new')->>'reason' is distinct from 'revision_conflict'
     or public.update_popsg_tag_run(k,stopped || '{"run_id":"old"}','running',460,'old')->>'reason' is distinct from 'run_conflict'
  then raise exception 'stale stop accepted'; end if;
  perform public.update_popsg_tag_run(k,stopped,'running',460,'new');
  select value->k into r from public.admin_config where key='BULK_OPERATIONS';
  if r is distinct from (stopped || '{"state_revision":461}') then raise exception 'stop mismatch'; end if;
end $$;
rollback;
