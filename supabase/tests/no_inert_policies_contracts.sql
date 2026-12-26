-- #8171: no table may carry an access rule (policy) while its row security is off. Postgres
-- ignores such a rule, so a reader believes the table is protected by it, and switching row
-- security on later would make it the only way in.
--
-- Run as an advisory step by .github/workflows/database-contract-tests.yml, which first runs
-- the change's own migrations again: the replay builds the DesignFlow tables after the
-- migrations, so one that skips a missing table would otherwise never be checked.
--
-- Not covered: schemas Supabase manages, and the two rules named below. Those come from
-- 20261225152606, which 20261225152708 replaced before it ever reached production, so only
-- the replay has them. Do not add a rule here that production has.
begin;

do $contracts$
declare
  v_found text;
begin
  select string_agg(format('%s: %s', c.oid::regclass, p.polname), E'\n' order by c.oid::regclass::text, p.polname)
    into v_found
    from pg_policy p
    join pg_class c on c.oid = p.polrelid
    join pg_namespace n on n.oid = c.relnamespace
   where not c.relrowsecurity
     and n.nspname !~ '^pg_'
     and n.nspname not in ('information_schema', 'auth', 'storage', 'realtime', '_realtime',
         'extensions', 'graphql', 'graphql_public', 'vault', 'cron', 'net', 'pgbouncer',
         'repack', 'supabase_functions', 'supabase_migrations')
     and not (n.nspname = 'dflow_prod' and p.polname = 'backend_select'
              and c.relname in ('item_product_description', 'mg_combination_description'));
  if v_found is not null then
    raise exception E'FAILED: no table has a policy while row security is off. Keep the grant and remove the policy on:\n%', v_found;
  end if;
  raise notice 'PASSED: no table has a policy while row security is off';
end
$contracts$;

rollback;
