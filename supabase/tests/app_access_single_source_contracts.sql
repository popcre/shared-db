-- Contract tests for #4253 / popcre/designflow-data-syncing#356 step 2.3:
-- public.has_app_access, style_guide_* RLS policies, style_guide views, and
-- public.handle_new_user evaluate app.app_access, and public.app_access is
-- archived to archive.app_access_356 and dropped.
begin;

do $contracts$
declare
  v_dam uuid := '23000000-0000-4000-8000-000000000001';
  v_sg uuid := '23000000-0000-4000-8000-000000000002';
  v_revoked uuid := '23000000-0000-4000-8000-000000000003';
  v_inactive uuid := '23000000-0000-4000-8000-000000000004';
  v_admin uuid := '23000000-0000-4000-8000-000000000005';
  v_none uuid := '23000000-0000-4000-8000-000000000006';
  v_p_dam uuid;
  v_p_sg uuid;
  v_p_revoked uuid;
  v_p_inactive uuid;
  v_p_admin uuid;
  v_offender text;
  v_tag_id uuid := '23000000-0000-4000-8000-000000000099';
  v_file_id uuid := '23000000-0000-4000-8000-000000000098';
  v_count bigint;
  v_role text;
  v_priv text;
begin
  -- Retired table must be gone, frozen archive retained and locked down.
  if to_regclass('public.app_access') is not null then
    raise exception '2.3 contract: public.app_access still exists';
  end if;
  if to_regclass('archive.app_access_356') is null then
    raise exception '2.3 contract: archive.app_access_356 is missing';
  end if;
  if to_regtype('public.app_name') is null then
    raise exception '2.3 contract: public.app_name enum is missing';
  end if;
  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
      if has_table_privilege(v_role, 'archive.app_access_356', v_priv) then
        raise exception '2.3 contract: % still holds % on archive.app_access_356', v_role, v_priv;
      end if;
    end loop;
  end loop;
  if not has_table_privilege('ai_readonly_reader', 'archive.app_access_356', 'SELECT') then
    raise exception '2.3 contract: ai_readonly_reader lacks SELECT on archive.app_access_356';
  end if;

  -- Zero remaining DB references to public.app_access (including handle_new_user).
  select n.nspname || '.' || p.proname into v_offender
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname not in ('pg_catalog', 'information_schema', 'extensions')
    and p.prokind in ('f', 'p')
    and (
      pg_get_functiondef(p.oid) ~* 'public[.]app_access'
      or (
        n.nspname = 'public'
        and regexp_replace(pg_get_functiondef(p.oid), 'app[.]app_access', '', 'gi') ~* '\mapp_access\M'
      )
    )
  limit 1;
  if v_offender is not null then
    raise exception '2.3 contract: function % still references public.app_access', v_offender;
  end if;

  select v.schemaname || '.' || v.viewname into v_offender
  from pg_catalog.pg_views v
  where v.schemaname not in ('pg_catalog', 'information_schema')
    and v.definition ~* 'public[.]app_access'
  limit 1;
  if v_offender is not null then
    raise exception '2.3 contract: view % still references public.app_access', v_offender;
  end if;

  select p.schemaname || '.' || p.tablename || '.' || p.policyname into v_offender
  from pg_catalog.pg_policies p
  where not (p.schemaname = 'public' and p.tablename = 'app_access')
    and (
      coalesce(p.qual, '') ~* '(public[.]app_access|public[.]has_app_access|(^|[^a-z0-9_.])has_app_access[[:space:]]*[(])'
      or coalesce(p.with_check, '') ~* '(public[.]app_access|public[.]has_app_access|(^|[^a-z0-9_.])has_app_access[[:space:]]*[(])'
    )
  limit 1;
  if v_offender is not null then
    raise exception '2.3 contract: policy % still references public.app_access or public.has_app_access', v_offender;
  end if;

  -- Synthetic users + profiles (replica mode bypasses signup triggers for deterministic fixtures).
  set local session_replication_role = replica;
  insert into auth.users (id, email) values
    (v_dam, 'zz23-dam@fixture.invalid'),
    (v_sg, 'zz23-sg@fixture.invalid'),
    (v_revoked, 'zz23-revoked@fixture.invalid'),
    (v_inactive, 'zz23-inactive@fixture.invalid'),
    (v_admin, 'zz23-admin@fixture.invalid'),
    (v_none, 'zz23-none@fixture.invalid');
  set local session_replication_role = origin;

  insert into app.profile (auth_user_id, email, status) values (v_dam, 'zz23-dam@fixture.invalid', 'active') returning id into v_p_dam;
  insert into app.profile (auth_user_id, email, status) values (v_sg, 'zz23-sg@fixture.invalid', 'active') returning id into v_p_sg;
  insert into app.profile (auth_user_id, email, status) values (v_revoked, 'zz23-revoked@fixture.invalid', 'active') returning id into v_p_revoked;
  insert into app.profile (auth_user_id, email, status) values (v_inactive, 'zz23-inactive@fixture.invalid', 'inactive') returning id into v_p_inactive;
  insert into app.profile (auth_user_id, email, status) values (v_admin, 'zz23-admin@fixture.invalid', 'active') returning id into v_p_admin;
  insert into app.profile (auth_user_id, email, status) values (v_none, 'zz23-none@fixture.invalid', 'active');

  insert into app.app_access (profile_id, app, revoked_at) values
    (v_p_dam, 'dam', null),
    (v_p_sg, 'sg', null),
    (v_p_revoked, 'sg', now()),
    (v_p_inactive, 'sg', null);

  insert into app.user_role (profile_id, role_id, revoked_at)
  select v_p_admin, r.id, null from app.role r where r.slug = 'administrator';

  -- Matrix checks on public.has_app_access.
  if not public.has_app_access(v_dam, 'popdam') or public.has_app_access(v_dam, 'styleguides') then
    raise exception '2.3 contract: active dam user matrix wrong';
  end if;
  if not public.has_app_access(v_sg, 'styleguides') or public.has_app_access(v_sg, 'popdam') then
    raise exception '2.3 contract: active sg user matrix wrong';
  end if;
  if public.has_app_access(v_revoked, 'styleguides') then
    raise exception '2.3 contract: revoked sg user was allowed';
  end if;
  if public.has_app_access(v_inactive, 'styleguides') then
    raise exception '2.3 contract: inactive profile was allowed';
  end if;
  if not public.has_app_access(v_admin, 'popdam') or not public.has_app_access(v_admin, 'styleguides') then
    raise exception '2.3 contract: active administrator was denied';
  end if;
  if public.has_app_access(v_none, 'popdam') or public.has_app_access(v_none, 'styleguides') then
    raise exception '2.3 contract: unentitled user was allowed';
  end if;
  if public.has_app_access(null, 'popdam') or public.has_app_access(v_dam, null) then
    raise exception '2.3 contract: null arguments were allowed';
  end if;

  -- Verify public.style_guide_file_tags RLS reads app.has_app_access('sg').
  insert into public.style_guide_tags (id, tag, normalized_tag, display_name, facet)
  values (v_tag_id, 'zz-23-contract-tag', 'zz-23-contract-tag', 'ZZ 23 Contract Tag', 'other');

  insert into public.style_guide_files (id, root_label, relative_path, directory_path, filename, basename_no_ext, normalized_name, file_extension, is_active)
  values (v_file_id, 'styleguides', 'zz-23/contract.pdf', 'zz-23', 'contract.pdf', 'contract', 'contract', 'pdf', true);

  insert into public.style_guide_file_tags (style_guide_file_id, tag_id, source, status)
  values (v_file_id, v_tag_id, 'manual', 'accepted');

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', v_sg::text, 'role', 'authenticated')::text, true);
  select count(*) into v_count from public.style_guide_file_tags where style_guide_file_id = v_file_id;
  if v_count <> 1 then
    raise exception '2.3 contract: active sg user could not read style_guide_file_tags (got %)', v_count;
  end if;

  perform set_config('request.jwt.claims', json_build_object('sub', v_revoked::text, 'role', 'authenticated')::text, true);
  select count(*) into v_count from public.style_guide_file_tags where style_guide_file_id = v_file_id;
  if v_count <> 0 then
    raise exception '2.3 contract: revoked sg user read style_guide_file_tags (got %)', v_count;
  end if;

  perform set_config('request.jwt.claims', json_build_object('sub', v_none::text, 'role', 'authenticated')::text, true);
  select count(*) into v_count from public.style_guide_file_tags where style_guide_file_id = v_file_id;
  if v_count <> 0 then
    raise exception '2.3 contract: unentitled user read style_guide_file_tags (got %)', v_count;
  end if;
end $contracts$;

rollback;
