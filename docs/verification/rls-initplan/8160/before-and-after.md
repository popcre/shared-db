---
summary: "#8160: live rule inventory, scratch before-and-after timings and access-matrix result for the core, pim and app role-check batches (Dec 25, 2026)."
kind: proof
status: current
read-when: "checking the timings, exclusions or access proof behind the once-per-query role checks in core, pim and app"
---

# Role checks once per query: before and after (#8160)

## Live rules

Read from production on December 25, 2026, 8:15 AM EST, with `live-policies.sql`.

| Schema | Rules | Call a function per row | Wrapped | Excluded |
|---|---|---|---|---|
| core | 118 | 33 | 31 | 2 |
| pim | 56 | 8 | 8 | 0 |
| app | 19 | 8 | 8 | 0 |

Excluded: both `core.packaging_type` rules. Their role checks already run once; what remains is a read of the sign-in token on a table of 19 rows.

No rule in `core`, `pim` or `app` passes a row's column to a role helper.

## Timings

Measured on a scratch Postgres 18 database with the live columns, grants, rules and helper functions, and invented rows in production row counts. Median of five full counts; helper calls are for one read. The read-only production login cannot act as an app user, so these are not production timings, and only the change between the columns matters.

| Person | Table | Rows in table | Before | Helper calls | After | Helper calls |
|---|---|---|---|---|---|---|
| administrator | core.taxonomy_source_ref | 22,855 | 672.7 ms | 45,710 | 2.0 ms | 3 |
| administrator | core.contact_source_ref | 9,419 | 286.0 ms | 18,838 | 0.8 ms | 2 |
| administrator | app.notification (invented count) | 2,000 | 123.2 ms | 5,901 | 0.4 ms | 3 |
| viewer | core.taxonomy_source_ref | 22,855 | 1,330.3 ms | 68,565 | 1.5 ms | 3 |
| viewer | core.contact_source_ref | 9,419 | 536.9 ms | 28,257 | 0.7 ms | 3 |
| viewer | core.contact | 8,850 | 1.1 ms | 16 | 1.1 ms | 16 |
| viewer | core.style_guide | 8,369 | 1.0 ms | 16 | 1.1 ms | 16 |
| no role | core.contact | 8,850 | 514.8 ms | 26,569 | 1.2 ms | 22 |
| no role | core.style_guide | 8,369 | 475.1 ms | 25,126 | 1.1 ms | 22 |
| no role | core.customer | 839 | 48.7 ms | 2,536 | 0.7 ms | 22 |

Staff who hold a role see little change on contacts, customers and style guides: the shared read rule on those tables was already converted on November 25, 2026 (#6995) and answers first. The gain there is for people without a role, and on the source-reference and notification tables for everyone.

## Access matrix

`supabase/tests/rls_request_constant_exposed_contracts.sql` applies the old text, then the new text, to the real tables and compares 23 kinds of person (each role held in the database, each role carried by the sign-in token, app access without a role, a revoked and an inactive administrator, no role, no profile, anonymous) for read, insert, update and delete, with the live grants and again with every grant given.

Result on the scratch database: 7,360 cells, identical. A deliberate one-word mistake in one rule was reported in 12 cells, and the migration's own guard refused another and left the rule unchanged.
