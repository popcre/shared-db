-- Contracts for 20261231162311_crm_email_suggestions.sql (popcre/shared-db#8778).
-- A proposed customer or program never counts as filed, the list shows only open proposals, and a
-- proposal follows a merged customer. Fixtures roll back.
begin;

do $contracts$
declare
  v_allowed uuid; v_allowed_auth uuid;
  v_denied uuid; v_denied_auth uuid;
  v_customer uuid; v_other uuid; v_opportunity uuid;
  v_tag text := 'ZZTEST-8778 ' || gen_random_uuid()::text;
  v_plain uuid; v_company uuid; v_program uuid; v_rejected uuid; v_manual uuid;
  v_skipped uuid; v_has_company uuid; v_in_program uuid;
  v_before text; v_after text;
  v_ids uuid[]; v_row record; v_ok boolean;
begin
  select p.id, p.auth_user_id into v_allowed, v_allowed_auth
    from app.profile p where p.status = 'active' and p.auth_user_id is not null
   order by p.created_at, p.id limit 1 offset 0;
  select p.id, p.auth_user_id into v_denied, v_denied_auth
    from app.profile p where p.status = 'active' and p.auth_user_id is not null
   order by p.created_at, p.id limit 1 offset 1;
  if v_denied is null then
    raise exception 'fixture requires two active authenticated profiles';
  end if;
  delete from app.user_role where profile_id in (v_allowed, v_denied);
  delete from app.app_access where profile_id in (v_allowed, v_denied) and app = 'crm';
  insert into app.app_access (profile_id, app) values (v_allowed, 'crm');
  insert into app.user_role (profile_id, role_id)
    select v_allowed, r.id from app.role r where r.slug = 'sales';
  if not found then raise exception 'fixture requires the sales role'; end if;
  perform set_config('request.jwt.claim.sub', v_allowed_auth::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_allowed_auth)::text, true);

  insert into core.customer (name) values (v_tag || ' A') returning id into v_customer;
  insert into core.customer (name) values (v_tag || ' B') returning id into v_other;
  insert into crm.opportunity (name, company_id, external_source, external_id)
    values (v_tag, v_other, 'zztest-8778', v_tag) returning id into v_opportunity;

  insert into crm.email_message (external_source, external_id, subject, routing_status)
    values ('zztest-8778', v_tag || 1, v_tag, 'UNROUTED') returning id into v_plain;
  insert into crm.email_message (external_source, external_id, subject, routing_status)
    values ('zztest-8778', v_tag || 2, v_tag, 'UNROUTED') returning id into v_company;
  insert into crm.email_message (external_source, external_id, subject, routing_status, company_id)
    values ('zztest-8778', v_tag || 3, v_tag, 'COMPANY_ONLY', v_customer) returning id into v_program;
  insert into crm.email_message (external_source, external_id, subject, routing_status)
    values ('zztest-8778', v_tag || 4, v_tag, 'UNROUTED') returning id into v_rejected;
  insert into crm.email_message (external_source, external_id, subject, routing_status, routing_method)
    values ('zztest-8778', v_tag || 5, v_tag, 'UNROUTED', 'MANUAL') returning id into v_manual;
  insert into crm.email_message (external_source, external_id, subject, routing_status)
    values ('zztest-8778', v_tag || 6, v_tag, 'SKIPPED') returning id into v_skipped;
  insert into crm.email_message (external_source, external_id, subject, routing_status, company_id)
    values ('zztest-8778', v_tag || 7, v_tag, 'COMPANY_ONLY', v_customer) returning id into v_has_company;
  insert into crm.email_message (external_source, external_id, subject, routing_status, company_id, opportunity_id)
    values ('zztest-8778', v_tag || 8, v_tag, 'ROUTED', v_other, v_opportunity) returning id into v_in_program;

  select c::text into v_before from api.crm_email_routing_stage_counts() c;

  update crm.email_message set suggested_company_id = v_customer, suggestion_method = 'THREAD_EMAIL_DOMAIN',
         suggestion_state = 'PENDING'
   where id in (v_company, v_manual, v_skipped, v_has_company);
  update crm.email_message set suggested_company_id = v_customer, suggestion_state = 'REJECTED' where id = v_rejected;
  update crm.email_message set suggested_opportunity_id = v_opportunity, suggestion_method = 'PO_NUMBER',
         suggestion_state = 'PENDING'
   where id in (v_program, v_in_program);

  select c::text into v_after from api.crm_email_routing_stage_counts() c;
  if v_after is distinct from v_before then
    raise exception 'a proposal changed a stage count: % -> %', v_before, v_after;
  end if;
  if api.crm_emails_for_count(p_opportunity_id => v_opportunity) <> 1 then
    raise exception 'a proposal counts as filed in the program';
  end if;

  select array_agg(l.id order by e.external_id) into v_ids
    from api.crm_email_suggestion_list l
    join crm.email_message e on e.id = l.id
   where e.subject = v_tag;
  if v_ids is distinct from array[v_company, v_program] then
    raise exception 'open proposals are wrong: %', v_ids;
  end if;

  select * into v_row from api.crm_email_suggestion_list where id = v_program;
  if v_row.suggested_opportunity_id is distinct from v_opportunity
     or v_row.suggested_company_id is distinct from v_other
     or v_row.company_id is distinct from v_customer then
    raise exception 'a program proposal must name its own customer and leave the filed one';
  end if;

  v_ok := false;
  begin
    update crm.email_message set suggestion_state = 'ACCEPTED' where id = v_plain;
  exception when check_violation then v_ok := true;
  end;
  if not v_ok then raise exception 'an unknown suggestion_state was accepted'; end if;

  -- Archived programs and customers are not offered.
  update crm.opportunity set status = 'archived' where id = v_opportunity;
  insert into crm.customer_ext (customer_id, archived_at) values (v_customer, now())
    on conflict (customer_id) do update set archived_at = excluded.archived_at;
  if exists (select 1 from api.crm_email_suggestion_list where subject = v_tag) then
    raise exception 'an archived customer or program is offered';
  end if;
  update crm.opportunity set status = null where id = v_opportunity;
  delete from crm.customer_ext where customer_id = v_customer;

  -- Read rights follow crm.email_message.
  perform set_config('role', 'authenticated', true);
  select count(*) = 2 into v_ok from api.crm_email_suggestion_list where subject = v_tag;
  perform set_config('role', 'postgres', true);
  if not v_ok then raise exception 'a CRM user cannot read open proposals'; end if;

  perform set_config('request.jwt.claim.sub', v_denied_auth::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_denied_auth)::text, true);
  perform set_config('role', 'authenticated', true);
  select count(*) = 0 into v_ok from api.crm_email_suggestion_list where subject = v_tag;
  perform set_config('role', 'postgres', true);
  if not v_ok then raise exception 'a user without CRM access can read proposals'; end if;
  if has_table_privilege('anon', 'api.crm_email_suggestion_list', 'select') then
    raise exception 'anon can read proposals';
  end if;

  perform core.merge_customer(v_customer, v_other, false);
  if (select suggested_company_id from crm.email_message where id = v_company) is distinct from v_other then
    raise exception 'a proposal did not follow the merged customer';
  end if;
end $contracts$;

rollback;
