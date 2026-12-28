-- #8597 (popcre/designflow-backend#1198): nullable sessions_valid_from timestamptz on
-- dflow_prod.users and dflow_prod.vendor, with least-privilege column SELECT grants.
-- Asserted on the NOLOGIN grant roles (CI replay cannot rebuild every runtime membership).
do $test$
declare
  t text;
  r text;
  col_type text;
  col_nullable text;
begin
  foreach t in array array['dflow_prod.users', 'dflow_prod.vendor'] loop
    select c.data_type, c.is_nullable
      into col_type, col_nullable
      from information_schema.columns c
     where c.table_schema = split_part(t, '.', 1)
       and c.table_name = split_part(t, '.', 2)
       and c.column_name = 'sessions_valid_from';

    if col_type is distinct from 'timestamp with time zone'
       or col_nullable is distinct from 'YES' then
      raise exception '%.sessions_valid_from must be nullable timestamptz (got type=%, nullable=%)',
        t, col_type, col_nullable;
    end if;

    -- Backend reads and writes sessions_valid_from on both tables.
    if not has_column_privilege('designflow_prod_backend_grants', t, 'sessions_valid_from', 'SELECT')
       or not has_column_privilege('designflow_prod_backend_grants', t, 'sessions_valid_from', 'UPDATE') then
      raise exception 'designflow_prod_backend_grants lacks SELECT/UPDATE on %.sessions_valid_from', t;
    end if;

    -- item-master, tracking, and ai_readonly_reader get SELECT only (no write).
    foreach r in array array['designflow_prod_item_master_grants', 'designflow_prod_tracking_grants', 'ai_readonly_reader'] loop
      if not has_column_privilege(r, t, 'sessions_valid_from', 'SELECT') then
        raise exception '% lacks SELECT on %.sessions_valid_from', r, t;
      end if;
      if has_column_privilege(r, t, 'sessions_valid_from', 'INSERT')
         or has_column_privilege(r, t, 'sessions_valid_from', 'UPDATE')
         or has_table_privilege(r, t, 'DELETE') then
        raise exception '% gained write access on %.sessions_valid_from', r, t;
      end if;
    end loop;

    -- Browser API roles must have no access to either column.
    foreach r in array array['anon', 'authenticated'] loop
      if has_column_privilege(r, t, 'sessions_valid_from', 'SELECT')
         or has_column_privilege(r, t, 'sessions_valid_from', 'INSERT')
         or has_column_privilege(r, t, 'sessions_valid_from', 'UPDATE')
         or has_table_privilege(r, t, 'DELETE') then
        raise exception '% must have no access on %.sessions_valid_from', r, t;
      end if;
    end loop;
  end loop;
end
$test$;
