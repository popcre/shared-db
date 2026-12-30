-- Contract test for the owner rule "Who may add and change customers and contacts in CRM"
-- (docs/business-rules/customers-contacts-and-organizations.md, 2026-12-24).
-- Every function is called as each kind of user. All fixture changes are rolled back.

begin;

do $$
declare
  v_runner text := current_user;
  v_tag text := replace(gen_random_uuid()::text, '-', '');
  v_fn regprocedure;
  v_profile uuid;
  v_auth uuid;
  v_customer uuid;
  v_prospect uuid;
  v_dept uuid;
  v_contact uuid;
  v_domain uuid;
  v_case record;
  v_call record;
  v_sql text;
  v_state text;
  v_message text;
  v_before text;
  v_after text;
  v_snapshot text;
begin
  foreach v_fn in array array[
    'api.crm_update_customer(uuid,text,text,text,text,text,text,text,boolean)',
    'api.crm_create_customer(text,text,text,text,text,text)',
    'api.crm_set_customer_logo(uuid,text)',
    'api.crm_set_prospect_enabled(uuid,boolean)',
    'api.crm_update_contact(uuid,text,text,text,text,text,text,uuid,uuid,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean)',
    'api.crm_create_contact(text,text,text,text,uuid,uuid,text)',
    'api.crm_import_buyer_department(uuid,uuid,uuid,uuid)',
    'api.crm_update_ingested_domain(uuid,text)']::regprocedure[]
  loop
    if has_function_privilege('anon', v_fn, 'EXECUTE')
       or has_function_privilege('public', v_fn, 'EXECUTE')
       or not has_function_privilege('authenticated', v_fn, 'EXECUTE') then
      raise exception 'wrong execute rights on %', v_fn;
    end if;
    if not (select p.prosecdef and p.proconfig is not null from pg_proc p where p.oid = v_fn) then
      raise exception '% must run as its owner with a fixed search path', v_fn;
    end if;
  end loop;

  select p.id, p.auth_user_id into v_profile, v_auth
  from app.profile p
  where p.status = 'active' and p.auth_user_id is not null
  order by p.created_at, p.id limit 1;
  if v_profile is null then
    raise exception 'fixture requires one active authenticated profile';
  end if;

  insert into core.customer (name, company_type, status, customer_status)
    values ('ZZ Roles Co ' || v_tag, 'customer', 'active', 'ACTIVE_CUSTOMER') returning id into v_customer;
  insert into core.customer (name, company_type, status, customer_status)
    values ('ZZ Roles Prospect ' || v_tag, 'customer', 'inactive', 'POTENTIAL_CUSTOMER') returning id into v_prospect;
  insert into crm.department (company_id, name) values (v_customer, 'ZZ Roles Dept') returning id into v_dept;
  insert into core.contact (full_name) values ('ZZ Roles Contact ' || v_tag) returning id into v_contact;
  insert into core.contact_company (contact_id, company_id, relationship_type) values (v_contact, v_customer, 'buyer');
  insert into crm.ingested_domain (domain, status) values ('roles-' || v_tag || '.invalid', 'new') returning id into v_domain;

  -- Everything the calls could change, compared before and after each call.
  v_snapshot := format($q$
    select md5(concat_ws('|',
      (select count(*) from core.customer), (select count(*) from core.contact),
      (select string_agg(c::text, '|' order by c.id) from core.customer c where c.id in (%1$L, %2$L)),
      (select c::text from core.contact c where c.id = %3$L),
      (select string_agg(cc::text, '|' order by cc.id) from core.contact_company cc where cc.contact_id = %3$L),
      (select d::text from crm.ingested_domain d where d.id = %4$L)))
  $q$, v_customer, v_prospect, v_contact, v_domain);

  for v_case in
    select * from (values
      ('no-role user',                    null::text,        true,  false, false),
      ('viewer',                          'viewer',          true,  false, false),
      ('designer',                        'designer',        true,  false, false),
      ('licensing user',                  'licensing',       true,  false, false),
      ('revoked sales user',              'sales',           false, false, false),
      ('revoked sales assistant',         'sales_assistant', false, false, false),
      ('user whose sales role was ended', 'sales',           true,  true,  false),
      ('sales user',                      'sales',           true,  false, true),
      ('sales assistant',                 'sales_assistant', true,  false, true),
      ('administrator',                   'administrator',   true,  false, true)
    ) as t(who, role_slug, crm_access, role_ended, allowed)
  loop
    delete from app.user_role where profile_id = v_profile;
    delete from app.app_access where profile_id = v_profile and app = 'crm';
    insert into app.app_access (profile_id, app, revoked_at)
      values (v_profile, 'crm', case when v_case.crm_access then null else now() end);
    insert into app.user_role (profile_id, role_id, revoked_at)
      select v_profile, r.id, case when v_case.role_ended then now() end
      from app.role r where r.slug::text = v_case.role_slug;
    if v_case.role_slug is not null and not found then
      raise exception 'fixture requires the % role', v_case.role_slug;
    end if;
    update core.contact_company set crm_department_id = null where contact_id = v_contact;
    update core.customer set status = 'inactive' where id = v_prospect;
    update crm.ingested_domain set status = 'new' where id = v_domain;

    for v_call in
      select * from (values
        (1, 'update customer',         'select api.crm_update_customer(p_customer_id => %1$L, p_display_name => %6$L)'),
        (2, 'create customer',         'select api.crm_create_customer(%6$L, %7$L)'),
        (3, 'set customer logo',       'select api.crm_set_customer_logo(%1$L, %6$L)'),
        (4, 'switch prospect',         'select api.crm_set_prospect_enabled(%2$L, true)'),
        (5, 'update contact',          'select api.crm_update_contact(p_contact_id => %3$L, p_job_title => %6$L)'),
        (6, 'create contact',          'select api.crm_create_contact(p_full_name => %6$L)'),
        (7, 'import buyer department', 'select api.crm_import_buyer_department(%3$L, %1$L, %4$L)'),
        (8, 'update ingested domain',  'select api.crm_update_ingested_domain(%5$L, ''OTHER'')')
      ) as t(n, what, template) order by n
    loop
      v_sql := format(v_call.template, v_customer, v_prospect, v_contact, v_dept, v_domain,
        v_case.who || ' ' || v_tag, replace(v_case.who, ' ', '-') || '-' || v_tag || '.invalid');
      execute v_snapshot into v_before;

      perform set_config('request.jwt.claim.sub', v_auth::text, true);
      perform set_config('role', 'authenticated', true);
      v_state := null;
      v_message := null;
      begin
        execute v_sql;
      exception when others then
        get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
      end;
      perform set_config('role', v_runner, true);
      execute v_snapshot into v_after;

      if v_case.allowed then
        if v_state is not null then
          raise exception '% can %: got % %', v_case.who, v_call.what, v_state, v_message;
        end if;
        if v_after = v_before then
          raise exception '% can %: nothing was saved', v_case.who, v_call.what;
        end if;
      else
        if v_state is distinct from '42501' or v_message is distinct from 'crm: not authorized' then
          raise exception '% cannot %: got % %', v_case.who, v_call.what, coalesce(v_state, 'SUCCESS'), v_message;
        end if;
        if v_after is distinct from v_before then
          raise exception '% cannot %: the refused call changed data', v_case.who, v_call.what;
        end if;
      end if;
    end loop;
  end loop;
end $$;

rollback;
