-- CRM access on sign-up: a new account gets app 'crm' only when its whole address is one
-- local part at popcre.com, in any letter case. Every other address gets no 'crm' row, and an
-- invitation to another app does not change that. Runs the real triggers on auth.users;
-- everything is rolled back.
begin;

-- outside invitee gets no crm access
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-crm-' || v_id || '@partner.example.com';
begin
  insert into public.invitations (email, apps) values (v_email, array['popdam']::public.app_name[]);
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"email"}');
  if not exists (select 1 from app.profile where auth_user_id = v_id) then
    raise exception 'outside invitee: no app.profile row was created for the new user';
  end if;
  if exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
             where p.auth_user_id = v_id and a.app = 'crm') then
    raise exception 'outside invitee: an address outside popcre.com was granted crm access';
  end if;
end $$;

-- outside invitee still gets popdam access
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-crm-' || v_id || '@partner.example.com';
begin
  insert into public.invitations (email, apps) values (v_email, array['popdam']::public.app_name[]);
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"email"}');
  if not exists (select 1 from app.profile where auth_user_id = v_id) then
    raise exception 'outside invitee: no app.profile row was created for the new user';
  end if;
  if not exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
                 where p.auth_user_id = v_id and a.app = 'dam'::app.app_name and a.revoked_at is null) then
    raise exception 'outside invitee: dam access was not granted from the invitation';
  end if;
  if not exists (select 1 from public.invitations where lower(email) = v_email and accepted_at is not null) then
    raise exception 'outside invitee: the invitation was not marked accepted';
  end if;
end $$;

-- lookalike domain gets no crm access
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-crm-' || v_id || '@' || 'popcre.com' || '.evil.example';
begin
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if not exists (select 1 from app.profile where auth_user_id = v_id) then
    raise exception 'lookalike domain: no app.profile row was created for the new user';
  end if;
  if exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
             where p.auth_user_id = v_id and a.app = 'crm') then
    raise exception 'lookalike domain: a look-alike domain address was granted crm access';
  end if;
end $$;

-- double-at address gets no crm access
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-crm-' || v_id || '@x@' || 'popcre.com';
begin
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if not exists (select 1 from app.profile where auth_user_id = v_id) then
    raise exception 'double-at address: no app.profile row was created for the new user';
  end if;
  if exists (select 1 from app.app_access a join app.profile p on p.id = a.profile_id
             where p.auth_user_id = v_id and a.app = 'crm') then
    raise exception 'double-at address: an address with two @ signs was granted crm access';
  end if;
end $$;

-- employee gets crm access regardless of case
do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'ZZ-Crm-' || v_id || '@' || 'POPCRE.com';
  v_count integer;
begin
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  if not exists (select 1 from app.profile where auth_user_id = v_id) then
    raise exception 'mixed-case employee: no app.profile row was created for the new user';
  end if;
  select count(*) into v_count
  from app.app_access a join app.profile p on p.id = a.profile_id
  where p.auth_user_id = v_id and a.app = 'crm' and a.revoked_at is null;
  if v_count <> 1 then
    raise exception 'mixed-case employee: expected exactly one unrevoked crm row, found %', v_count;
  end if;
end $$;

-- revoked crm access is not restored
-- auth.users ids are unique, so the same function is run again for the same account through
-- a temporary table with the columns it reads.
create temp table zz_crm_repeat_signup (
  id uuid, email character varying, raw_user_meta_data jsonb, raw_app_meta_data jsonb
) on commit drop;
create trigger zz_crm_repeat_signup after insert on zz_crm_repeat_signup
  for each row execute function app.handle_new_auth_user();

do $$
declare
  v_id uuid := gen_random_uuid();
  v_email text := 'zz-crm-' || v_id || '@' || 'popcre.com';
  v_profile_id uuid;
  v_revoked timestamptz := '2026-01-01T00:00:00Z';
begin
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{}', '{"provider":"azure"}');
  select id into strict v_profile_id from app.profile where auth_user_id = v_id;
  update app.app_access set revoked_at = v_revoked where profile_id = v_profile_id and app = 'crm';
  if not found then
    raise exception 'revoked employee: no crm row to revoke';
  end if;

  insert into zz_crm_repeat_signup (id, email, raw_user_meta_data, raw_app_meta_data)
  values (v_id, v_email, '{"full_name":"ZZ repeat"}', '{"provider":"azure"}');
  -- Proves the second run really reached this profile.
  if (select display_name from app.profile where id = v_profile_id) is distinct from 'ZZ repeat' then
    raise exception 'revoked employee: the repeat sign-up did not run';
  end if;
  if (select array_agg(revoked_at) from app.app_access where profile_id = v_profile_id and app = 'crm')
     is distinct from array[v_revoked] then
    raise exception 'revoked employee: crm access was restored';
  end if;
end $$;

rollback;
