-- Contracts for 20261226165913_drop_covered_indexes.sql (#8162): the wider index that took over
-- from each dropped one exists and is valid. A table absent from a rebuilt database is skipped.
begin;

do $contracts$
declare
  v_bad text;
begin
  select string_agg(t.wide, ', ')
    into v_bad
    from (values
      ('plm.nbcu_asset', 'plm.nbcu_asset_pkey'),
      ('plm.pmt_asset_metadata_value', 'plm.idx_pmt_amv_element_display'),
      ('plm.dcp_asset_property_observation', 'plm.dcp_asset_property_obs_pkey'),
      ('plm.dcp_asset_property_observation', 'plm.idx_dcp_asset_property_obs_property_asset'),
      ('plm.dcp_asset_term_observation', 'plm.dcp_asset_term_obs_pkey'),
      ('public.asset_tags', 'public.asset_tags_asset_id_tag_key')
    ) t(tbl, wide)
   where to_regclass(t.tbl) is not null
     and not exists (
       select 1 from pg_index i
        where i.indexrelid = to_regclass(t.wide) and i.indrelid = to_regclass(t.tbl)
          and i.indisvalid and i.indisready);
  if v_bad is not null then
    raise exception 'FAILED: the wider index behind each dropped one is valid: missing or invalid: %', v_bad;
  end if;
  raise notice 'PASSED: the wider index behind each dropped one is valid';
end
$contracts$;

rollback;
