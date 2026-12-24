-- Contract (popcre/designflow-backend#845): the live backend role reads id,
-- itemheader_id_fk and attachments of dflow_prod."licensingStatus", writes only
-- attachments, and cannot add or remove entries.
do $contract$
declare
  v_read text;
  v_write text;
begin
  select string_agg(a.attname, ',' order by a.attname) filter (where has_column_privilege('designflow_prod_backend_grants', a.attrelid, a.attnum, 'SELECT')),
         string_agg(a.attname, ',' order by a.attname) filter (where has_column_privilege('designflow_prod_backend_grants', a.attrelid, a.attnum, 'UPDATE'))
    into v_read, v_write
    from pg_attribute a
   where a.attrelid = 'dflow_prod."licensingStatus"'::regclass and a.attnum > 0 and not a.attisdropped;
  if v_read is distinct from 'attachments,id,itemheader_id_fk' then
    raise exception 'designflow_prod_backend_grants reads the wrong columns of licensingStatus: %', v_read;
  end if;
  if v_write is distinct from 'attachments' then
    raise exception 'designflow_prod_backend_grants writes the wrong columns of licensingStatus: %', v_write;
  end if;
  if has_table_privilege('designflow_prod_backend_grants', 'dflow_prod."licensingStatus"', 'INSERT,DELETE,TRUNCATE')
     or has_any_column_privilege('designflow_prod_backend_grants', 'dflow_prod."licensingStatus"', 'INSERT') then
    raise exception 'designflow_prod_backend_grants can add or remove licensing feedback entries';
  end if;
  if not has_column_privilege('designflow_prod_backend_runtime', 'dflow_prod."licensingStatus"', 'attachments', 'UPDATE') then
    raise exception 'designflow_prod_backend_runtime does not inherit the licensing feedback access';
  end if;
end
$contract$;
