# Group A move — confirmation for Uma

Tuesday 17 November 2026, 7:32 AM EST. Follows the review of 11 November
(`docs/designflow-dflow-prod-move-review-20261111.md`).

## Answer

Yes. Group A, written the way you describe it, can go into shared-db as one
migration: rehearsed on preview, then promoted. No hand-run transaction, no
schema-map change, `MULTI_SCHEMA` stays off.

Your undo is accepted as written: dump first, rollback if the migration
fails, and one put-back migration (drop the six views, move the tables back,
rename the aside tables, indexes, and sequences back) if the screens fail
after it commits.

## State of production this morning

Checked read-only at about 7:20 AM EST. Nothing was changed.

- All six tables are still ordinary tables in `dflow_prod`. No
  `…_before_prod_move` table exists yet in `plm` or `dflow_prod`.
- The six older `plm` copies still have nothing depending on them: no views,
  no foreign keys from other tables.
- The older copies still show no writes. Four show no reads at all;
  `plm."GridViewState"` and `plm."grid_cell_notes"` each show a single read,
  which is consistent with a one-off inspection rather than a product using
  them. The counters cover only the period since they were last reset, and
  the database does not report a reset date, so this is strong evidence, not
  proof. Your plan already keeps the aside copies for a business day, which
  covers the gap.

## Three things to build into the migration

1. **Stop on a half-moved group; do not skip.** "If `dflow_prod."GridLayout"`
   is already a view, do nothing" is correct only when all six are already
   views and all six tables are already in `plm`. Decide once for the whole
   group:
   - all six are tables in `dflow_prod` → run the move;
   - all six are views in `dflow_prod` over tables in `plm` → do nothing;
   - anything else → raise an error and change nothing.

   A per-table skip would let a mixed state pass silently and leave the group
   split across two schemas.

2. **Cope with a missing older copy.** The preview database may not have the
   same older copies in `plm` that production has. The rename-aside step
   should rename the older table, its indexes, and its sequences when the
   table exists, and move on cleanly when it does not. Otherwise the preview
   rehearsal can fail, or pass, for a reason that does not apply to
   production. If preview has no older copies at all, say so in the pull
   request, because then the rename-aside step has not been rehearsed.

3. **Check for dependents at run time.** Just before renaming an older copy
   aside, the migration should look in the catalog for anything that depends
   on it: a view, a foreign key from another table, or a function whose text
   names it in `plm`. If it finds one, raise an error and change nothing.
   Today there are none, but the check done by hand this morning says nothing
   about the day the migration actually runs.

## Reminders that already match your plan

- Build the index and sequence list from the catalog. The legacy names
  (`RFQLayout_pkey`, `RFQLayout_id_seq`, `RFQCustomLayout_pkey`,
  `RFQCustomLayout_RFQCustomLayout_id_seq`) are the ones a name-based list
  misses.
- The put-back migration needs the same three guards, in mirror image: run
  only when all six are views, and stop on a mixed state.
- Structural work in shared-db is claim-first. Claim the six tables in both
  schemas on the existing issue before opening the pull request.

## Still not covered

Groups B through I. Each needs its own unused-copy check and its own catalog
rename, as you said. Nothing here approves them.
