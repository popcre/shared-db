-- popcre/shared-db#8160: role checks in the core, pim, app and the CRM email read rule run once
-- per query instead of once per row, and nobody's access changes.
-- Tests: access matrix is identical before and after; no exposed policy calls a
-- role helper unwrapped; role change takes effect on the next statement.
-- (row-dependent helper calls are never wrapped: scripts/rls-request-constant-wrap.test.mjs)
-- Core, PIM and app rules read from production on December 25, 2026, 8:15 AM EST.
-- POP CRM #207: the single CRM email read rule was checked separately on December 27.
-- THROWAWAY DATABASE ONLY: it sets constraints and triggers aside. Rolls back.
begin;
set local statement_timeout = '180s';

-- Batches whose migration is part of this repository.
create temp table rls8160_released (schema_name text primary key) on commit drop;
insert into rls8160_released values ('core'), ('pim'), ('app');

create temp table rls8160_rules (schema_name text, table_name text, policy_name text,
  old_using text, old_check text, new_using text, new_check text) on commit drop;
insert into rls8160_rules values
('core', 'company_source_ref', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'contact', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'contact_company', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'contact_source_ref', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'customer', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'customer_alias', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_alias', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_approval', 'approval_manage', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])', '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]))', '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]))'),
('core', 'factory_approval', 'approval_read', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role])', null, '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role]))', null),
('core', 'factory_approval_form', 'form_read', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])', null, '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]))', null),
('core', 'factory_approval_form', 'form_upload', null, '(app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]) AND (ocr_status = ''pending''::text))', null, '((select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])) AND (ocr_status = ''pending''::text))'),
('core', 'factory_approval_site', 'approval_site_manage', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role])', '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]))', '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role]))'),
('core', 'factory_approval_site', 'approval_site_read', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role])', null, '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''production''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role]))', null),
('core', 'factory_product_category', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_rep', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_representation', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_source_ref', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'factory_vendor_login', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'licensor', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'merch_group', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'product_category', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'product_material', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'product_subtype', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'product_type', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'property', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'sku_ref', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'style_guide', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'style_guide_character', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'taxonomy_source_ref', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('core', 'vendor_contact', 'admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('pim', 'ai_activity_triage', 'pm_ai_activity_triage_admin_audit', 'app.has_role(''administrator''::app.app_role)', null, '(select app.has_role(''administrator''::app.app_role))', null),
('pim', 'ai_activity_triage', 'pm_ai_activity_triage_select_own', '(requester_profile_id = app.current_profile_id())', null, '(requester_profile_id = (select app.current_profile_id()))', null),
('pim', 'ai_activity_triage_eligibility', 'pm_ai_activity_triage_eligibility_admin_audit', 'app.has_role(''administrator''::app.app_role)', null, '(select app.has_role(''administrator''::app.app_role))', null),
('pim', 'ai_activity_triage_eligibility', 'pm_ai_activity_triage_eligibility_select_own', '(requester_profile_id = app.current_profile_id())', null, '(requester_profile_id = (select app.current_profile_id()))', null),
('pim', 'customer_ext', 'pm_read', '(app.has_app_access(''pm''::app.app_name) OR app.has_role(''administrator''::app.app_role))', null, '((select app.has_app_access(''pm''::app.app_name)) OR (select app.has_role(''administrator''::app.app_role)))', null),
('pim', 'customer_ext', 'pm_write', '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role]))', '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role]))', '((select app.has_role(''administrator''::app.app_role)) OR (select app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role])))', '((select app.has_role(''administrator''::app.app_role)) OR (select app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role])))'),
('pim', 'factory_ext', 'pm_read', '(app.has_app_access(''pm''::app.app_name) OR app.has_role(''administrator''::app.app_role))', null, '((select app.has_app_access(''pm''::app.app_name)) OR (select app.has_role(''administrator''::app.app_role)))', null),
('pim', 'factory_ext', 'pm_write', '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role]))', '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role]))', '((select app.has_role(''administrator''::app.app_role)) OR (select app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role])))', '((select app.has_role(''administrator''::app.app_role)) OR (select app.has_any_role(ARRAY[''licensing''::app.app_role, ''designer''::app.app_role, ''sales''::app.app_role])))'),
('crm', 'email_message', 'crm_read', '(app.has_app_access(''crm''::app.app_name) OR app.has_role(''administrator''::app.app_role))', null, '((select app.has_app_access(''crm''::app.app_name)) OR (select app.has_role(''administrator''::app.app_role)))', null),
('app', 'app_access', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('app', 'notification', 'notification_insert_own', null, '((profile_id = app.current_profile_id()) OR app.has_role(''administrator''::app.app_role))', null, '((profile_id = (select app.current_profile_id())) OR (select app.has_role(''administrator''::app.app_role)))'),
('app', 'notification', 'notification_select_own', '((profile_id = app.current_profile_id()) OR app.has_role(''administrator''::app.app_role))', null, '((profile_id = (select app.current_profile_id())) OR (select app.has_role(''administrator''::app.app_role)))', null),
('app', 'notification', 'notification_update_own_read_state', '((profile_id = app.current_profile_id()) OR app.has_role(''administrator''::app.app_role))', '((profile_id = app.current_profile_id()) OR app.has_role(''administrator''::app.app_role))', '((profile_id = (select app.current_profile_id())) OR (select app.has_role(''administrator''::app.app_role)))', '((profile_id = (select app.current_profile_id())) OR (select app.has_role(''administrator''::app.app_role)))'),
('app', 'profile', 'profile_admin_write', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))'),
('app', 'profile', 'profile_select_self_or_admin', '((id = app.current_profile_id()) OR app.has_role(''administrator''::app.app_role))', null, '((id = (select app.current_profile_id())) OR (select app.has_role(''administrator''::app.app_role)))', null),
('app', 'profile', 'profile_select_staff', 'app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role, ''vendor''::app.app_role])', null, '(select app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''licensing''::app.app_role, ''designer''::app.app_role, ''viewer''::app.app_role, ''vendor''::app.app_role]))', null),
('app', 'user_role', 'admin_only', 'app.has_role(''administrator''::app.app_role)', 'app.has_role(''administrator''::app.app_role)', '(select app.has_role(''administrator''::app.app_role))', '(select app.has_role(''administrator''::app.app_role))');

create temp table rls8160_tables on commit drop as
select distinct c.oid, t.schema_name, t.table_name,
  format('%I.%I', t.schema_name, t.table_name) as ref,
  (select a.attname from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
   where i.indrelid = c.oid and i.indisprimary) as pk,
  (select a.attname from pg_attribute a where a.attrelid = c.oid and not a.attisdropped
     and a.attname in ('profile_id', 'requester_profile_id') order by a.attname limit 1) as owner_column
from rls8160_rules t
join pg_namespace n on n.nspname = t.schema_name
join pg_class c on c.relnamespace = n.oid and c.relname = t.table_name;

create temp table rls8160_live on commit drop as
select t.schema_name, t.table_name, p.polname::text as policy_name,
  pg_get_expr(p.polqual, p.polrelid) as using_text, pg_get_expr(p.polwithcheck, p.polrelid) as check_text
from rls8160_tables t join pg_policy p on p.polrelid = t.oid;

do $$
begin
  if (select count(*) from rls8160_rules) <> 48 or (select count(*) from rls8160_tables) <> 37 then
    raise exception '8160: expected 48 rules on 37 tables, found % on %',
      (select count(*) from rls8160_rules), (select count(*) from rls8160_tables);
  end if;
  if exists (select 1 from rls8160_rules r where not exists (select 1 from rls8160_live l
      where (l.schema_name, l.table_name, l.policy_name) = (r.schema_name, r.table_name, r.policy_name))) then
    raise exception '8160: a listed rule no longer exists: %', (select string_agg(r.table_name || '/' || r.policy_name, ', ')
      from rls8160_rules r where not exists (select 1 from rls8160_live l
        where (l.schema_name, l.table_name, l.policy_name) = (r.schema_name, r.table_name, r.policy_name)));
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'app'
      and p.proname in ('has_role', 'has_any_role', 'has_app_access', 'current_profile_id') and p.provolatile <> 's') then
    raise exception '8160: a role helper is no longer stable, so once per query is no longer equivalent';
  end if;
