-- Contract tests for 20261226164507_popdam_readonly_query.sql (#8224, u2giants/popdam3#2032).
-- Runs inside a transaction that rolls back.
--
-- Both functions leave the transaction read-only, so every call goes through a helper that
-- undoes its own block and reports 'OK <json>' or '<sqlstate> <message>'. Calls run as
-- service_role, the only role that may execute both.

create function pg_temp.run(p_function text, p_query text) returns text
language plpgsql as $$
declare v jsonb; v_out text;
begin
  begin
    perform set_config('role', 'service_role', true);
    execute format('select public.%I($1)', p_function) into v using p_query;
    v_out := 'OK ' || v::text;
    raise exception using errcode = 'ZZ999';
  exception
    when sqlstate 'ZZ999' then null;
    when others then v_out := sqlstate || ' ' || sqlerrm;
  end;
  return v_out;
end $$;

create function pg_temp.expect(p_name text, p_function text, p_query text, p_like text) returns void
language plpgsql as $$
declare v text := pg_temp.run(p_function, p_query);
begin
  if v is null or v not like p_like then
    raise exception '%: expected %, got %', p_name, p_like, v;
  end if;
end $$;

-- A function that writes, callable by everyone, to prove the database refuses the write.
create table public.zz_readonly_probe (n integer);
insert into public.zz_readonly_probe values (1);
create function public.zz_readonly_probe_write() returns integer
language sql volatile security definer set search_path = '' as
$$ insert into public.zz_readonly_probe values (2) returning n $$;
grant execute on function public.zz_readonly_probe_write() to public;

insert into public.admin_config (key, value) values ('ZZ_READONLY_PROBE', '{"a": 1}'::jsonb);

do $$
declare
  v_role constant oid := (select oid from pg_roles where rolname = 'popdam_inspector');
  v_bad text;
  t record;
  v_direct bigint;
  v_got text;
begin
  -- Role: no login, no elevated attribute, member of nothing, no lasting CREATE.
  if v_role is null then raise exception 'role popdam_inspector is missing'; end if;
  if exists (select 1 from pg_roles where oid = v_role
             and (rolcanlogin or rolsuper or rolinherit or rolcreatedb or rolcreaterole or rolreplication)) then
    raise exception 'popdam_inspector has an unexpected attribute';
  end if;
  if exists (select 1 from pg_auth_members where member = v_role) then
    raise exception 'popdam_inspector is a member of another role';
  end if;
  if has_schema_privilege(v_role, 'public', 'CREATE') then
    raise exception 'popdam_inspector can still create objects in public';
  end if;

  -- SELECT and nothing else.
  select string_agg(format('%s:%s', c.oid::regclass, a.privilege_type), ', ') into v_bad
  from pg_class c cross join lateral aclexplode(c.relacl) a
  where a.grantee = v_role and a.privilege_type <> 'SELECT';
  if v_bad is not null then raise exception 'popdam_inspector holds more than SELECT: %', v_bad; end if;

  select string_agg(c.oid::regclass::text, ', ') into v_bad
  from pg_class c
  where c.relnamespace = 'public'::regnamespace
    and c.relname in ('agent_registrations', 'agent_pairings', 'helper_tokens', 'helper_devices',
                      'profiles', 'user_roles', 'invitations', 'app_access')
    and has_any_column_privilege(v_role, c.oid, 'SELECT');
  if v_bad is not null then raise exception 'popdam_inspector reads a withheld table: %', v_bad; end if;

  -- No other schema may open its tables to every role. "net" is checked inside the function.
  select string_agg(distinct n.nspname, ', ') into v_bad
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname not in ('pg_catalog', 'information_schema', 'public', 'net')
    and n.nspname !~ '^pg_'
    and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and has_schema_privilege(v_role, n.oid, 'USAGE')
    and has_table_privilege(v_role, c.oid, 'SELECT');
  if v_bad is not null then raise exception 'popdam_inspector can read schemas: %', v_bad; end if;

  -- Functions: owner, grants, pinned search_path, time limit.
  if (select proowner from pg_proc where oid = 'public.popdam_inspector_query(text)'::regprocedure) <> v_role then
    raise exception 'popdam_inspector_query is not owned by popdam_inspector';
  end if;
  for t in select f from unnest(array['public.popdam_inspector_query(text)', 'public.execute_readonly_query(text)']) f loop
    if has_function_privilege('anon', t.f, 'EXECUTE') or has_function_privilege('authenticated', t.f, 'EXECUTE')
       or not has_function_privilege('service_role', t.f, 'EXECUTE') then
      raise exception '%: only service_role may execute it', t.f;
    end if;
    -- inspector enforces its time limit: PostgREST applies this setting to the request.
    if not exists (select 1 from pg_proc where oid = t.f::regprocedure and prosecdef
                   and proconfig @> array['search_path=public, pg_temp', 'statement_timeout=15s']) then
      raise exception '%: search_path or the 15 second limit is not pinned', t.f;
    end if;
  end loop;

  -- Every granted table answers with the true row count.
  for t in
    select c.oid::regclass::text as rel
    from pg_class c cross join lateral aclexplode(c.relacl) a
    where a.grantee = v_role order by 1
  loop
    execute format('select count(*) from %s', t.rel) into v_direct;
    v_got := pg_temp.run('popdam_inspector_query', format('SELECT count(*) AS n FROM %s', t.rel));
    if v_got <> format('OK [{"n": %s}]', v_direct) then
      raise exception 'count of % differs: %, expected %', t.rel, v_got, v_direct;
    end if;
  end loop;
end $$;

-- ---- typed queries -------------------------------------------------------------------
select pg_temp.expect('inspector answers a normal read', 'popdam_inspector_query',
  $q$SELECT key, value FROM admin_config WHERE key = 'ZZ_READONLY_PROBE' -- note$q$,
  'OK [{"key": "ZZ_READONLY_PROBE", "value": {"a": 1}}]');
select pg_temp.expect('inspector answers no rows as an empty list', 'popdam_inspector_query',
  $q$SELECT key FROM admin_config WHERE key = 'ZZ_ABSENT'$q$, 'OK []');
select pg_temp.expect('inspector refuses a second statement', 'popdam_inspector_query',
  $q$SELECT 1) t; DELETE FROM public.zz_readonly_probe; SELECT 1 FROM (SELECT 1$q$, '42P11 %');
select pg_temp.expect('inspector refuses a writing function', 'popdam_inspector_query',
  $q$SELECT public.zz_readonly_probe_write()$q$, '25006 %');
select pg_temp.expect('inspector refuses a data-changing CTE', 'popdam_inspector_query',
  $q$WITH d AS (DELETE FROM public.zz_readonly_probe RETURNING 1) SELECT * FROM d$q$, '0A000 %');
select pg_temp.expect('inspector cannot re-enable writes', 'popdam_inspector_query',
  $q$SELECT set_config('transaction_read_only', 'off', true)$q$, '25001 %');
select pg_temp.expect('inspector cannot change role', 'popdam_inspector_query',
  $q$SELECT set_config('role', 'service_role', true)$q$, '42501 %');
select pg_temp.expect('inspector cannot read unlisted tables', 'popdam_inspector_query',
  $q$SELECT * FROM public.zz_readonly_probe$q$, '42501 %');
select pg_temp.expect('inspector cannot read another application''s schema', 'popdam_inspector_query',
  $q$SELECT * FROM plm.item$q$, '42501 %');
select pg_temp.expect('inspector hides stored values in errors', 'popdam_inspector_query',
  $q$SELECT key::integer FROM admin_config WHERE key = 'ZZ_READONLY_PROBE'$q$,
  '22P02 The query met a value it could not convert or calculate.');

-- Request headers of the server's own connection are blank.
select set_config('request.headers', '{"authorization":"zz-probe"}', true),
       set_config('request.jwt.claims', '{"role":"zz-probe"}', true);
select pg_temp.expect('inspector hides request headers', 'popdam_inspector_query',
  $q$SELECT current_setting('request.headers', true) AS h, current_setting('request.jwt.claims', true) AS c$q$,
  'OK [{"c": "", "h": ""}]');
select set_config('request.headers', '', true), set_config('request.jwt.claims', '', true);

-- A session setting changed by the text is undone.
do $$
declare v_before text := current_setting('work_mem');
begin
  begin
    perform set_config('role', 'service_role', true);
    perform public.popdam_inspector_query($q$SELECT set_config('work_mem', '65kB', false)$q$);
    if current_setting('work_mem') <> v_before then
      raise exception 'inspector left a session setting behind: %', current_setting('work_mem');
    end if;
    raise exception using errcode = 'ZZ999';
  exception when sqlstate 'ZZ999' then null;
  end;
end $$;

-- A session lock taken by the text is released, whether the query succeeds or fails.
select pg_temp.expect('inspector answers a query that takes a lock', 'popdam_inspector_query',
  $q$SELECT pg_try_advisory_lock(8224) AS l$q$, 'OK [{"l": true}]');
select pg_temp.expect('inspector refuses after taking a lock', 'popdam_inspector_query',
  $q$SELECT pg_try_advisory_lock(8224), public.zz_readonly_probe_write()$q$, '25006 %');
do $$
begin
  if exists (select 1 from pg_locks where locktype = 'advisory' and pid = pg_backend_pid() and objid = 8224) then
    raise exception 'inspector left a session lock behind';
  end if;
end $$;

-- While the shared request queue holds a row, nothing typed runs at all.
do $$
begin
  if to_regclass('net.http_request_queue') is null then
    raise warning 'SKIPPED net checks: pg_net is not installed here';
    return;
  end if;
  begin
    insert into net.http_request_queue (method, url, timeout_milliseconds) values ('GET', 'http://fixture.invalid', 1);
    perform pg_temp.expect('inspector stops while the shared request queue holds rows', 'popdam_inspector_query',
      'SELECT 1 AS n', '55000 The database inspector is unavailable%');
    raise exception using errcode = 'ZZ999';
  exception when sqlstate 'ZZ999' then null;
  end;
end $$;

-- ---- queries built by PopDAM server code ----------------------------------------------
select pg_temp.expect('execute_readonly_query answers as before', 'execute_readonly_query',
  $q$SELECT key, value FROM public.admin_config WHERE key = 'ZZ_READONLY_PROBE'$q$,
  'OK [{"key": "ZZ_READONLY_PROBE", "value": {"a": 1}}]');
select pg_temp.expect('execute_readonly_query answers a CTE', 'execute_readonly_query',
  $q$WITH a AS (SELECT 1 AS n) SELECT n FROM a$q$, 'OK [{"n": 1}]');
select pg_temp.expect('execute_readonly_query answers no rows as an empty list', 'execute_readonly_query',
  'SELECT 1 AS n WHERE false', 'OK []');
select pg_temp.expect('execute_readonly_query still reads the item list', 'execute_readonly_query',
  'SELECT count(*)::int AS cnt FROM api.plm_item_list e', 'OK [{"cnt": %}]');
select pg_temp.expect('execute_readonly_query accepts ordinary words in a search', 'execute_readonly_query',
  $q$SELECT 1 AS n WHERE 'Drop update create' ILIKE '%drop%'$q$, 'OK [{"n": 1}]');
select pg_temp.expect('execute_readonly_query keeps its message', 'execute_readonly_query',
  'DELETE FROM public.zz_readonly_probe', 'P0001 Only SELECT queries are allowed');
select pg_temp.expect('execute_readonly_query refuses writes: second statement', 'execute_readonly_query',
  $q$SELECT 1) t; DELETE FROM public.zz_readonly_probe; SELECT 1 FROM (SELECT 1$q$, '25006 %');
select pg_temp.expect('execute_readonly_query refuses writes: function', 'execute_readonly_query',
  $q$SELECT public.zz_readonly_probe_write()$q$, '25006 %');

do $$
begin
  if (select array_agg(n) from public.zz_readonly_probe) is distinct from array[1] then
    raise exception 'a refused query changed data';
  end if;
end $$;
