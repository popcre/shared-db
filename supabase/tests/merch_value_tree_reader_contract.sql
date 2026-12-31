-- Contract for migration 20261231174359 (#8788): function api.merch_value_tree() and
-- role merch_value_reader. The role runs that one function and reaches nothing else.

do $catalog$
declare
  v_name text;
begin
  if not exists (select 1 from pg_roles where rolname = 'merch_value_reader') then
    raise exception 'merch_value_reader is missing';
  end if;
  if exists (select 1 from pg_roles where rolname = 'merch_value_reader'
             and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls or rolinherit)) then
    raise exception 'merch_value_reader has an unexpected role attribute';
  end if;
  if not exists (select 1 from pg_proc p where p.oid = to_regprocedure('api.merch_value_tree()')
                 and p.provolatile = 's' and p.prosecdef
                 and p.proargnames = array['division', 'mg_type', 'category', 'code', 'name', 'parent', 'items']) then
    raise exception 'api.merch_value_tree() is missing or has another shape';
  end if;
  if not has_function_privilege('merch_value_reader', 'api.merch_value_tree()', 'EXECUTE') then
    raise exception 'merch_value_reader cannot run api.merch_value_tree()';
  end if;
  foreach v_name in array array['anon', 'authenticated', 'service_role'] loop
    if has_function_privilege(v_name, 'api.merch_value_tree()', 'EXECUTE') then
      raise exception '% can run api.merch_value_tree()', v_name;
    end if;
  end loop;
  if has_schema_privilege('merch_value_reader', 'dflow_prod', 'USAGE')
     or has_schema_privilege('merch_value_reader', 'api', 'CREATE') then
    raise exception 'merch_value_reader reaches further than its one function';
  end if;
  foreach v_name in array array['dflow_prod."merchGroup"', 'dflow_prod."itemHeader"', 'dflow_prod.users'] loop
    if to_regclass(v_name) is not null and has_table_privilege('merch_value_reader', v_name, 'SELECT, INSERT, UPDATE, DELETE') then
      raise exception 'merch_value_reader can reach %', v_name;
    end if;
  end loop;
end
$catalog$;
