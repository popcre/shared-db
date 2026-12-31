-- Contract tests for api.crm_route_sender_backlog, api.crm_rename_division and
-- api.crm_delete_department (u2giants/popcrm-web#104, #8445).
-- The concurrent delete case is in crm_delete_department_race.sh.
-- All fixture changes are rolled back.

begin;

do $$
declare
  v_runner text := current_user;
  v_fn regprocedure;
  v_call text;
  v_profile uuid;
  v_auth uuid;
  v_co uuid;
  v_other_co uuid;
  v_dept uuid;
  v_dept2 uuid;
  v_foreign_dept uuid;
  v_contact uuid;
  v_program uuid;
  v_msg uuid;
  v_id uuid;
  v_result jsonb;
  v_state text;
  v_detail text;
  v_ref text;
  v_before text;
  v_after text;
begin
  -- refuses anonymous
  foreach v_fn in array array[
    'api.crm_route_sender_backlog(uuid,uuid)', 'api.crm_rename_division(text,text)',
    'api.crm_delete_department(uuid)']::regprocedure[]
  loop
    if has_function_privilege('anon', v_fn, 'EXECUTE')
       or has_function_privilege('public', v_fn, 'EXECUTE')
       or not has_function_privilege('authenticated', v_fn, 'EXECUTE') then
      raise exception 'refuses anonymous: wrong execute rights on %', v_fn;
    end if;
    if not exists (select 1 from pg_proc p where p.oid = v_fn and p.prosecdef
                     and 'search_path=""' = any(coalesce(p.proconfig, array[]::text[]))) then
      raise exception '% must run as its owner with a fixed search path', v_fn;
    end if;
  end loop;

  select p.id, p.auth_user_id into v_profile, v_auth
  from app.profile p
  where p.status = 'active' and p.auth_user_id is not null
    and not exists (select 1 from app.user_role ur where ur.profile_id = p.id and ur.revoked_at is null)
  order by p.created_at, p.id limit 1;
  if v_profile is null then
    raise exception 'fixture requires one role-less active authenticated profile';
  end if;

  insert into core.customer (name, company_type, status, customer_status)
    values ('8445 Co', 'customer', 'active', 'ACTIVE_CUSTOMER') returning id into v_co;
  insert into core.customer (name, company_type, status, customer_status)
    values ('8445 Other Co', 'customer', 'active', 'ACTIVE_CUSTOMER') returning id into v_other_co;
  insert into crm.department (company_id, name, division) values (v_co, '8445 A', '8445 Old') returning id into v_dept;
  insert into crm.department (company_id, name, division) values (v_co, '8445 B', '8445 Keep') returning id into v_dept2;
  insert into crm.department (company_id, name) values (v_other_co, '8445 C') returning id into v_foreign_dept;
  insert into crm.opportunity (external_source, external_id, company_id, name, division)
    values ('test-8445', '1', v_co, '8445 Program', '8445 Old') returning id into v_program;
  insert into crm.opportunity (external_source, external_id, company_id, name, division, status)
    values ('test-8445', '2', v_co, '8445 Archived', '8445 Old', 'archived');
  insert into core.contact (full_name) values ('8445 Contact') returning id into v_contact;
  insert into core.contact_company (contact_id, company_id, relationship_type, is_primary)
    values (v_contact, v_co, 'buyer', true);

  insert into crm.email_message
    (external_source, external_id, subject, company_id, sender, department_id, opportunity_id, routing_status, routing_method)
  select 'test-8445', x.subject, x.subject, x.company_id, x.sender, x.department_id, x.opportunity_id, x.routing_status, x.routing_method
  from (values
    ('8445 chosen',         v_co,       'a_b%c@example.com', null::uuid, null::uuid, 'COMPANY_ONLY', 'AI'),
    ('8445 same',           v_co,       'A_B%C@Example.com', null,       null,       'COMPANY_ONLY', 'AI'),
    ('8445 no status',      v_co,       'a_b%c@example.com', null,       null,       null,           null),
    ('8445 wildcard',       v_co,       'aXbYYc@example.com', null,      null,       'COMPANY_ONLY', 'AI'),
    ('8445 skipped',        v_co,       'a_b%c@example.com', null,       null,       'SKIPPED',      'AI'),
    ('8445 program',        v_co,       'a_b%c@example.com', null,       v_program,  'ROUTED',       'AI'),
    ('8445 has department', v_co,       'a_b%c@example.com', v_dept2,    null,       'COMPANY_DEPT', 'AI'),
    ('8445 other customer', v_other_co, 'a_b%c@example.com', null,       null,       'COMPANY_ONLY', 'AI'),
    ('8445 blank 1',        v_co,       ' ',                 null,       null,       'COMPANY_ONLY', 'AI'),
    ('8445 blank 2',        v_co,       ' ',                 null,       null,       'COMPANY_ONLY', 'AI')
  ) as x(subject, company_id, sender, department_id, opportunity_id, routing_status, routing_method);
  select id into v_msg from crm.email_message where subject = '8445 chosen';

  -- refuses a reader
  delete from app.user_role where profile_id = v_profile;
  delete from app.app_access where profile_id = v_profile and app = 'crm';
  insert into app.app_access (profile_id, app) values (v_profile, 'crm');
  perform set_config('request.jwt.claim.sub', v_auth::text, true);
  foreach v_call in array array[
    format('select api.crm_route_sender_backlog(%L, %L)', v_msg, v_dept),
    'select api.crm_rename_division(''8445 Old'', ''8445 New'')',
    format('select api.crm_delete_department(%L)', v_dept)]
  loop
    v_state := null;
    perform set_config('role', 'authenticated', true);
    begin execute v_call; exception when others then v_state := sqlstate; end;
    perform set_config('role', v_runner, true);
    if v_state is distinct from '42501' then
      raise exception 'refuses a reader: % gave %', v_call, coalesce(v_state, 'SUCCESS');
    end if;
  end loop;

  -- needs the role and CRM access together, for each writing role and with no or a closed access row
  foreach v_ref in array array['sales', 'licensing'] loop
    delete from app.user_role where profile_id = v_profile;
    insert into app.user_role (profile_id, role_id) select v_profile, id from app.role where slug::text = v_ref;
    if not found then raise exception 'fixture requires the % role', v_ref; end if;
    delete from app.app_access where profile_id = v_profile and app = 'crm';
    if v_ref = 'sales' then
      insert into app.app_access (profile_id, app, revoked_at) values (v_profile, 'crm', now());
    end if;
    foreach v_call in array array[
      format('select api.crm_route_sender_backlog(%L, %L)', v_msg, v_dept),
      'select api.crm_rename_division(''8445 Old'', ''8445 New'')',
      format('select api.crm_delete_department(%L)', v_dept)]
    loop
      v_state := null;
      perform set_config('role', 'authenticated', true);
      begin execute v_call; exception when others then v_state := sqlstate; end;
      perform set_config('role', v_runner, true);
      if v_state is distinct from '42501' then
        raise exception 'needs the role and CRM access together: %, % gave %', v_ref, v_call, coalesce(v_state, 'SUCCESS');
      end if;
    end loop;
  end loop;

  -- renaming a division and deleting a department are for administrators (#8579)
  delete from app.app_access where profile_id = v_profile and app = 'crm';
  insert into app.app_access (profile_id, app) values (v_profile, 'crm');
  foreach v_ref in array array['licensing', 'sales_assistant', 'sales'] loop
    delete from app.user_role where profile_id = v_profile;
    insert into app.user_role (profile_id, role_id) select v_profile, id from app.role where slug::text = v_ref;
    foreach v_call in array array[
      'select api.crm_rename_division(''8445 Old'', ''8445 New'')',
      format('select api.crm_delete_department(%L)', v_foreign_dept)]
    loop
      v_state := null;
      perform set_config('role', 'authenticated', true);
      begin execute v_call; exception when others then v_state := sqlstate; end;
      perform set_config('role', v_runner, true);
      if v_state is distinct from '42501' then
        raise exception 'for administrators: %, % gave %', v_ref, v_call, coalesce(v_state, 'SUCCESS');
      end if;
    end loop;
  end loop;

  -- the routing command below runs as one person with the sales role and CRM access

  -- refuses a foreign department, a missing one, and a missing message
  select string_agg(e::text, '|' order by e.id) into v_before from crm.email_message e where e.subject like '8445 %';
  foreach v_call in array array[
    format('23514 select api.crm_route_sender_backlog(%L, %L)', v_msg, v_foreign_dept),
    format('P0002 select api.crm_route_sender_backlog(%L, %L)', v_msg, gen_random_uuid()),
    format('P0002 select api.crm_route_sender_backlog(%L, %L)', gen_random_uuid(), v_dept),
    format('22023 select api.crm_route_sender_backlog(%L, null)', v_msg)]
  loop
    v_state := null;
    perform set_config('role', 'authenticated', true);
    begin execute substr(v_call, 7); exception when others then v_state := sqlstate; end;
    perform set_config('role', v_runner, true);
    if v_state is distinct from left(v_call, 5) then
      raise exception 'refuses a foreign department: % gave %', v_call, coalesce(v_state, 'SUCCESS');
    end if;
  end loop;
  select string_agg(e::text, '|' order by e.id) into v_after from crm.email_message e where e.subject like '8445 %';
  if v_after is distinct from v_before then
    raise exception 'a refused routing changed mail';
  end if;

  -- treats wildcards as text; leaves excluded mail untouched
  select string_agg(e::text, '|' order by e.id) into v_before from crm.email_message e
    where e.subject like '8445 %' and e.subject not in ('8445 chosen', '8445 same', '8445 no status');
  perform set_config('role', 'authenticated', true);
  v_result := api.crm_route_sender_backlog(v_msg, v_dept);
  perform set_config('role', v_runner, true);
  if v_result is distinct from '{"message": 1, "others": 2}'::jsonb then
    raise exception 'routing returned %', v_result;
  end if;
  if (select count(*) from crm.email_message e
      where e.subject in ('8445 chosen', '8445 same', '8445 no status')
        and e.company_id = v_co and e.department_id = v_dept and e.opportunity_id is null
        and e.routing_status = 'COMPANY_DEPT' and e.routing_method = 'MANUAL') <> 3 then
    raise exception 'routing did not file the sender''s mail as a manual department choice';
  end if;
  select string_agg(e::text, '|' order by e.id) into v_after from crm.email_message e
    where e.subject like '8445 %' and e.subject not in ('8445 chosen', '8445 same', '8445 no status');
  if v_after is distinct from v_before then
    raise exception 'treats wildcards as text / leaves excluded mail untouched: other mail changed';
  end if;

  -- a changed department clears the program of the chosen message
  select id into v_id from crm.email_message where subject = '8445 program';
  perform set_config('role', 'authenticated', true);
  v_result := api.crm_route_sender_backlog(v_id, v_dept);
  perform set_config('role', v_runner, true);
  if v_result is distinct from '{"message": 1, "others": 0}'::jsonb
     or not exists (select 1 from crm.email_message where id = v_id and department_id = v_dept
                      and opportunity_id is null and routing_status = 'COMPANY_DEPT') then
    raise exception 'a changed department must clear the program, got %', v_result;
  end if;

  -- a message already in the department keeps its program
  update crm.email_message set opportunity_id = v_program, routing_status = 'ROUTED' where id = v_id;
  perform set_config('role', 'authenticated', true);
  v_result := api.crm_route_sender_backlog(v_id, v_dept);
  perform set_config('role', v_runner, true);
  if v_result is distinct from '{"message": 0, "others": 0}'::jsonb
     or not exists (select 1 from crm.email_message where id = v_id and opportunity_id = v_program) then
    raise exception 'an unchanged department must change nothing, got %', v_result;
  end if;

  -- a message without a sender files only itself
  select id into v_id from crm.email_message where subject = '8445 blank 1';
  perform set_config('role', 'authenticated', true);
  v_result := api.crm_route_sender_backlog(v_id, v_dept);
  perform set_config('role', v_runner, true);
  if v_result is distinct from '{"message": 1, "others": 0}'::jsonb then
    raise exception 'a blank sender must not sweep, got %', v_result;
  end if;

  -- the two commands below run as an administrator
  delete from app.user_role where profile_id = v_profile;
  insert into app.user_role (profile_id, role_id) select v_profile, id from app.role where slug = 'administrator';
  if not found then raise exception 'fixture requires the administrator role'; end if;

  -- refuses a blank or equal rename
  foreach v_call in array array[
    'select api.crm_rename_division('''', ''8445 New'')', 'select api.crm_rename_division(null, ''8445 New'')',
    'select api.crm_rename_division(''8445 Old'', ''  '')', 'select api.crm_rename_division(''8445 Old'', null)',
    'select api.crm_rename_division(''8445 Old'', '' 8445 Old '')']
  loop
    v_state := null;
    perform set_config('role', 'authenticated', true);
    begin execute v_call; exception when others then v_state := sqlstate; end;
    perform set_config('role', v_runner, true);
    if v_state is distinct from '22023' then
      raise exception 'refuses a blank or equal rename: % gave %', v_call, coalesce(v_state, 'SUCCESS');
    end if;
  end loop;

  perform set_config('role', 'authenticated', true);
  v_result := api.crm_rename_division('8445 Old', ' 8445 New ');
  perform set_config('role', v_runner, true);
  if v_result is distinct from '{"departments": 1, "programs": 2}'::jsonb
     or exists (select 1 from crm.department where division = '8445 Old')
     or exists (select 1 from crm.opportunity where division = '8445 Old')
     or not exists (select 1 from crm.department where id = v_dept and division = '8445 New')
     or not exists (select 1 from crm.department where id = v_dept2 and division = '8445 Keep') then
    raise exception 'rename changed the wrong records, returned %', v_result;
  end if;

  -- a department in use is refused with its count, for each of the six links
  foreach v_ref in array array['contacts', 'programs', 'emails', 'meetings', 'notes', 'tasks'] loop
    insert into crm.department (company_id, name) values (v_co, '8445 used by ' || v_ref) returning id into v_dept2;
    case v_ref
      when 'contacts' then update core.contact_company set crm_department_id = v_dept2 where contact_id = v_contact;
      when 'programs' then update crm.opportunity set department_id = v_dept2 where name = '8445 Archived';
      when 'emails'   then update crm.email_message set department_id = v_dept2 where subject = '8445 skipped';
      when 'meetings' then insert into crm.meeting_note (external_source, external_id, title, company_id, department_id)
        values ('test-8445', '1', '8445', v_co, v_dept2);
      when 'notes'    then insert into crm.note (body, department_id) values ('8445', v_dept2);
      when 'tasks'    then insert into crm.task (title, department_id) values ('8445', v_dept2);
    end case;
    v_state := null;
    v_detail := null;
    perform set_config('role', 'authenticated', true);
    begin
      perform api.crm_delete_department(v_dept2);
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate, v_detail = pg_exception_detail;
    end;
    perform set_config('role', v_runner, true);
    if v_state is distinct from '23503' then
      raise exception 'a department used by % was not refused: %', v_ref, coalesce(v_state, 'SUCCESS');
    end if;
    if v_detail::jsonb is distinct from
         '{"contacts":0,"programs":0,"emails":0,"meetings":0,"notes":0,"tasks":0}'::jsonb || jsonb_build_object(v_ref, 1)
       or not exists (select 1 from crm.department where id = v_dept2) then
      raise exception 'a department used by % was refused with the wrong counts: %', v_ref, v_detail;
    end if;
  end loop;

  -- an unused department is deleted; a missing one is an error, not a silent success
  delete from crm.email_message where subject = '8445 other customer';
  v_state := null;
  perform set_config('role', 'authenticated', true);
  perform api.crm_delete_department(v_foreign_dept);
  begin
    perform api.crm_delete_department(v_foreign_dept);
  exception when others then
    v_state := sqlstate;
  end;
  perform set_config('role', v_runner, true);
  if exists (select 1 from crm.department where id = v_foreign_dept) or v_state is distinct from 'P0002' then
    raise exception 'deleting an unused department failed, the second delete gave %', coalesce(v_state, 'SUCCESS');
  end if;

  -- a new link to departments must be added to the delete check
  if (select count(*) from pg_constraint where contype = 'f' and confrelid = 'crm.department'::regclass) <> 6 then
    raise exception 'the links to crm.department changed: update api.crm_delete_department';
  end if;
end;
$$;

rollback;
