begin;

do $$
declare
  v_user_id uuid;
  v_profile_id uuid;
  v_customer_count bigint;
  v_factory_count bigint;
begin
  select p.auth_user_id, p.id
    into v_user_id, v_profile_id
  from app.profile p
  order by p.created_at
  limit 1;

  if v_user_id is null then
    raise exception 'No existing profile is available for the rollback-only DAM access contract test';
  end if;

  update app.profile set status = 'active' where id = v_profile_id;
  delete from app.user_role where profile_id = v_profile_id;

  insert into app.app_access (profile_id, app, revoked_at)
  values (v_profile_id, 'dam'::app.app_name, null)
  on conflict (profile_id, app) do update set revoked_at = null;

  perform set_config('request.jwt.claim.sub', v_user_id::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  if not public.has_app_access(v_user_id, 'popdam') then
    raise exception 'Shared DAM access fixture was not recognized by public.has_app_access';
  end if;
  select count(*) into v_customer_count from api.dam_customer_list;
  select count(*) into v_factory_count from api.dam_factory_list;

  if v_customer_count = 0 then
    raise exception 'DAM-access user received zero customer picker rows';
  end if;
  if v_factory_count = 0 then
    raise exception 'DAM-access user received zero vendor picker rows';
  end if;

  -- Revoking shared DAM access removes access from both the helper and picker views.
  update app.app_access
  set revoked_at = now()
  where profile_id = v_profile_id and app = 'dam'::app.app_name;

  if public.has_app_access(v_user_id, 'popdam') then
    raise exception 'Revoked DAM access fixture was still allowed by public.has_app_access';
  end if;
  if (select count(*) from api.dam_customer_list) <> 0
     or (select count(*) from api.dam_factory_list) <> 0 then
    raise exception 'Revoked DAM access fixture still saw picker rows';
  end if;
end
$$;

rollback;
