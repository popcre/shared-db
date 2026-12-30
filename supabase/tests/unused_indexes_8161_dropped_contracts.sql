-- Contracts for #8161 (20261230161050, 20261230161217, 20261230161221): the unused indexes are
-- gone, and the indexes that answer the live queries on the same tables are still there. A table
-- absent from a rebuilt database is skipped.
begin;

do $contracts$
declare
  v_bad text;
begin
  select string_agg(n, ', ') into v_bad
    from unnest(array[
      'public.idx_sg_search_documents_claim_pending',
      'public.idx_sg_search_documents_meter_pending',
      'public.idx_sg_search_documents_meter_errored',
      'public.idx_sg_search_documents_meter_exhausted',
      'public.idx_pdf_text_samples_extracted_text_search',
      'public.idx_style_tracker_rows_row_data_gin',
      'public.idx_style_groups_full_text_search',
      'public.idx_style_guide_tags_display_trgm',
      'public.idx_style_guide_files_tag_names',
      'public.idx_sgf_normalized_name',
      'hts_rag.hts_rag_ruling_sentences_hash_idx',
      'hts_rag.hts_rag_rulings_subject_trgm_active_idx',
      'hts_rag.hts_rag_ruling_products_phrase_trgm_idx',
      'hts_rag.hts_rag_ruling_codes_code_role_idx',
      'plm.idx_nbcu_asset_raw_gin',
      'plm.idx_nbcu_asset_file_name',
      'plm.idx_dcp_metadata_asset_normalized_hash',
      'plm.idx_dcp_asset_file_name_lower'
    ]) n
   where to_regclass(n) is not null;
  if v_bad is not null then
    raise exception 'FAILED: removed index is absent: still present: %', v_bad;
  end if;
  raise notice 'PASSED: removed index is absent';

  select string_agg(t.idx || ' (' || t.job || ')', ', ') into v_bad
    from (values
      ('public.style_guide_files', 'public.idx_sgf_relative_path_trgm', 'PopSG file search by path'),
      ('public.style_guide_files', 'public.idx_style_guide_files_active_modified', 'PopSG files by date'),
      ('public.assets', 'public.idx_assets_tags', 'PopDAM tag filter'),
      ('public.style_guide_search_documents', 'public.idx_sg_search_documents_image_claim', 'picture worker claim'),
      ('public.style_guide_search_documents', 'public.idx_sg_search_documents_embedding_pending', 'embedding status'),
      ('hts_rag.hts_rag_rulings', 'hts_rag.hts_rag_rulings_subject_trgm_gist_idx', 'ruling subject search'),
      ('hts_rag.hts_rag_ruling_products', 'hts_rag.hts_rag_ruling_products_fts_idx', 'product word search'),
      ('hts_rag.hts_rag_ruling_sentences', 'hts_rag.hts_rag_ruling_sentences_pkey', 'sentences of a ruling'),
      ('plm.nbcu_asset', 'plm.sku_sg_nbcu_asset_file_idx', 'file name match'),
      ('plm.dcp_asset', 'plm.sku_sg_dcp_asset_file_idx', 'Disney file name match'),
      ('hts_rag.hts_rag_ruling_codes', 'hts_rag.hts_rag_ruling_codes_held_chapter_idx', 'codes by chapter'),
      ('plm.dcp_metadata_asset', 'plm.idx_dcp_metadata_asset_asset', 'runs of one asset')
    ) t(tbl, idx, job)
   where to_regclass(t.tbl) is not null
     and not exists (
       select 1 from pg_index i
        where i.indexrelid = to_regclass(t.idx) and i.indrelid = to_regclass(t.tbl)
          and i.indisvalid and i.indisready);
  if v_bad is not null then
    raise exception 'FAILED: the index behind each live query is valid: missing or invalid: %', v_bad;
  end if;
  raise notice 'PASSED: the index behind each live query is valid';
end
$contracts$;

rollback;
