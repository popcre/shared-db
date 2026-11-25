# Review of the `dflow_prod` move plan — reply to Uma

Wednesday 11 November 2026, 7:40 AM EST. Checked read-only against the live
production database. Nothing was changed.

## Your three confirmations

1. **View left behind — confirmed.** Move the table, leave a view under the
   old name, drop the view only after all four services read the new schema.
2. **Group A as the pilot — confirmed.**
3. **Renaming the older copies aside — confirmed for group A only.** The six
   `plm` copies have no views, foreign keys, or functions depending on them,
   no row security, and the usage counters show zero reads and zero writes.
   `plm` is not one of the schemas exposed through the API. The counters only
   cover the period since they were last reset, and I did not check the reset
   date, so treat this as strong evidence rather than proof. Groups B through
   I have not been checked the same way; repeat this check per group.

## One correction that blocks group A as written

`ALTER TABLE dflow_prod."GridLayout" SET SCHEMA plm` will fail with
"relation already exists in schema plm".

Renaming a table does not rename its indexes or its sequences. After step 1,
`plm."GridLayout_before_prod_move"` still owns an index called
`GridLayout_pkey` in `plm`. The live table brings an index with the same name,
and index and sequence names must be unique within a schema.

The failure is safe: the transaction rolls back and nothing moves. But the
pilot would not get past step 2.

Names that clash today for group A:

Indexes

- `GridLayout_pkey`
- `GridChildrenLayout_pkey`
- `GridChildrenLayoutOrder_pkey`
- `GridViewState_pkey`
- `GridViewState_user_grid_view`
- `RFQLayout_pkey`
- `RFQCustomLayout_pkey`
- `grid_cell_notes_pkey`
- `grid_cell_notes_grid_row_col_uq`
- `grid_cell_notes_grid_type_idx`

Sequences

- `GridChildrenLayout_id_seq`
- `GridChildrenLayoutOrder_id_seq`
- `GridViewState_id_seq`
- `RFQLayout_id_seq`
- `RFQCustomLayout_RFQCustomLayout_id_seq`

### Fix

In step 1, rename everything the aside table owns, not just the table:

- the table: `ALTER TABLE plm."GridLayout" RENAME TO "GridLayout_before_prod_move"`
- every index on it: `ALTER INDEX plm."GridLayout_pkey" RENAME TO "GridLayout_before_prod_move_pkey"`
  (renaming a primary-key or unique index renames its constraint with it)
- every sequence it owns: `ALTER SEQUENCE plm."GridViewState_id_seq" RENAME TO "GridViewState_before_prod_move_id_seq"`

Build the list from the catalog for each group rather than by hand. Two of the
group A names (`RFQLayout_*`, `RFQCustomLayout_*`) do not match their table's
current name, so a guess from the table name will miss them. Column defaults
keep working after a sequence rename because they point at the sequence
itself, not its name.

### The undo needs the same change

Step 4 of the undo ("rename `plm."GridLayout_before_prod_move"` back") must
also rename those indexes and sequences back, after the live table has
returned to `dflow_prod`. The order you gave is right; only the list of
objects is longer.

## Smaller points

- **Release path.** Structure changes reach production through the shared-db
  migration and its automatic promotion (preview rehearsal, tests). Each group
  should be one migration, not a hand-run transaction. The preview rehearsal
  would have caught the name clash above.
- **`SELECT *` freezes the column list.** A column added to the real table
  later will not appear through `dflow_prod."GridLayout"` until the view is
  recreated. Any column added to a moved table needs the view rebuilt in the
  same migration while the view exists.
- **`TRUNCATE` does not work through a view.** If any job truncates one of
  these tables under its old name, it will fail after the move.
- **Row security in later groups.** A plain view runs with its owner's rights,
  so row security on the underlying table is skipped for anyone reading
  through the view. Group A has none, so it is unaffected. For any group whose
  tables have row security, create the view with `security_invoker = true`.
- **`core` and `app` are exposed through the API; `plm` is not.** The exposed
  schemas today are `public`, `graphql_public`, `api`, `crm`, `pim`, `core`,
  `app`. Grants travel with the table, so before groups D (core part), F, and
  I, confirm that the web-facing roles hold no rights on the tables being
  moved. This matters most for group I: `auth_token`, `quote_auth_token`,
  `AuditLog`, `email_logs`.

## Not checked

- The "aside copy is unused" evidence for groups B through I.
- Name clashes for groups B through I. Expect them wherever an older copy
  exists.
- Application code paths (truncate, schema introspection at startup). These
  are in the DesignFlow repositories, not here.
