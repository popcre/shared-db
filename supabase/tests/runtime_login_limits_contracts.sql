-- Contract for #8164: a mistake in one application cannot run, wait or hold
-- connections without end. Runs inside the usual rolled-back transaction.

begin;

create function pg_temp.role_setting_ms(p_role name, p_setting text)
returns bigint language sql stable as $function$
  -- rolconfig keeps the text as written, so '60s' and '1min' must compare equal.
  select (extract(epoch from
           case when split_part(c, '=', 2) ~ '^[0-9]+$'
                then (split_part(c, '=', 2) || ' milliseconds')::interval
                else split_part(c, '=', 2)::interval end) * 1000)::bigint
    from pg_roles r cross join lateral unnest(r.rolconfig) c
   where r.rolname = p_role and split_part(c, '=', 1) = p_setting
$function$;

-- Every login that is not the platform's own. A new application login must bring
-- its limits with it; do not add it to this list to make the test pass.
create function pg_temp.unlimited_logins()
returns table (login name, problem text) language sql stable as $function$
  select r.rolname, p.problem
    from pg_roles r
    cross join lateral (values
      (case when coalesce(pg_temp.role_setting_ms(r.rolname, 'statement_timeout'), 0) = 0
            then 'no statement timeout' end),
      (case when r.rolconnlimit < 0 then 'no connection limit' end)
    ) p(problem)
   where r.rolcanlogin and p.problem is not null
     and r.rolname not in (
       'postgres', 'authenticator', 'pgbouncer', 'cli_login_postgres',
       'supabase_admin', 'supabase_auth_admin', 'supabase_etl_admin',
       'supabase_functions_admin', 'supabase_read_only_user',
       'supabase_replication_admin', 'supabase_storage_admin')
$function$;

do $test$
declare
  bad text;
  want record;
begin
  -- every application login has a statement timeout
  -- every application login has a connection limit
  select string_agg(format('%s: %s', login, problem), '; ' order by login, problem)
    into bad from pg_temp.unlimited_logins();
  if bad is not null then
    raise exception 'application logins without limits: %', bad;
  end if;

  -- The exact released values. Some of these logins are NOLOGIN on a replayed
  -- database, so they are named here as well as covered by the rule above.
  for want in select * from (values
    ('designflow_prod_backend_runtime',      60000,  30000, 20),
    ('designflow_prod_item_master_runtime',  60000,  30000, 10),
    ('designflow_prod_tracking_runtime',     60000,  30000, 10),
    ('designflow_prod_data_sync_runtime',   120000,  60000, 10),
    ('dam_image_embed_login',                60000,  60000, 10),
    ('designflow_hts_prod_runtime',         180000,  60000, 20),
    ('designflow_hts_prod_worker',          180000,  60000, 20),
    ('designflow_hts_alsand_runtime',       180000,  60000, 10),
    ('designflow_hts_alsand_worker',        120000,  60000,  8),
    ('designflow_hts_evaluation_reader',    120000,  60000, 20),
    ('ai_devops_provider_reporter',          30000,  10000,  5),
    ('monitor_ai_routing_runtime',           30000,  10000,  5)
  ) v(login, statement_ms, lock_ms, connections)
  loop
    if pg_temp.role_setting_ms(want.login, 'statement_timeout') is distinct from want.statement_ms
       or pg_temp.role_setting_ms(want.login, 'lock_timeout') is distinct from want.lock_ms
       or pg_temp.role_setting_ms(want.login, 'idle_in_transaction_session_timeout') is distinct from 600000
       or (select rolconnlimit from pg_roles where rolname = want.login) is distinct from want.connections
    then
      raise exception 'login % does not carry its released limits', want.login;
    end if;
  end loop;

  -- The rule itself works: a login added without limits is caught on both counts.
  create role zz_contract_8164_unlimited login;
  if (select count(*) from pg_temp.unlimited_logins()
       where login = 'zz_contract_8164_unlimited') <> 2 then
    raise exception 'a login without limits was not detected';
  end if;
  drop role zz_contract_8164_unlimited;
end
$test$;

rollback;
