-- Contract for migration 20261226170203: oracle_directory_reader reads a Master
-- Data row's style number and cells, no other column, and writes nothing.
do $contract$
declare
  t constant text := 'public.style_tracker_rows';
  readable text[];
begin
  select array_agg(attname::text order by attname) into readable
    from pg_attribute
   where attrelid = t::regclass and attnum > 0 and not attisdropped
     and has_column_privilege('oracle_directory_reader', attrelid, attnum, 'SELECT');
  if readable is distinct from array['row_data', 'sku'] then
    raise exception 'oracle_directory_reader reads the wrong columns of %: %', t, readable;
  end if;
  if has_table_privilege('oracle_directory_reader', t, 'INSERT,UPDATE,DELETE,TRUNCATE')
     or has_any_column_privilege('oracle_directory_reader', t, 'INSERT,UPDATE') then
    raise exception 'oracle_directory_reader can write %', t;
  end if;
  if (select count(*) from pg_policies
       where schemaname = 'public' and tablename = 'style_tracker_rows'
         and policyname = 'oracle_directory_reader_read' and cmd = 'SELECT'
         and qual = 'true' and roles = '{oracle_directory_reader}') <> 1 then
    raise exception 'expected one read policy for oracle_directory_reader on %', t;
  end if;
end
$contract$;
