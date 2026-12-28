-- Issue #5784 + #8624: real JWT-aware authorization for crm.contact_ext, inside
-- the harness BEGIN/ROLLBACK. Only synthetic contacts and principals; no shared
-- database execution.
-- Owner ruling (Albert Hazan, 2026-12-28, Q14): administrators and sales can write
-- any crm.contact_ext row; sales assistants with CRM access can mark/unmark unarchived
-- contacts defunct (archived_at is null and archived_by is null) but cannot archive
-- or modify archived rows; everyone else with CRM access is read-only.
do $$
declare
  write_policy record;
  expected text := '(( SELECT app.has_app_access(''crm''::app.app_name) AS has_app_access) AND (( SELECT app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role]) AS has_any_role) OR (( SELECT app.has_role(''sales_assistant''::app.app_role) AS has_role) AND (archived_at IS NULL) AND (archived_by IS NULL))))';
begin
  select * into strict write_policy from pg_policies
  where schemaname = 'crm' and tablename = 'contact_ext' and policyname = 'crm_write';
  if write_policy.cmd <> 'ALL' or write_policy.roles <> array['authenticated']::name[]
     or write_policy.qual is distinct from expected
     or write_policy.with_check is distinct from expected then
    raise exception 'contact_ext write policy drifted from owner ruling: %', write_policy;
  end if;
  if not (select relrowsecurity from pg_class where oid = 'crm.contact_ext'::regclass) then
    raise exception 'contact_ext row security is disabled';
  end if;
end $$;

-- Follow the existing contract fixture convention to bypass auth invitation hooks.
set local session_replication_role = replica;
insert into auth.users (id, email)
values ('57840000-0000-4000-8000-000000000001', 'zztest-contact-access@example.invalid');
set local session_replication_role = origin;
insert into app.profile (auth_user_id, email, display_name, status)
values ('57840000-0000-4000-8000-000000000001', 'zztest-contact-access@example.invalid',
        'ZZTEST contact access', 'active');
insert into app.app_access (profile_id, app)
select id, 'crm'::app.app_name from app.profile
where auth_user_id = '57840000-0000-4000-8000-000000000001';

insert into core.contact (id, full_name) values
  ('57840000-0000-4000-8000-000000000002', 'ZZTEST existing contact'),
  ('57840000-0000-4000-8000-000000000003', 'ZZTEST new contact'),
  ('57840000-0000-4000-8000-000000000004', 'ZZTEST archived contact'),
  ('57840000-0000-4000-8000-000000000005', 'ZZTEST direct archive insert');
insert into crm.contact_ext (contact_id)
values ('57840000-0000-4000-8000-000000000002');
insert into crm.contact_ext (contact_id, archived_at, archived_by)
values ('57840000-0000-4000-8000-000000000004', now(), '57840000-0000-4000-8000-000000000001');

select set_config('request.jwt.claim.sub', '57840000-0000-4000-8000-000000000001', true);
do $$
declare
  role_name text;
  changed integer;
  can_defunct boolean;
  can_archive boolean;
begin
  -- CRM access alone and licensing cannot write; sales_assistant can write unarchived
  -- defunct rows only; administrator and sales can write all rows.
  foreach role_name in array array['', 'licensing', 'sales_assistant', 'administrator', 'sales'] loop
    perform set_config('request.jwt.claims', jsonb_build_object(
      'sub', '57840000-0000-4000-8000-000000000001', 'role', 'authenticated',
      'app_metadata', jsonb_build_object('roles',
        case when role_name = '' then '[]'::jsonb else jsonb_build_array(role_name) end)
    )::text, true);
    can_defunct := role_name in ('administrator', 'sales', 'sales_assistant');
    can_archive := role_name in ('administrator', 'sales');
    set local role authenticated;
    if not app.has_app_access('crm')
       or app.has_role('administrator') is distinct from (role_name = 'administrator')
       or app.has_role('sales') is distinct from (role_name = 'sales')
       or app.has_role('sales_assistant') is distinct from (role_name = 'sales_assistant') then
      raise exception 'unexpected fixture authorization for %', role_name;
    end if;
    if not exists (select 1 from crm.contact_ext
                   where contact_id = '57840000-0000-4000-8000-000000000002') then
      raise exception 'CRM principal % lost read access', role_name;
    end if;

    -- Unarchived row insert / update / delete (defunct workflow).
    begin
      insert into crm.contact_ext (contact_id, defunct_reason, defunct_at, defunct_by)
      values ('57840000-0000-4000-8000-000000000003', 'quit', now(), '57840000-0000-4000-8000-000000000001');
      if not can_defunct then
        raise exception 'principal % unexpectedly inserted unarchived contact_ext', role_name;
      end if;
    exception when insufficient_privilege then
      if can_defunct then raise; end if;
    end;

    update crm.contact_ext set defunct_reason = 'retired', defunct_at = now(),
      defunct_by = '57840000-0000-4000-8000-000000000001'
    where contact_id = '57840000-0000-4000-8000-000000000002';
    get diagnostics changed = row_count;
    if changed <> can_defunct::int then
      raise exception 'unexpected UPDATE authorization for %: % rows', role_name, changed;
    end if;

    delete from crm.contact_ext
    where contact_id = '57840000-0000-4000-8000-000000000002';
    get diagnostics changed = row_count;
    if changed <> can_defunct::int then
      raise exception 'unexpected DELETE authorization for %: % rows', role_name, changed;
    end if;

    -- Archive protection: only administrator and sales may stamp archived_at or touch archived rows.
    begin
      update crm.contact_ext set archived_at = now(), archived_by = '57840000-0000-4000-8000-000000000001'
      where contact_id = '57840000-0000-4000-8000-000000000003';
      get diagnostics changed = row_count;
      if changed <> can_archive::int then
        raise exception 'unexpected archive UPDATE authorization for %: % rows', role_name, changed;
      end if;
    exception when insufficient_privilege then
      if can_archive then raise; end if;
    end;

    -- Direct insert of an archived row is refused for sales_assistant and non-writers.
    begin
      insert into crm.contact_ext (contact_id, archived_at, archived_by)
      values ('57840000-0000-4000-8000-000000000005', now(), '57840000-0000-4000-8000-000000000001');
      if not can_archive then
        raise exception 'principal % unexpectedly inserted archived contact_ext', role_name;
      end if;
    exception when insufficient_privilege then
      if can_archive then raise; end if;
    end;

    update crm.contact_ext set archived_at = null, archived_by = null
    where contact_id = '57840000-0000-4000-8000-000000000004';
    get diagnostics changed = row_count;
    if changed <> can_archive::int then
      raise exception 'unexpected unarchive UPDATE authorization for %: % rows', role_name, changed;
    end if;

    delete from crm.contact_ext
    where contact_id = '57840000-0000-4000-8000-000000000004';
    get diagnostics changed = row_count;
    if changed <> can_archive::int then
      raise exception 'unexpected archived DELETE authorization for %: % rows', role_name, changed;
    end if;

    reset role;
    -- Restore exactly the same starting rows for the next principal.
    delete from crm.contact_ext where contact_id in (
      '57840000-0000-4000-8000-000000000003',
      '57840000-0000-4000-8000-000000000004',
      '57840000-0000-4000-8000-000000000005'
    );
    insert into crm.contact_ext (contact_id)
    values ('57840000-0000-4000-8000-000000000002') on conflict (contact_id) do nothing;
    insert into crm.contact_ext (contact_id, archived_at, archived_by)
    values ('57840000-0000-4000-8000-000000000004', now(), '57840000-0000-4000-8000-000000000001');
  end loop;
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
