-- #8162: no two indexes on a table may share an identical definition.
-- Run as an advisory step by .github/workflows/database-contract-tests.yml: a duplicate
-- wastes write work but damages nothing, so it is reported and never blocks a merge.
--
-- Two indexes match when table, method, key columns, INCLUDE columns, sort order, operator
-- classes, collations, expressions and predicate are all the same. Uniqueness is ignored:
-- a plain copy of a unique index is the usual mistake.
--
-- Not covered: schemas Supabase manages (auth has a duplicate of its own), and dflow, the
-- sandbox copy that production does not have.
begin;

do $contracts$
declare
  v_found text;
  v_bad text;
begin
  select string_agg(format('%s: %s', tbl, names), E'\n' order by tbl)
    into v_found
    from (
      select i.indrelid::regclass::text as tbl,
             string_agg(c.relname || case when i.indisvalid then '' else ' (invalid)' end, ' = ' order by i.indisunique desc, c.relname) as names
        from pg_index i
        join pg_class c on c.oid = i.indexrelid
        join pg_namespace n on n.oid = c.relnamespace
       where n.nspname !~ '^pg_'
         and n.nspname not in ('information_schema', 'auth', 'storage', 'realtime', '_realtime',
             'extensions', 'graphql', 'graphql_public', 'vault', 'cron', 'net', 'pgbouncer',
             'repack', 'supabase_functions', 'supabase_migrations', 'dflow')
       group by i.indrelid, c.relam, i.indnkeyatts, i.indkey::text, i.indclass::text,
                i.indcollation::text, i.indoption::text,
                pg_get_expr(i.indexprs, i.indrelid), pg_get_expr(i.indpred, i.indrelid)
      having count(*) > 1
    ) d;
  if v_found is not null then
    raise exception E'FAILED: no two indexes share an identical definition. Keep the valid unique one, or the older one, of:\n%', v_found;
  end if;
  raise notice 'PASSED: no two indexes share an identical definition';

  -- A table missing from a rebuilt database has no twin to check.
  select string_agg(t.twin, ', ')
    into v_bad
    from (values
      ('dflow_prod."itemLicenseImage"', 'dflow_prod."idx_itemLicenseImage_item"'),
      ('plm."itemLicenseImage"', 'plm."idx_itemLicenseImage_item"'),
      ('dflow_prod.sample_import_row', 'dflow_prod.sample_import_row_import_job_id_row_number_key'),
      ('plm.sega_catalog', 'plm.sega_catalog_path_uk'),
      ('plm.wwe_asset_folder', 'plm.wwe_asset_folder_path_uk'),
      ('plm.style_tracker_value_resolution', 'plm.style_tracker_value_resolution_unique'),
      ('coldlion.window_ledger', 'coldlion.coldlion_window_ledger_identity_unique'),
      ('public.scanner_ai_ignores', 'public.scanner_ai_ignores_relative_path_key'),
      ('public.pdf_text_samples', 'public.pdf_text_samples_asset_id_unique'),
      ('plm.style_tracker_item_bridge', 'plm.style_tracker_item_bridge_row_unique'),
      ('public.style_groups', 'public.style_groups_sku_key'),
      ('public.style_guide_files', 'public.idx_sgf_live_missing_error_ids')
    ) t(tbl, twin)
   where to_regclass(t.tbl) is not null
     and not exists (
       select 1 from pg_index i
        where i.indexrelid = to_regclass(t.twin) and i.indrelid = to_regclass(t.tbl)
          and i.indisvalid and i.indisready);
  if v_bad is not null then
    raise exception 'FAILED: the surviving twin of each dropped index is valid: missing or invalid: %', v_bad;
  end if;
  raise notice 'PASSED: the surviving twin of each dropped index is valid';
end
$contracts$;

rollback;
