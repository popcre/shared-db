-- Contract test for crm.meeting_judgment (u2giants/popcrm-web#178): only the
-- worker writes, staff who can read Meetings can read, and only the three
-- verdicts are accepted. All fixture changes are rolled back.

begin;

do $$
declare
  v_runner text := current_user;
  v_profile uuid;
  v_auth uuid;
  v_case record;
  v_seen int;
begin
  if not (select relrowsecurity from pg_class where oid = 'crm.meeting_judgment'::regclass) then
    raise exception 'row security must be on';
  end if;
  if has_table_privilege('anon', 'crm.meeting_judgment', 'select')
     or has_table_privilege('authenticated', 'crm.meeting_judgment', 'insert')
     or has_table_privilege('authenticated', 'crm.meeting_judgment', 'update')
     or has_table_privilege('authenticated', 'crm.meeting_judgment', 'delete')
     or not has_table_privilege('authenticated', 'crm.meeting_judgment', 'select')
     or not has_table_privilege('service_role', 'crm.meeting_judgment', 'insert')
     or not has_table_privilege('service_role', 'crm.meeting_judgment', 'update') then
    raise exception 'only the worker may write, and only signed-in staff may read';
  end if;

  perform set_config('role', 'service_role', true);
  insert into crm.meeting_judgment (meeting_id, verdict, reason, decided_by)
  values ('contract-test-meeting', 'unsure', 'contract test', 'contract test');
  begin
    insert into crm.meeting_judgment (meeting_id, verdict, reason, decided_by)
    values ('contract-test-meeting-2', 'maybe', 'contract test', 'contract test');
    raise exception 'an unknown verdict was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into crm.meeting_judgment (meeting_id, verdict, reason, decided_by)
    values ('contract-test-meeting-2', 'keep', repeat('x', 201), 'contract test');
    raise exception 'a long reason was accepted';
  exception when check_violation then null;
  end;
  perform set_config('role', v_runner, true);

  select p.id, p.auth_user_id into v_profile, v_auth
  from app.profile p
  where p.status = 'active' and p.auth_user_id is not null
  order by p.created_at, p.id limit 1;
  if v_profile is null then
    raise exception 'fixture requires one active authenticated profile';
  end if;

  for v_case in
    select * from (values
      ('staff with CRM access', true, 1),
      ('staff without CRM access', false, 0)
    ) as t(who, crm_access, rows_seen)
  loop
    delete from app.user_role where profile_id = v_profile;
    delete from app.app_access where profile_id = v_profile and app = 'crm';
    if v_case.crm_access then
      insert into app.app_access (profile_id, app) values (v_profile, 'crm');
    end if;
    perform set_config('request.jwt.claim.sub', v_auth::text, true);
    perform set_config('role', 'authenticated', true);
    select count(*) into v_seen from crm.meeting_judgment where meeting_id = 'contract-test-meeting';
    perform set_config('role', v_runner, true);
    if v_seen <> v_case.rows_seen then
      raise exception '% saw % rows, expected %', v_case.who, v_seen, v_case.rows_seen;
    end if;
  end loop;
end $$;

rollback;