end $$;

-- Removes every "( SELECT ... )" from a rule's text; what remains runs per row.
create function pg_temp.outside_subselect(p_text text) returns text language plpgsql as $$
declare i int := 1; n int := length(p_text); d int; o text := '';
begin
  while i <= n loop
    if substr(p_text, i, 9) = '( SELECT ' then
      d := 0;
      loop
        if substr(p_text, i, 1) = '(' then d := d + 1; end if;
        if substr(p_text, i, 1) = ')' then d := d - 1; end if;
        i := i + 1;
        exit when d = 0 or i > n;
      end loop;
    else
      o := o || substr(p_text, i, 1); i := i + 1;
    end if;
  end loop;
  return o;
end $$;

create function pg_temp.set_rules(p_new boolean) returns void language plpgsql as $$
declare r record;
begin
  for r in select * from rls8160_rules loop
    execute format('alter policy %I on %I.%I %s %s', r.policy_name, r.schema_name, r.table_name,
      'using (' || case when p_new then r.new_using else r.old_using end || ')',
      'with check (' || case when p_new then r.new_check else r.old_check end || ')');
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Rows to act on. Everything below is invented and rolled back. Triggers and
-- constraints of the listed tables are set aside inside this transaction so the
-- outcome of every probe is decided by grants and access rules alone.
-- ---------------------------------------------------------------------------
do $$
declare t record; k record;
begin
  for t in select * from rls8160_tables loop
    execute format('alter table %s disable trigger user', t.ref);
    for k in select conname from pg_constraint where conrelid = t.oid and contype in ('f', 'c') loop
      execute format('alter table %s drop constraint %I', t.ref, k.conname);
    end loop;
    -- A key that counts two empty values as duplicates would refuse the invented rows.
    for k in select c.conname from pg_constraint c join pg_index i on i.indexrelid = c.conindid
        where c.conrelid = t.oid and c.contype = 'u' and i.indnullsnotdistinct loop
      execute format('alter table %s drop constraint %I cascade', t.ref, k.conname);
    end loop;
    for k in select a.attname from pg_attribute a where a.attrelid = t.oid and a.attnum > 0 and not a.attisdropped
        and a.attnotnull and a.attidentity = '' and not exists (select 1 from pg_index i
          where i.indrelid = t.oid and i.indisprimary and a.attnum = any (i.indkey::int2[])) loop
      execute format('alter table %s alter column %I drop not null', t.ref, k.attname);
    end loop;
  end loop;
