---
summary: "Proof behind retiring app.AuditLog (#8166): what updated both audit logs, full-content containment, reader check, export restore, and scan counters before the December 25, 2026 restart."
kind: record
status: historical
read-when: dropping archive.AuditLog; questioning updates to the DesignFlow change history
---

# DesignFlow change history: evidence for retiring the frozen copy (#8166)

All readings are from production, read only, December 24, 2026, 8:27 to 8:32 PM EST.

## The updates are explained

The approved clean-up of stored sign-in secrets
([designflow-backend#935](https://github.com/popcre/designflow-backend/issues/935)) ran on
December 21, 2026, 8:25 to 8:45 AM EST, as the database owner. It replaced secret values in
`oldValue` and `newValue` with `[redacted]` and removed no row.

| Table | Updates counted by the server | Rows that clean-up reports |
|---|---|---|
| `dflow_prod."AuditLog"` | 40,612 | 40,612 |
| `app."AuditLog"` | 36,279 | 36,279 |

The counts match exactly, so nothing else has updated either table since the December 14 restart.

## Containment

Compared by `id` on all ten columns, with
`left join ... where (all columns) is distinct from (all columns)`.

| Id range | Copy rows | Missing from live | Different |
|---|---|---|---|
| 1 to 99,999 | 99,999 | 0 | 0 |
| 100,000 to 199,999 | 100,000 | 0 | 0 |
| 200,000 to 299,999 | 100,000 | 0 | 0 |
| 300,000 to 399,999 | 100,000 | 0 | 0 |
| 400,000 to 499,999 | 100,000 | 0 | 0 |
| 500,000 to 585,965 | 85,966 | 0 | 0 |
| **Total** | **585,965** | **0** | **0** |

`select count(*), md5(string_agg(md5(a::text),'' order by id))` returned `585965` and
`a680c049863458a4ae523495a23b6e37` for the copy, for live rows with id up to 585,965, and for the
restored export.

## Readers of the copy

- Privileges: only the owner and `ai_readonly_reader` can read it. No application login can.
- Database objects: no view, function, trigger, foreign key or publication uses it.
- Code: Backend, Item Master and Tracking map `AuditLog` to `app` only outside production, that is, on
  the **sandbox project**, where `app."AuditLog"` is the live log. Production uses `dflow_prod`.
  PopDAM, PopCRM, PopPIM, Oracle and CompShop have no reference.

## Scan counters before the restart

Counting since December 14, 2026, 5:42 PM EST.

| Counter | `app."AuditLog"` | `dflow_prod."AuditLog"` |
|---|---|---|
| Sequential scans | 75 | 115 |
| Last sequential scan (EST) | Dec 24, 12:41 PM (this audit) | Dec 24, 12:32 PM |
| Index scans | 5,301 | 64,090 |
| Last index scan (EST) | Dec 21, 8:46 AM (the clean-up) | Dec 24, 8:11 PM |
| Inserts | 0 | 13,712 |
| Updates | 36,279 | 40,612 |
| Deletes | 0 | 0 |
| Total size | 427,278,336 bytes | 747,585,536 bytes |

## Append-only

Before this work, no service login held update, delete or truncate on the live log, directly, by
inheritance or by column. No revoke was needed. `supabase/tests/audit_log_append_only_contracts.sql`
now fails if one is ever granted.

## Export

A binary copy of all 585,965 rows, with restore steps, is in POP's private Dropbox under
`ai/backups/shared-db/8166-app-AuditLog/`. SHA-256 of the uncompressed file:
`8e328c90cca18205d201a27759e90b09537270f361246369b87c361b91f3e569`. It was restored into a scratch
database and matched the count and checksum above.
