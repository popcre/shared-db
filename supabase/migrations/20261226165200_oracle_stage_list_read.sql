-- u2giants/theoracle#2197: Oracle names the step that makes a sample late, so it
-- compares real days with the live stage days. Read-only: SELECT and one read
-- policy on three tables. Rollback: revoke these grants, drop the policies.

do $$
declare
  t text;
begin
  perform set_config('lock_timeout', '5s', true);
  grant usage on schema plm to oracle_directory_reader;
  foreach t in array array['stage_list', 'stage', 'stage_duration'] loop
    execute format('grant select on plm.%I to oracle_directory_reader', t);
    execute format('drop policy if exists oracle_directory_reader_read on plm.%I', t);
    execute format('create policy oracle_directory_reader_read on plm.%I '
                   'for select to oracle_directory_reader using (true)', t);
  end loop;
end $$;