end $$;

create temp table rls8160_people (persona text primary key, db_role text, profile_id uuid, sub uuid, claims jsonb) on commit drop;

do $$
declare v_role text; v_person text; v_id uuid; v_sub uuid;
begin
  -- One signed-in person for each role, plus the edge cases.
  for v_person in
    select 'role ' || enumlabel from pg_enum where enumtypid = 'app.app_role'::regtype
    union all select unnest(array['app user crm', 'app user pm', 'revoked administrator', 'inactive administrator', 'no role'])
  loop
    v_id := gen_random_uuid(); v_sub := gen_random_uuid();
    insert into app.profile (id, auth_user_id, status)
      values (v_id, v_sub, case when v_person like 'inactive%' then 'inactive' else 'active' end::app.entity_status);
    insert into rls8160_people values (v_person, 'authenticated', v_id, v_sub, jsonb_build_object('sub', v_sub, 'role', 'authenticated'));
    v_role := case when v_person like 'role %' then substr(v_person, 6) when v_person like '% administrator' then 'administrator' end;
    if v_role is not null then
      insert into app.role (slug, name) values (v_role::app.app_role, v_role) on conflict (slug) do nothing;
      insert into app.user_role (profile_id, role_id, revoked_at)
        select v_id, r.id, case when v_person like 'revoked%' then now() end from app.role r where r.slug = v_role::app.app_role;
    end if;
    if v_person like 'app user %' then
      insert into app.app_access (profile_id, app) values (v_id, substr(v_person, 10)::app.app_name);
    end if;
  end loop;
  -- Roles carried by the sign-in token, a signed-in account with no profile, and nobody.
  insert into rls8160_people
    select 'token role ' || enumlabel, 'authenticated', null, s, jsonb_build_object('sub', s, 'role', 'authenticated',
      'app_metadata', jsonb_build_object('roles', jsonb_build_array(enumlabel)))
    from (select enumlabel, gen_random_uuid() s from pg_enum where enumtypid = 'app.app_role'::regtype) e;
  insert into rls8160_people select 'no profile', 'authenticated', null, s, jsonb_build_object('sub', s, 'role', 'authenticated') from (select gen_random_uuid() s) x;
  insert into rls8160_people values ('anonymous', 'anon', null, null, '{"role":"anon"}');
