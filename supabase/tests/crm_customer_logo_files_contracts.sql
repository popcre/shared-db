-- Contract test for the owner rule "Who may add and change customers and contacts in CRM"
-- (docs/business-rules/customers-contacts-and-organizations.md, 2026-12-24), for the files in
-- the crm-customer-logos bucket. Adding, replacing and deleting a file is tried as each kind
-- of user. All fixture changes are rolled back.

begin;

do $$
declare
  v_runner text := current_user;
  v_folder text := gen_random_uuid()::text;
  v_kept text := v_folder || '/full-logo-1.png';
  v_added text := v_folder || '/full-logo-2.png';
  v_profile uuid;
  v_auth uuid;
  v_case record;
  v_state text;
  v_changed int;
  v_check constant text := '((bucket_id = ''crm-customer-logos''::text) AND ( SELECT app.has_app_access(''crm''::app.app_name) AS has_app_access) AND ( SELECT app.has_any_role(ARRAY[''administrator''::app.app_role, ''sales''::app.app_role, ''sales_assistant''::app.app_role]) AS has_any_role))';
begin
  if not exists (
    select 1 from storage.buckets b
    where b.id = 'crm-customer-logos' and b.public and b.file_size_limit = 5242880
      and b.allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp']
  ) then
    raise exception 'the logo bucket must be public to read, hold at most 5 MB a file, and take only PNG, JPEG and WebP';
  end if;

  if (select count(*) from pg_policies p
      where p.schemaname = 'storage' and p.tablename = 'objects'
        and concat(p.qual, p.with_check) like '%crm-customer-logos%') <> 4 then
    raise exception 'the logo bucket must have exactly one read, add, replace and delete policy';
  end if;

  -- The same text the production check compares
  -- (scripts/production-verification-sidecars/20261227005421.json).
  if (select count(*) from pg_policies p
      where p.schemaname = 'storage' and p.tablename = 'objects'
        and p.policyname in ('crm_customer_logos_insert', 'crm_customer_logos_update', 'crm_customer_logos_delete')
        and coalesce(p.qual, v_check) = v_check and coalesce(p.with_check, v_check) = v_check) <> 3 then
    raise exception 'the logo write policies do not read as expected';
  end if;

  select p.id, p.auth_user_id into v_profile, v_auth
  from app.profile p
  where p.status = 'active' and p.auth_user_id is not null
  order by p.created_at, p.id limit 1;
  if v_profile is null then
    raise exception 'fixture requires one active authenticated profile';
  end if;

  -- The storage service sets this for its own deletes; a plain delete is refused without it.
  perform set_config('storage.allow_delete_query', 'true', true);

  for v_case in
    select * from (values
      ('a visitor who is not signed in',  'anon',          null::text,        false, false, false),
      ('no-role user',                    'authenticated', null,              true,  false, false),
      ('viewer',                          'authenticated', 'viewer',          true,  false, false),
      ('designer',                        'authenticated', 'designer',        true,  false, false),
      ('licensing user',                  'authenticated', 'licensing',       true,  false, false),
      ('revoked sales user',              'authenticated', 'sales',           false, false, false),
      ('revoked sales assistant',         'authenticated', 'sales_assistant', false, false, false),
      ('user whose sales role was ended', 'authenticated', 'sales',           true,  true,  false),
      ('sales user',                      'authenticated', 'sales',           true,  false, true),
      ('sales assistant',                 'authenticated', 'sales_assistant', true,  false, true),
      ('administrator',                   'authenticated', 'administrator',   true,  false, true)
    ) as t(who, db_role, role_slug, crm_access, role_ended, allowed)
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
    delete from storage.objects where bucket_id = 'crm-customer-logos' and name in (v_kept, v_added);
    insert into storage.objects (bucket_id, name) values ('crm-customer-logos', v_kept);

    perform set_config('request.jwt.claim.sub',
      case when v_case.db_role = 'anon' then '' else v_auth::text end, true);
    perform set_config('role', v_case.db_role, true);

    if not exists (select 1 from storage.objects where bucket_id = 'crm-customer-logos' and name = v_kept) then
      raise exception '% must still be able to read a logo', v_case.who;
    end if;

    v_state := null;
    begin
      insert into storage.objects (bucket_id, name) values ('crm-customer-logos', v_added);
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate;
    end;
    if v_state is distinct from (case when v_case.allowed then null else '42501' end) then
      raise exception '% adding a logo: got %', v_case.who, coalesce(v_state, 'SUCCESS');
    end if;

    update storage.objects set metadata = '{"replaced": true}'
      where bucket_id = 'crm-customer-logos' and name = v_kept;
    get diagnostics v_changed = row_count;
    if v_changed <> v_case.allowed::int then
      raise exception '% replacing a logo: changed % files', v_case.who, v_changed;
    end if;

    delete from storage.objects where bucket_id = 'crm-customer-logos' and name = v_kept;
    get diagnostics v_changed = row_count;
    if v_changed <> v_case.allowed::int then
      raise exception '% deleting a logo: deleted % files', v_case.who, v_changed;
    end if;

    perform set_config('role', v_runner, true);
  end loop;
end $$;

rollback;
