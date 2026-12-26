---
issue: 8166
status: BLOCKED
owner: scheduled task shared-db-8166-drop-archived-audit-copy
repo: popcre/shared-db
---

# Handoff: delete the archived audit copy on or after January 24, 2027

Written December 25, 2026, about 11:55 AM EST by Claude chat "Fix 15: audit history lifecycle (shared-db#8166)" (ff79114a) on edge-dev. Times are EST. The only thing blocking this is the date.

## 0. Business decisions only the owner can make

- **Blocking:** none.
- **Not blocking:** how long to keep DesignFlow's change history. Until the owner decides, keep every row of the live log.
- **Settled:** no human approves the deletion. The plan is on [the issue](https://github.com/popcre/shared-db/issues/8166).

## 1. What this application is

POP's applications share one Supabase Postgres database. Its structure changes only through migrations in [popcre/shared-db](https://github.com/popcre/shared-db), which an automatic workflow promotes to production. DesignFlow (product design and quotes) records who changed what in `dflow_prod."AuditLog"`, the **live log**. A frozen copy of its older rows sat in `app."AuditLog"`.

## 2. Goal

POP has one trustworthy history of who changed what in DesignFlow. The last step deletes the redundant copy and returns about 407 MB. If a step conflicts with that goal, stop and record it on the issue.

## 3. What is done

- [PR 8307](https://github.com/popcre/shared-db/pull/8307), migration `20261226165412`, live December 25, 2026, 1:57 AM: the copy moved to `archive."AuditLog"`, write rights revoked even from the owner.
- Proof: [containment and counters](https://github.com/popcre/shared-db/blob/main/docs/verification/audit-log-8166/containment-and-counters.md) and the last comment on the issue.
- [Contract test](https://github.com/popcre/shared-db/blob/main/supabase/tests/audit_log_append_only_contracts.sql): service logins can add history but not change or delete it.
- At 11:47 AM on December 25 the live log had 20 entries newer than the change, so it still records.

## 4. Current state

- `archive."AuditLog"`: 585,965 rows, 427,278,336 bytes, content checksum `a680c049863458a4ae523495a23b6e37`.
- Export: private Dropbox folder `ai/backups/shared-db/8166-app-AuditLog/`. SHA-256 of the uncompressed file: `8e328c90cca18205d201a27759e90b09537270f361246369b87c361b91f3e569`. It was restored once and matched.
- No claim, lock, open pull request or unmerged work is held.

## 5. Exact next steps

A one-time task on the computer edge-dev runs these on January 24, 2027, 10:00 AM. If it did not run, any session may, in this order.

1. Look first. If `to_regclass('archive."AuditLog"')` is null in production, the deletion is done: go to step 6.
2. Read production as `ai_readonly_reader` ([how](https://github.com/popcre/shared-db/blob/main/docs/agents/runbooks-credentials-cli-and-gotchas.md)), inside `BEGIN READ ONLY; ... COMMIT;`. All must hold, or stop and record what differs on the issue:
   - `select count(*), md5(string_agg(md5(a::text), '' order by id)) from archive."AuditLog" a;` gives the count and checksum in section 4.
   - The same query on `dflow_prod."AuditLog"` with `where id <= 585965` gives the same two values. **If only this one differs,** compare by id and list the differing ids before deciding: an approved clean-up of the live log may explain it.
   - No view, function, trigger or key depends on the archived table, and only the owner and `ai_readonly_reader` have rights on it.
   - The uncompressed export still has the SHA-256 in section 4.
3. In a new worktree from `origin/main`, claim `table archive."AuditLog"` on the issue and reserve a version with `scripts/check-dispatch-collision.mjs --reserve-version`. Pick a number above every open pull request's migration.
4. Write one migration: `set local lock_timeout = '5s'`, a guard that refuses when `dflow_prod."AuditLog"` is absent, then `drop table if exists archive."AuditLog";`. Add its version to `SANDBOX_BLOCKED` in `scripts/sandbox_migration_preflight.py`. In the same pull request, correct [the change-history note](https://github.com/popcre/shared-db/blob/main/docs/designflow-dflow-prod-move-groups-20261105.md) to say the copy is deleted, and delete this handoff file.
5. Merge through the queue. Wait for the production run that names your version to succeed.
6. Prove in production that the archived table is gone and that `dflow_prod."AuditLog"` still has every row up to id 585965 and has newer entries. Post it on the issue, tick the deletion box, release the claim, tick finding 15 in [the audit handoff](https://github.com/popcre/shared-db/blob/main/HANDOFF.d/2026-12-24T1755Z-edge-dev-claude-full-database-audit.md) if that file still exists, and close the issue.

## 6. What was tried that did not work

- `pg_dump` as the read-only login fails on the table's sequence. The export is a binary `\copy` instead.
- Not a failure, but keep it: the export used the session pooler port 5432, because a long export needs one steady connection.
- Reserving a version only 30 minutes ahead was overtaken in the merge queue. Reserve above all open migrations.
- A queued pull request cannot be pushed to. Take it out of the queue first.
- Post bodies written to the shared temp folder were overwritten by another session. Use a private scratch folder.
- The first contract test skipped its login half in CI. Granting the role inside the test fixed it.

## 7. Constraints and gotchas

- **On the DesignFlow sandbox, `app."AuditLog"` is the live log.** Never touch it there.
- The preview database's copy was never cleaned of old sign-in secrets and its live log is nearly empty. Its checksum will not match, so never put the checksum or containment check in the migration.
- Delete no row of the live log. Do not touch `dflow_archive."AuditLog"`.
- This repository is public: no secrets, project identifiers or history rows in posts.

## 8. Access and facts that may be stale

Access: the read-only login and its 1Password item are named in the runbook linked in step 2. GitHub: the `gh` command is signed in on POP computers.

Every count, size and date above was read on December 25, 2026. The scan counters restarted at 9:07 AM that day. Re-read before relying on them.

## 9. Done when

The archived table is gone from production, the live log is intact, the proof is on the issue, the claim is released, and the issue and this file are closed.