end $$;

create temp table rls8160_rows (ref text, pk_value text) on commit drop;

do $$
declare t record; v_id text; v_person record; v_cols text; v_vals text;
begin
  for t in select * from rls8160_tables loop
    if t.ref in ('app.profile', 'app.user_role', 'app.app_access') then
      execute format('insert into rls8160_rows select %L, %I::text from %s', t.ref, t.pk, t.ref);
      continue;
    end if;
    select string_agg(format('%I', a.attname), ', ' order by a.attnum),
      string_agg(case format_type(a.atttypid, null)
        when 'uuid' then 'gen_random_uuid()' when 'text' then 'gen_random_uuid()::text'
        else '(900000000 + floor(random() * 90000000))::int' end, ', ' order by a.attnum)
      into v_cols, v_vals
    from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any (i.indkey::int2[])
    where i.indrelid = t.oid and i.indisprimary and a.attidentity = '';
    for v_person in select profile_id from rls8160_people where profile_id is not null and t.owner_column is not null
        union all select null::uuid from generate_series(1, 3) loop
      execute format('insert into %s (%s%s) values (%s%s) returning %I::text', t.ref, v_cols,
        case when v_person.profile_id is not null then format(', %I', t.owner_column) else '' end, v_vals,
        case when v_person.profile_id is not null then format(', %L', v_person.profile_id) else '' end, t.pk) into v_id;
      insert into rls8160_rows values (t.ref, v_id);
    end loop;
  end loop;
end $$;

-- Runs one statement as one person and always undoes it. Returns the number of
-- rows it reached, or the error code that refused it.
create function pg_temp.probe(p_db_role text, p_claims jsonb, p_sql text) returns text language plpgsql as $$
declare v_rows bigint;
begin
  perform set_config('request.jwt.claims', p_claims::text, true);
  perform set_config('request.jwt.claim.sub', coalesce(p_claims ->> 'sub', ''), true);
  perform set_config('request.jwt.claim', '', true);
  execute format('set local role %I', p_db_role);
  if p_sql like 'select %' then execute p_sql into v_rows;
  else execute p_sql; get diagnostics v_rows = row_count; end if;
  raise exception using errcode = 'ZZ816', message = v_rows || ' rows';
exception
  when sqlstate 'ZZ816' then return sqlerrm;
  when others then return sqlstate;
end $$;

create temp table rls8160_matrix (variant text, grants text, persona text, ref text, action text, outcome text) on commit drop;

create function pg_temp.run_matrix(p_variant text, p_grants text) returns void language plpgsql as $$
declare t record; q record; v_keys text; v_other uuid := gen_random_uuid(); v_out text;
begin
  for t in select * from rls8160_tables order by ref loop
    select string_agg(quote_literal(pk_value), ',') into v_keys from rls8160_rows where ref = t.ref;
    for q in
      select p.persona, p.db_role, p.claims, a.action, a.stmt
      from rls8160_people p cross join lateral (values
        ('read', format('select count(*) from %s', t.ref)),
        ('insert', format('insert into %s default values', t.ref)),
        ('update', format('update %s set %I = %I where %I::text in (%s)', t.ref, t.pk, t.pk, t.pk, v_keys)),
        ('delete', format('delete from %s where %I::text in (%s)', t.ref, t.pk, v_keys)),
        ('insert own', case when t.owner_column is not null then format('insert into %s (%I) values (%L)', t.ref, t.owner_column, p.profile_id) end),
        ('insert for someone else', case when t.owner_column is not null then format('insert into %s (%I) values (%L)', t.ref, t.owner_column, v_other) end),
        ('give away own', case when t.owner_column is not null then format('update %s set %I = %L where %I = %L', t.ref, t.owner_column, v_other, t.owner_column, p.profile_id) end),
        ('insert a finished form', case when t.ref = 'core.factory_approval_form' then 'insert into core.factory_approval_form (ocr_status) values (''done'')' end)
      ) a (action, stmt) where a.stmt is not null
    loop
      v_out := pg_temp.probe(q.db_role, q.claims, q.stmt);
      insert into rls8160_matrix values (p_variant, p_grants, q.persona, t.ref, q.action, v_out);
    end loop;
  end loop;
