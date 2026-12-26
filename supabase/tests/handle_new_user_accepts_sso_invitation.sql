-- shared-db#8227 / u2giants/popdam3#2033: joining through single sign-on accepts the
-- person's own pending invitation and changes nothing else. Runs the real triggers on
-- auth.users; everything is rolled back.
begin;

-- single sign-on sign-up accepts its pending invite
do $$
declare
  v_provider text;
  v_id uuid;
  v_email text;
  v_other text;
  v_earlier timestamptz := '2026-01-01T00:00:00Z';
begin
  foreach v_provider in array array['azure', 'authentik'] loop
    v_id := gen_random_uuid();
    v_email := 'zz-8227-' || v_id || '@fixture.invalid';
    v_other := 'zz-8227-other-' || v_id || '@fixture.invalid';
    -- The invited address is stored in another letter case, with an admin role and PopSG.
    insert into public.invitations (email, role, apps)
    values (upper(v_email), 'admin', array['styleguides']::public.app_name[]);
    insert into public.invitations (email) values (v_other);

    insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
    values (v_id, v_email, '{}', jsonb_build_object('provider', v_provider));

    if (select accepted_at from public.invitations where email = upper(v_email)) is null then
      raise exception '% sign-up left its invitation pending', v_provider;
    end if;
    if (select accepted_at from public.invitations where email = v_other) is not null then
      raise exception '% sign-up accepted another person''s invitation', v_provider;
    end if;
    -- The invitation's role and apps are still not applied in this branch.
    if (select array_agg(role::text order by role::text) from public.user_roles where user_id = v_id)
       is distinct from array['user'] then
      raise exception '% sign-up roles changed', v_provider;
    end if;
    if exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
               where p.auth_user_id = v_id and a.app = 'sg'::app.app_name and a.revoked_at is null) then
      raise exception '% sign-up applied ignored invitation styleguides app access', v_provider;
    end if;
  end loop;

  -- @popcre.com SSO gets shared dam access from app.handle_new_auth_user, not pending sg invite.
  v_id := gen_random_uuid();
  v_email := 'zz-8227-' || v_id || '@' || 'popcre.com';
  insert into public.invitations (email, role, apps)
  values (v_email, 'admin', array['styleguides']::public.app_name[]);
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if not exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
                 where p.auth_user_id = v_id and a.app = 'dam'::app.app_name and a.revoked_at is null) then
    raise exception 'employee azure sign-up did not receive shared dam access';
  end if;
  if exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
             where p.auth_user_id = v_id and a.app = 'sg'::app.app_name) then
    raise exception 'employee azure sign-up applied ignored pending styleguides invite';
  end if;

  -- An invitation that was already accepted keeps its original time.
  v_id := gen_random_uuid();
  v_email := 'zz-8227-' || v_id || '@fixture.invalid';
  insert into public.invitations (email, accepted_at) values (v_email, v_earlier);
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if (select accepted_at from public.invitations where email = v_email) is distinct from v_earlier then
    raise exception 'an accepted invitation was changed';
  end if;
end $$;

-- sign-up without an invite is unchanged
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-8227-' || v_id || '@fixture.invalid';
  v_before bigint;
begin
  select count(*) into v_before from public.invitations where accepted_at is null;
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if not exists (select 1 from public.profiles where user_id = v_id and email = v_email) then
    raise exception 'uninvited single sign-on sign-up got no profile';
  end if;
  if (select count(*) from public.invitations where accepted_at is null) <> v_before then
    raise exception 'uninvited sign-up changed an invitation';
  end if;

  begin
    insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
    values (gen_random_uuid(), 'zz-8227-refused@fixture.invalid', '{}', '{"provider":"email"}');
    raise exception 'uninvited email sign-up was allowed';
  exception when raise_exception then
    if sqlerrm <> 'Access denied: no valid invitation found for zz-8227-refused@fixture.invalid' then
      raise;
    end if;
  end;
end $$;

-- The email branch still applies the invited role and apps and accepts the invitation.
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-8227-' || v_id || '@fixture.invalid';
begin
  insert into public.invitations (email, apps) values (v_email, array['styleguides']::public.app_name[]);
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"email"}');
  if (select accepted_at from public.invitations where email = v_email) is null
     or not exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
                    where p.auth_user_id = v_id and a.app = 'sg'::app.app_name and a.revoked_at is null)
     or exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
                where p.auth_user_id = v_id and a.app = 'crm'::app.app_name) then
    raise exception 'invited email sign-up regressed';
  end if;
end $$;

rollback;
