-- CI only. Pass 2 still needs these tables and their policies for
-- 20261021190604_public_admin_rls_initplans.sql. Apply the three public
-- drops from 20261225091103 after that replay. The two DAM drops stay in
-- the migration, since the baseline does not recreate those tables.
drop table if exists public.prod_order_headers_raw;
drop table if exists public.prod_order_headers_current;
drop table if exists public.prod_order_sync_runs;

-- #8161: the migrations that create these indexes only replay in pass 2, after
-- 20261230161050 and 20261230161217 dropped them in pass 1. Drop them again.
drop index if exists public.idx_sg_search_documents_claim_pending;
drop index if exists public.idx_sg_search_documents_meter_pending;
drop index if exists public.idx_sg_search_documents_meter_errored;
drop index if exists public.idx_sg_search_documents_meter_exhausted;
drop index if exists public.idx_pdf_text_samples_extracted_text_search;
drop index if exists public.idx_style_tracker_rows_row_data_gin;
drop index if exists public.idx_style_groups_full_text_search;
drop index if exists public.idx_style_guide_tags_display_trgm;
drop index if exists public.idx_style_guide_files_tag_names;
drop index if exists public.idx_sgf_normalized_name;
drop index if exists hts_rag.hts_rag_ruling_sentences_hash_idx;
drop index if exists hts_rag.hts_rag_rulings_subject_trgm_active_idx;
drop index if exists hts_rag.hts_rag_ruling_products_phrase_trgm_idx;
drop index if exists hts_rag.hts_rag_ruling_codes_code_role_idx;