end $$;

-- access matrix is identical before and after
select pg_temp.set_rules(false);
create temp table rls8160_old_text on commit drop as
select t.ref, p.polname::text policy_name, pg_get_expr(p.polqual, p.polrelid) u, pg_get_expr(p.polwithcheck, p.polrelid) c
from rls8160_tables t join pg_policy p on p.polrelid = t.oid;
select pg_temp.run_matrix('before', 'live grants');
select pg_temp.set_rules(true);
create temp table rls8160_new_text on commit drop as
select t.ref, p.polname::text policy_name, pg_get_expr(p.polqual, p.polrelid) u, pg_get_expr(p.polwithcheck, p.polrelid) c
from rls8160_tables t join pg_policy p on p.polrelid = t.oid;
select pg_temp.run_matrix('after', 'live grants');

-- Most of these tables let staff read only, so the grant alone refuses a write.
-- Repeat with every grant given, so the rules themselves must decide.
do $$
declare t record;
begin
  for t in select * from rls8160_tables loop
    execute format('grant usage on schema %I to authenticated, anon', t.schema_name);
    execute format('grant select, insert, update, delete on %s to authenticated, anon', t.ref);
  end loop;
end $$;
select pg_temp.run_matrix('after', 'every grant');
select pg_temp.set_rules(false);
select pg_temp.run_matrix('before', 'every grant');

do $$
declare v_bad text; v_n bigint;
begin
  select count(*), string_agg(format('%s | %s | %s | %s: before %s, after %s', grants, persona, ref, action, b, a), E'\n')
    into v_n, v_bad
  from (select grants, persona, ref, action, max(outcome) filter (where variant = 'before') b, max(outcome) filter (where variant = 'after') a
        from rls8160_matrix group by 1, 2, 3, 4) x
  where a is distinct from b;
  if v_n > 0 then raise exception '8160: access changed in % cells:%', v_n, E'\n' || v_bad; end if;

  -- The matrix must be able to notice a difference: each side of each rule is seen.
  if exists (select 1 from rls8160_matrix where grants = 'every grant' and persona = 'anonymous' and action <> 'read' and outcome not in ('42501', '0 rows'))
     or exists (select 1 from rls8160_matrix where persona = 'anonymous' and action = 'read' and outcome not in ('42501', '0 rows')) then
    raise exception '8160: an anonymous request reached a row';
  end if;
  if exists (select 1 from rls8160_tables t where exists (select 1 from pg_policy p where p.polrelid = t.oid and p.polcmd = '*'
        and 'authenticated'::regrole = any (p.polroles))
      and not exists (select 1 from rls8160_matrix m where m.ref = t.ref and m.grants = 'every grant'
        and m.persona = 'role administrator' and m.action = 'delete' and m.outcome ~ '^[1-9][0-9]* rows$')) then
    raise exception '8160: the administrator control reached no rows, so the matrix proves nothing';
  end if;
  if exists (select 1 from rls8160_tables t where not exists (select 1 from rls8160_matrix m where m.ref = t.ref
      and m.grants = 'every grant' and m.persona = 'role administrator' and m.action = 'read' and m.outcome ~ '^[1-9][0-9]* rows$')) then
    raise exception '8160: the administrator control could not read a table';
  end if;
  if exists (select 1 from rls8160_matrix m join rls8160_tables t using (ref) where m.persona in ('no role', 'revoked administrator', 'inactive administrator', 'no profile')
      and t.owner_column is null and m.ref <> 'app.profile' and m.action in ('read', 'update', 'delete') and m.outcome not in ('42501', '0 rows')) then
    raise exception '8160: a person without a role reached a row';
  end if;
  -- The live timeout was reproduced by a signed-in CRM user with the CRM
  -- app grant and no staff role. Other app grants must not authorize email.
  if not exists (select 1 from rls8160_matrix where variant = 'after'
      and grants = 'live grants' and persona = 'app user crm' and ref = 'crm.email_message'
      and action = 'read' and outcome ~ '^[1-9][0-9]* rows$')
     or exists (select 1 from rls8160_matrix where persona = 'app user pm'
      and ref = 'crm.email_message' and action = 'read' and outcome not in ('42501', '0 rows')) then
    raise exception '8160: the CRM email read controls did not match their app grants';
  end if;
  select count(*) into v_n from rls8160_matrix where variant = 'after';
  raise notice '8160: access matrix identical before and after: % cells', v_n;
