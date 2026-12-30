-- Contract for migration 20261226165200: oracle_directory_reader sees every row
-- of the three stage tables and writes none.
do $contract$
declare
  t text;
begin
  foreach t in array array['stage_list', 'stage', 'stage_duration'] loop
    if not has_table_privilege('oracle_directory_reader', 'plm.' || t, 'SELECT') then
      raise exception 'oracle_directory_reader cannot read plm.%', t;
    end if;
    if has_table_privilege('oracle_directory_reader', 'plm.' || t, 'INSERT,UPDATE,DELETE,TRUNCATE')
       or has_any_column_privilege('oracle_directory_reader', 'plm.' || t, 'INSERT,UPDATE') then
      raise exception 'oracle_directory_reader can write plm.%', t;
    end if;
    if (select count(*) from pg_policies p
         where p.schemaname = 'plm' and p.tablename = t and p.cmd = 'SELECT'
           and p.policyname = 'oracle_directory_reader_read' and p.qual = 'true'
           and p.roles = '{oracle_directory_reader}') <> 1 then
      raise exception 'expected one read policy for oracle_directory_reader on plm.%', t;
    end if;
  end loop;
  -- Its neighbours stay closed.
  if has_table_privilege('oracle_directory_reader', 'plm.prod_stage_progress', 'SELECT') then
    raise exception 'oracle_directory_reader reads plm.prod_stage_progress';
  end if;
end
$contract$;
