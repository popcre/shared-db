-- derived-from: none
-- #7548 SANDBOX TEST DATA ONLY (DesignFlow non-production project). Claim #8025.
-- Never for shared preview or production: registered as sandbox-only scope, and
-- the block below refuses to run wherever schema dflow_prod exists.
-- No structure change. Adds, for the owner's own active sandbox DesignFlow
-- account(s): a clearly marked app.profile when no profile has that email (so
-- factory-approval uploads can record an uploader), and one unread test renewal
-- reminder. Prints yes/no and counts only, never an address.
-- A profile whose email matches also blocks a later Supabase Auth sign-up with
-- that email on this sandbox project; remove the test rows if that is needed.
-- Rollback:
--   delete from app.notification where payload->>'test' = 'shared-db-7548';
--   delete from app.profile where provider = 'sandbox-test-7548';

set lock_timeout = '5s';
set statement_timeout = '2min';

-- Its own statement, as in 20261226015814: the sandbox route conditions any
-- statement that names dflow_prod on that schema existing, so this one must not
-- hold the work below. A raise here aborts the whole file.
do $$
begin
  if to_regnamespace('dflow_prod') is not null then
    raise exception '#7548/20261226015915 self-check: schema dflow_prod exists here — refusing; nothing was written'
      using errcode = 'feature_not_supported';
  end if;
end $$;

do $$
declare
  v_emails text[];
  v_count integer;
  v_added integer;
begin
  if to_regclass('dflow.users') is null or to_regclass('app.profile') is null
     or to_regclass('app.notification') is null then
    raise exception '#7548/20261226015915 self-check: dflow.users, app.profile or app.notification is missing'
      using errcode = 'feature_not_supported';
  end if;

  -- Can the applying login (the sandbox backend uses the same one) read app.profile?
  raise notice '#7548 applying role is postgres: %', current_user = 'postgres';
  raise notice '#7548 applying role bypasses row security: %',
    (select rolbypassrls or rolsuper from pg_roles where rolname = current_user);
  raise notice '#7548 applying role can select app.profile: %',
    has_table_privilege(current_user, 'app.profile', 'select');
  raise notice '#7548 row security enabled on app.profile: %',
    (select relrowsecurity from pg_class where oid = 'app.profile'::regclass);

  select coalesce(array_agg(distinct lower(btrim(u.email))), '{}')
    into v_emails
    from dflow.users u
   where lower(btrim(coalesce(u.status, ''))) = 'active'
     and nullif(btrim(u.email), '') is not null
     and lower(btrim(concat_ws(' ', btrim(u.name), nullif(btrim(u.lastname), ''))))
         in ('albert', 'albert hazan');

  raise notice '#7548 matching active sandbox accounts: %', cardinality(v_emails);
  if cardinality(v_emails) > 3 then
    raise exception '#7548/20261226015915 self-check: % accounts match; refusing to add test data', cardinality(v_emails)
      using errcode = 'feature_not_supported';
  end if;

  select count(*) into v_count from unnest(v_emails) e
   where exists (select 1 from app.profile p where lower(p.email::text) = e and p.status = 'active');
  raise notice '#7548 of those, with an active profile before: %', v_count;

  select count(*) into v_count from unnest(v_emails) e
   where exists (select 1 from app.profile p where lower(p.email::text) = e and p.status <> 'active');
  raise notice '#7548 of those, with a non-active profile (left unchanged): %', v_count;

  insert into app.profile (email, display_name, provider, status)
  select e, 'SANDBOX TEST profile (shared-db #7548)', 'sandbox-test-7548', 'active'
    from unnest(v_emails) e
   where not exists (select 1 from app.profile p where lower(p.email::text) = e);
  get diagnostics v_added = row_count;
  raise notice '#7548 test profiles added: %', v_added;

  select count(*) into v_count from unnest(v_emails) e
   where exists (select 1 from app.profile p where lower(p.email::text) = e and p.status = 'active');
  raise notice '#7548 accounts the email lookup now resolves: %', v_count;

  -- One unread reminder for the profile the lookup returns (oldest active one).
  insert into app.notification (profile_id, app, title, body, payload)
  select p.id, 'plm'::app.app_name,
         'SANDBOX TEST reminder (shared-db #7548)',
         'Test reminder for the factory approval check. Not a real expiry; mark it read.',
         jsonb_build_object('kind', 'factory_approval_renewal', 'test', 'shared-db-7548')
    from unnest(v_emails) e
    cross join lateral (
      select id from app.profile
       where lower(email::text) = e and status = 'active'
       order by created_at, id limit 1
    ) p
   where not exists (
     select 1 from app.notification n
      where n.profile_id = p.id and n.payload->>'test' = 'shared-db-7548'
   );
  get diagnostics v_added = row_count;
  raise notice '#7548 test reminders added: %', v_added;
end $$;