end $$;

-- no exposed policy calls a role helper unwrapped (released batches)
do $$
declare v_bad text;
begin
  select string_agg(format('%s.%s/%s', schemaname, tablename, policyname), ', ') into v_bad
  from pg_policies p
  -- Put the installed text back into view: compare what was live before this test touched it.
  left join rls8160_live l on (l.schema_name, l.table_name, l.policy_name) = (p.schemaname::text, p.tablename::text, p.policyname::text)
  -- core shared_read rules are #6995's and are wrapped in production. The from-empty
  -- replay in CI puts their older text back; core_shared_read_initplan_contracts.sql reports that.
  where (exists (select 1 from rls8160_released r where r.schema_name = p.schemaname::text)
      or (p.schemaname, p.tablename, p.policyname) = ('crm', 'email_message', 'crm_read'))
    and not (p.schemaname = 'core' and p.policyname = 'shared_read')
    and pg_temp.outside_subselect(case when l.policy_name is null then coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')
      else coalesce(l.using_text, '') || ' ' || coalesce(l.check_text, '') end)
    ~ '\mapp\.(has_role|has_any_role|has_app_access|has_explicit_app_access|current_profile_id)\(';
  if v_bad is not null then raise exception '8160: rules still run a role check for every row: %', v_bad; end if;

  -- The installed text is exactly the reviewed text, old or new.
  select string_agg(format('%s/%s', l.table_name, l.policy_name), ', ') into v_bad
  from rls8160_live l
  join rls8160_old_text o on o.ref = format('%I.%I', l.schema_name, l.table_name) and o.policy_name = l.policy_name
  join rls8160_new_text n on n.ref = o.ref and n.policy_name = o.policy_name
  where (l.using_text, l.check_text) is distinct from (n.u, n.c)
    and (l.schema_name in (select schema_name from rls8160_released)
      or (l.schema_name, l.table_name, l.policy_name) = ('crm', 'email_message', 'crm_read')
      or (l.using_text, l.check_text) is distinct from (o.u, o.c));
  if v_bad is not null then raise exception '8160: installed rule text differs from the reviewed text: %', v_bad; end if;
end $$;

-- role change takes effect on the next statement
select pg_temp.set_rules(true);
create function pg_temp.count_contacts() returns bigint language plpgsql as $$
declare n bigint; begin select count(*) into n from core.contact; return n; end $$;

do $$
declare v_person record; v_seen bigint; v_user_role uuid;
begin
  select * into v_person from rls8160_people where persona = 'role viewer';
  perform set_config('request.jwt.claims', v_person.claims::text, true);
  perform set_config('request.jwt.claim.sub', v_person.sub::text, true);
  -- Repeated so the cached plan of the function is in use, as in a pooled connection.
  for i in 1..8 loop
    set local role authenticated;
    v_seen := pg_temp.count_contacts();
    reset role;
    if v_seen = 0 then raise exception '8160: a viewer cannot read contacts'; end if;
  end loop;
  update app.user_role set revoked_at = now() where profile_id = v_person.profile_id returning id into v_user_role;
  set local role authenticated;
  v_seen := pg_temp.count_contacts();
  reset role;
  if v_seen <> 0 then raise exception '8160: a removed role still reads % contacts', v_seen; end if;
  update app.user_role set revoked_at = null where id = v_user_role;
  set local role authenticated;
  v_seen := pg_temp.count_contacts();
  reset role;
  if v_seen = 0 then raise exception '8160: a restored role reads nothing'; end if;
end $$;

rollback;
