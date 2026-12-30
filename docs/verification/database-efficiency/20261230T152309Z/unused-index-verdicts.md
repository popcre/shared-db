---
summary: "Issue 8161: indexes with no use in 14 days of counters, the verdict for each one over 10 MB, and which AI search paths reach their index."
kind: proof
status: current
read-when: Deciding whether an unused index may be dropped, or checking why one from the December 2026 audit was kept.
---

# Unused indexes, December 30, 2026

For [issue 8161](https://github.com/popcre/shared-db/issues/8161). Read-only, on production, 10:23 AM EST.

## How use was counted

The Postgres 17.12 upgrade reset the counters on December 26, so two periods are added together. An
index counts as unused only with 0 uses in both.

| Period (EST) | Length | Source |
|---|---|---|
| December 14, 5:42 PM to December 25, 2:01 AM | 10 days 8 hours | [final-before-restart-indexes.csv](../20261224T200848Z/final-before-restart-indexes.csv) |
| December 26, 6:30:36 PM (last server start) to December 30, 10:23 AM | 3 days 16 hours | live `pg_stat_user_indexes` |

Together 14 days. The 40 hours between them are not counted.

738 indexes (2.6 GB) have no use and back no unique rule or constraint; [run1/indexes.csv](run1/indexes.csv)
lists each with its size and definition. 29 of them are over 10 MB. For those, readers were searched in every
production function, view and access rule, and in the application, scraper and loader repositories.

## Removed: 18 indexes, 791 MB

The exact statement that restores each is in its migration.

| Migration | Index | Size | Why nothing can use it |
|---|---|---|---|
| `20261230161050` | `public.idx_sg_search_documents_claim_pending` | 57.5 MB | Retry state moved to the jobs table; the claim uses `idx_sg_search_documents_image_claim` |
| | `public.idx_sg_search_documents_meter_pending` | 12.6 MB | Same |
| | `public.idx_sg_search_documents_meter_errored`, `…_meter_exhausted` | 24 kB | Same |
| | `public.idx_pdf_text_samples_extracted_text_search` | 28.4 MB | Old word search; its functions now call `search_dam_documents` |
| | `public.idx_style_groups_full_text_search` | 7.3 MB | Same |
| | `public.idx_style_guide_files_tag_names` | 20.1 MB | Tag search reads `style_guide_search_documents` |
| | `public.idx_sgf_normalized_name` | 17.1 MB | The column is written, never searched |
| | `public.idx_style_tracker_rows_row_data_gin` | 15.8 MB | No containment search on `row_data` |
| | `public.idx_style_guide_tags_display_trgm` | 12.3 MB | No pattern search on `display_name` |
| `20261230161217` | `hts_rag.hts_rag_ruling_sentences_hash_idx` | 404.0 MB | Quotes are matched in the application, within one ruling. See the note below |
| | `hts_rag.hts_rag_rulings_subject_trgm_active_idx` | 61.9 MB | Every search matches the cleaned subject, which has its own index |
| | `hts_rag.hts_rag_ruling_products_phrase_trgm_idx` | 31.9 MB | Products are found by whole words or by meaning |
| | `hts_rag.hts_rag_ruling_codes_code_role_idx` | 22.1 MB | Codes are read by ruling or by chapter |
| `20261230161221` | `plm.idx_nbcu_asset_raw_gin` | 45.1 MB | No search inside `raw` |
| | `plm.idx_dcp_metadata_asset_normalized_hash` | 30.7 MB | Nothing compares hashes; `idx_dcp_metadata_asset_asset` still finds an asset's runs |
| | `plm.idx_nbcu_asset_file_name` | 12.7 MB | File names are matched on `sku_sg_file_key` |
| | `plm.idx_dcp_asset_file_name_lower` | 11.5 MB | Same |

**The sentence-hash index.** The November review kept it in case a planned use appeared. On `main`, `develop` and
`sandbox-albert`, DesignFlow only writes `text_hash`. The design (`design_cbp-ruling-database.md`, section 13.1) looks a
quote up among the sentences of its own ruling, which the primary key finds, and that is how it was built. A future
search across all rulings by hash would need the index again; the migration holds the statement.

Besides the space, writes get lighter. Between December 26 and 30, `style_guide_files` had 731,992 updates and
`style_guide_search_documents` 143,419, none of them HOT, so each had to write every full index
on its table, and each partial index whose condition the new row meets.

## Kept, over 10 MB

| Index | Size | Why |
|---|---|---|
| `public.idx_sg_search_documents_embedding_hnsw` | 844.9 MB | AI search: see below |
| `hts_rag.hts_rag_ruling_products_phrase_hnsw_idx` | 380.5 MB | AI search: see below |
| `public.idx_sgf_relative_path_trgm` | 143.5 MB | The PopSG file list searches by path when sorted by size or name. Tested: the planner picks it (362 ms) |
| `hts_rag.hts_rag_ruling_search_proj_tsv_idx` | 129.0 MB | The planner now picks the newer RUM index, but this is the tested fallback of the `v2` search and a contract requires it |
| `public.idx_style_guide_files_filename_trgm` | 45.1 MB | The only index `resolve_sku_files_used_fuzzy` can use; that function still exists, and used it 609 times by September |
| `public.idx_assets_tags` | 27.4 MB | PopDAM's tag filter. Tested: the planner picks it (6 ms) |
| `public.idx_style_guide_files_active_modified` | 21.8 MB | PopSG files by date. Tested: the planner picks it (54 ms) |
| `public.idx_assets_program_trgm`, `idx_assets_customer_trgm` | 18.3 and 10.1 MB | PopDAM falls back to searching these columns when its main search fails |
| `plm.idx_pmt_amv_asset` | 19.8 MB | Foreign key to `pmt_asset` |
| `plm.idx_dcp_asset_term_obs_term`, `idx_dcp_asset_tile_obs_asset` | 17.5 and 11.0 MB | Foreign keys |
| `coldlion.coldlion_change_log_natural_key_idx` | 15.9 MB | Finds the history of one ColdLion record; a contract requires it |
| `plm.idx_dcp_metadata_asset_asset` | 11.3 MB | Finds the runs of one Disney asset |

Indexes under 10 MB stay, except the three small ones above that share a reason with a removed one.
`idx_sg_search_documents_meter_lease` (4.3 MB) was used once in the first period, so it stays too.

## Do the AI searches reach their index?

| Index | Size | Uses, first / second period | Finding |
|---|---|---|---|
| `hts_rag_product_embeddings_hnsw_idx` | 543 MB | 15,916 / 4 | Yes |
| `search_text_vectors_style_group_hnsw` | 123 MB | 1,508 / 392 | Yes |
| `search_text_vectors_embedding_hnsw` | 568 MB | 5 / 4 | Yes, rarely |
| `idx_dam_search_documents_embedding_hnsw` | 667 MB | 9 / 5 | Yes, rarely |
| `dam_asset_image_vectors_vec_siglip_hnsw`, `…_vec_dino_hnsw` | 317 and 316 MB | 11 / 0 each | Yes. Search by picture is on but seldom used |
| `idx_sg_search_documents_embedding_hnsw` | 845 MB | 0 / 0 | **No.** PopSG's meaning search is on, and the search tests of December 24 sent it vectors, yet the index was never used |
| `hts_rag_ruling_products_phrase_hnsw_idx` | 380 MB | 0 / 0 | **Not called.** DesignFlow sends no vector for it; it uses `hts_rag_product_embeddings` instead |

**Limit.** The read-only login cannot use the vector operators, so these findings come from use counts, function
bodies and application code, not from a production plan.
