---
summary: "Statement-statistics store before its return from 40,000 to 10,000 entries: size, who owns the long texts, temporary-file volume and index counters."
kind: proof
status: done
read-when: Judging whether the issue 8154 restart worked, or comparing index usage from before it.
---

# Statement store baseline, December 24, 2026

Read-only, on production, 3:03 PM to 3:08 PM EST, for [issue 8154](https://github.com/popcre/shared-db/issues/8154).

| Measure | Value |
|---|---|
| Last restart | December 14, 2026, 5:42 PM EST |
| Store limit / entries in use / evictions | 40,000 / 32,475 / 0 |
| Stored statement text | 346 MB; longest single text 2,404,038 characters |
| Temporary files since the restart | 32,564 files, 3,375,646,610,860 bytes (about 340 GB a day) |
| Spill logging / I/O timing / slow-statement log | off / off / off |

## Who owns the text

| Login | Entries | Run only once | Text |
|---|---|---|---|
| `postgres` | 18,365 | 17,335 | 327 MB |
| `designflow_prod_backend_runtime` | 2,232 | 800 | 4.3 MB |
| `designflow_prod_tracking_runtime` | 609 | 170 | 3.4 MB |
| `supabase_read_only_user` | 4,146 | 3,927 | 2.7 MB |
| All others | 7,123 | | under 10 MB |

1,833 statements over 100,000 characters, all from `postgres`, hold 288 MB. They are
the ColdLion import's batches: `_stage_item_detail` 130 MB, `_stage_item_header`
128 MB, `_affected_item_grains` 27 MB, `_stage_prepack` 18 MB. Each batch is stored
as a new statement, and about 26 MB of them arrives every day.

## Target chosen: 10,000

More than 4,000 entries are in use, so the plan's rule gives 10,000. The busiest
10,000 entries cover 99.98% of all recorded execution time; 5,000 cover 99.87%.

## What the restart alone will probably not fix

Estimate, not measured: at 10,000 entries the import's batches still leave roughly
50 MB of text, against 7 MB of `work_mem`. Reads would still spill, at perhaps 45 GB
a day, above the plan's 30 GB target. Plan step 6 (send each import batch as one
parameter) is therefore likely to be needed as well.

[index-usage-before-restart.csv](index-usage-before-restart.csv) holds the usage
counters of all 2,909 indexes, for the unused-index reviews.
