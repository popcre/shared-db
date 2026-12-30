-- Contract test for 20261230213625_data_sync_reads_recorded_mg_parents.sql
-- (popcre/designflow-data-syncing#600). Self-contained begin/rollback.
--
-- The nightly ColdLion copy may read where an MG value's parent was recorded,
-- and may not write there. Browser roles gain nothing.

begin;

-- Applied again here: when history is replayed into an empty database the role
-- can appear only after the migration ran and skipped. This also proves a second
-- run is harmless.
\ir ../migrations/20261230213625_data_sync_reads_recorded_mg_parents.sql

do $a$
declare
  t text;
  p text;
begin
  if not exists (select 1 from pg_roles where rolname = 'designflow_prod_data_sync_grants') then
    raise notice 'designflow_prod_data_sync_grants absent; nothing to check';
    return;
  end if;

  foreach t in array array['core."mgCodeRequest"', 'core."mgCodeRequestDivision"',
                           'core."mgCodeRequestCode"', 'dflow_prod.mg_parent_intent'] loop
    if not has_table_privilege('designflow_prod_data_sync_grants', t, 'select') then
      raise exception 'A1 data-sync cannot read %', t;
    end if;
    foreach p in array array['insert', 'update', 'delete', 'truncate'] loop
      if has_table_privilege('designflow_prod_data_sync_grants', t, p) then
        raise exception 'A2 data-sync unexpectedly holds % on %', p, t;
      end if;
    end loop;
    if has_table_privilege('anon', t, 'select') or has_table_privilege('authenticated', t, 'select') then
      raise exception 'A3 a browser role can read %', t;
    end if;
  end loop;

  if has_table_privilege('designflow_prod_data_sync_grants', 'core."mgCodeRequestComment"', 'select') then
    raise exception 'A4 data-sync does not need the request comments';
  end if;
end
$a$;

rollback;
