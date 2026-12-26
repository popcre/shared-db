-- Contract test for migration 20261226164608 (#8152): who may run the seven
-- PopCRM Overview functions. All fixture changes are rolled back.
--   1. authenticated holds EXECUTE; anon and PUBLIC do not.
--   2. a non-CRM user is refused by each overview function.
--   3. a CRM user can run each one.
begin;

do $$
declare
  v_sigs text[] := array[
    'api.crm_overview_counts()',
    'api.crm_overview_email_counts()',
    'api.crm_overview_email_volume(integer)',
    'api.crm_overview_pending_approvals(integer)',
    'api.crm_overview_pipeline_stages()',
    'api.crm_overview_recent_meetings(integer)',
    'api.crm_overview_recent_unrouted(integer)'
  ];
  v_sig text;
  v_call text;
  v_refused boolean;
  v_allowed_profile uuid; v_allowed_auth uuid;
  v_denied_profile uuid;  v_denied_auth uuid;
begin
  foreach v_sig in array v_sigs loop
    if to_regprocedure(v_sig) is null then
      raise exception 'missing %', v_sig;
    end if;
    if not has_function_privilege('authenticated', v_sig, 'execute') then
      raise exception 'authenticated lacks EXECUTE on %: the PopCRM Overview page is refused', v_sig;
    end if;
    if has_function_privilege('anon', v_sig, 'execute') then
      raise exception 'overview functions stay closed to anon: % is open', v_sig;
    end if;
    if exists (
      select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      where p.oid = to_regprocedure(v_sig) and a.grantee = 0 and a.privilege_type = 'EXECUTE'
    ) then
      raise exception 'PUBLIC may EXECUTE %', v_sig;
    end if;
  end loop;

  select p.id, p.auth_user_id into v_allowed_profile, v_allowed_auth
  from app.profile p where p.status = 'active' and p.auth_user_id is not null
  order by p.created_at, p.id limit 1 offset 0;
  select p.id, p.auth_user_id into v_denied_profile, v_denied_auth
  from app.profile p where p.status = 'active' and p.auth_user_id is not null
  order by p.created_at, p.id limit 1 offset 1;
  if v_denied_profile is null then
    raise exception 'fixture requires two active authenticated profiles';
  end if;
  delete from app.app_access where profile_id in (v_allowed_profile, v_denied_profile) and app = 'crm';
  delete from app.user_role where profile_id in (v_allowed_profile, v_denied_profile);
  insert into app.app_access (profile_id, app) values (v_allowed_profile, 'crm');

  perform set_config('role', 'authenticated', true);
  foreach v_sig in array v_sigs loop
    v_call := 'select count(*) from ' || replace(v_sig, '(integer)', '(5)');

    perform set_config('request.jwt.claim.sub', v_denied_auth::text, true);
    v_refused := false;
    begin
      execute v_call;
    exception when insufficient_privilege then
      -- The refusal must come from the function's own CRM check, not the grant.
      if sqlerrm like 'permission denied for function%' then raise; end if;
      v_refused := true;
    end;
    if not v_refused then
      raise exception 'a non-CRM user was not refused by %', v_sig;
    end if;

    perform set_config('request.jwt.claim.sub', v_allowed_auth::text, true);
    execute v_call;
  end loop;
  perform set_config('role', 'none', true);
end
$$;

rollback;
