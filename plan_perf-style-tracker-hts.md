---
summary: "Implementation plan to speed up the PopDAM Master Data screen (style tracker view) and profile the DesignFlow HTS ruling search, using only fixes proven by measurement (#7709)."
kind: plan
status: current
read-when: working on style_tracker_rows_with_bridge speed, PopDAM Master Data load time, or HTS RAG search latency
---

# Implementation plan — Master Data page and HTS search speed (#7709)

Issue: https://github.com/popcre/shared-db/issues/7709 ·
Handoff: [HANDOFF.d/20261214T1818Z-edge-dev4-claude-perf-style-tracker-hts.md](HANDOFF.d/20261214T1818Z-edge-dev4-claude-perf-style-tracker-hts.md) ·
Evidence: [measurements.md](docs/verification/perf-style-tracker-hts/20261214T1818Z/measurements.md)

## STATUS

| Step | State | Evidence |
|---|---|---|
| 0. Plan + measurements merged | ⬜ open (2026-12-14) | — |
| 1. PopDAM row count from base table | ⬜ open | — |
| 2. View: RFQ lookup keyed on the normalized code | ⬜ open | — |
| 3. Preview rehearsal + timing proof of step 2 | ⬜ open | — |
| 4. Production live proof of steps 1–2 | ⬜ open | — |
| 5. HTS search profiling on preview | ⬜ open | — |
| 6. HTS fix decision (fix, or close as "no proven fix") | ⬜ open | — |

**A fresh session starts at the first ⬜ row.** Re-read Part 3 for that phase before
starting it; production may have changed since 2026-12-14.

---

## Part 1 — Why

### 1. The ultimate goal

Albert (owner, POP Creations) asked to make the shared database faster. Two places are
measurably slow for real people:

- **PopDAM "Master Data" screen** (the style tracker grid). Opening the License.Style sheet
  waits ~3.4 s for the row count and ~3.0 s for each 4,000-row page.
- **DesignFlow HTS ruling search** (customs tariff-ruling lookup). It averages 0.9–1.4 s
  and sometimes takes 57–70 s.

Done means: the Master Data screen's count returns in well under a second and its pages
are clearly faster, with **exactly the same data on screen**; and the HTS search either
gets a proven fix or is closed with a written reason why no safe fix exists.

**If a step conflicts with this goal, the goal wins — stop and flag it on #7709.**
Speed is never worth a changed value on screen, a permission change, or a wrong item match.

### 2. What these applications are

- **shared-db** (`popcre/shared-db`, this repo): owns the structure of the shared
  production Supabase Postgres (project ref `qsllyeztdwjgirsysgai`). Structural changes
  are new files in `supabase/migrations/`, rehearsed on the preview project
  (repository variable `PREVIEW_PROJECT_REF`), then promoted to production automatically
  by `shared-supabase-migrations.yml`. Never run ad-hoc SQL against production.
  Read [`AGENTS.md`](AGENTS.md) and [`docs/agents/current-workflow.md`](docs/agents/current-workflow.md).
- **PopDAM** (`popcre/popdam`, local clone `D:\repos\popdam`): React + Supabase web app.
  Master Data screen code: `src/pages/styles/api.ts` (`fetchRowsPage`, `fetchCount`,
  `fetchStyleRow`); `src/hooks/useOrderList.ts:504` (`fetchLinkCandidates`). Its own
  `AGENTS.md`/`CLAUDE.md` give its branch, test and deploy route — read them first.
- **DesignFlow backend** (`popcre/designflow-backend`, local `D:\repos\dflow_plm\designflow-backend`,
  branch `develop`): Node API; HTS code under `helpers/hts-rag/`
  (`nearest-product-retrieval.js`). Database role `designflow_hts_alsand_worker`.
  Ship with the `dflow-ship` skill (sandbox branch → `develop` → `main`).
- **Grafana Cloud** (`mellowgoat2296.grafana.net`, free tier) now scrapes both Supabase
  projects (main and Oracle). Useful for before/after load graphs; not required.

### 3. What triggered this work

2026-12-14: Albert connected Grafana and asked for errors and performance improvements.
A read-only sweep (evidence file above) found no database errors; it found four
candidate improvements. A Codex second opinion said "measure first, fix only proven items"
and rejected blanket index work. Measurement then proved the two slow paths above.

Reproduce (read-only, any role with SELECT):
`explain (analyze, timing off) select count(id) from public.style_tracker_rows_with_bridge where source_sheet='License.Style';`
→ ~3,400 ms on 2026-12-14.

### 4. Scope

In: steps 1–6 below.

**NOT in this plan:**
- Dropping any of the ~701 "unused" indexes (4.7 GB) or adding indexes on the ~431
  unindexed foreign keys. Rejected; see §7.
- Changing the **ERP item lateral** inside the view (the `... LIMIT 1) erp ON (true)` part).
- Vacuum or autovacuum tuning; realtime publication changes; RLS policy rewrites
  (202 `multiple_permissive_policies`, 47 `auth_rls_initplan` advisor findings).
- The Grafana exporter scrape errors (they follow database load; see evidence §3).
- Any index for the retired HTS phrase-only query (see §6).
- PopDAM paging redesign — PopDAM already pages (1,000 + 500 then 4,000 rows).

---

## Part 2 — What we already know

### 5. Current state of the code

- View `public.style_tracker_rows_with_bridge` was last rewritten by
  `supabase/migrations/20261225120502_c4_retire_dam_legacy_lists.sql` (a `DO $view$`
  block that edits `pg_get_viewdef(...)` text and recreates the view). The RFQ part was
  added around `supabase/migrations/20261225091306_dam_master_data_rfq_lookup_index_predicate.sql`
  (which created the partial index `idx_dflow_prod_rfqitem_style_number_normalized`).
  The live definition is the source of truth: read it with
  `select pg_get_viewdef('public.style_tracker_rows_with_bridge'::regclass);`.
- The RFQ part of the live view (verbatim shape):
  `LEFT JOIN LATERAL ( SELECT jsonb_agg(jsonb_build_object('id', per_group.id, 'name', per_group.name, 'linked_at', to_char(...)) ORDER BY per_group.linked_at DESC NULLS LAST, per_group.id DESC) AS rfq_groups FROM ( SELECT g."RFQGroup_id" AS id, ... FROM dflow_prod."RFQItem" i JOIN dflow_prod."RFQGroup" g ON ... WHERE upper(TRIM(BOTH FROM i."rfqItem_style_number")) = upper(TRIM(BOTH FROM (r.row_data ->> 'rfq_code'))) AND NULLIF(TRIM(BOTH FROM (r.row_data ->> 'rfq_code')), '') IS NOT NULL AND i."rfqItem_rfq_group" IS NOT NULL AND NULLIF(TRIM(BOTH FROM i."rfqItem_style_number"), '') IS NOT NULL GROUP BY g."RFQGroup_id", g."RFQGroup_name") per_group) rfq ON (true)`
- PopDAM `fetchCount` (`src/pages/styles/api.ts`, ~line 101) counts **the view**:
  `.from("style_tracker_rows_with_bridge").select("id", { count: "exact", head: true }).eq("source_sheet", sourceSheet)`.
- DesignFlow `helpers/hts-rag/nearest-product-retrieval.js:177-181` already uses the
  indexed expression `to_tsvector('english'::regconfig, plain_phrase || ' ' || coalesce(description_text, ''))`.
- Nothing from this plan is committed except this plan and the evidence file.

### 6. Key findings and root cause (all in the evidence file)

1. **Row count is slow because counting the view runs the ERP lateral for every row**
   (13,173 loops, 3,446 ms). The planner cannot remove a lateral subquery even when no
   column of it is used. The view returns exactly one row per `public.style_tracker_rows`
   row (bridge: 16,580 rows, 16,580 distinct `style_tracker_row_id`; every lateral is
   `LIMIT 1` or an aggregate), so counting the base table gives the same number.
   **Caveat:** `idx_style_tracker_item_bridge_row` is not UNIQUE; equality holds by data,
   not by constraint. Step 1 must re-check it.
2. **Each page is slow partly because the RFQ lateral cannot be cached.** Postgres wraps
   it in Memoize keyed on `r.row_data` — the whole jsonb row — so every row is a cache miss
   (page: 0 hits / 5,500 misses). Only 477 of 5,500 page rows (2,934 of 16,580 overall) have an
   `rfq_code`, so almost all of that work is overhead for rows that return NULL.
3. **The ERP lateral is the other big per-row cost** (5,500 loops on a page). It is
   deliberately left alone (§7).
4. **HTS:** the phrase-only statement (`to_tsvector($3, p.plain_phrase)`, 1,042 calls,
   2.4 s mean, role `designflow_hts_alsand_worker`) is retired — no current code has it and
   its call count stopped moving. The live slow paths are `hts_rag.hts_rag_search_rulings`
   (two text variants, 1.4 s / 0.9 s mean, max 57 s / 70 s), `hts_rag.hts_rag_nearest_products`
   (1.2 s mean) and the indexed product FTS query (200 calls, 15 s mean). Their inner
   plans could not be read: `supabase_read_only_user` lacks EXECUTE (`42501`).

### 7. Approaches considered and REJECTED

| Approach | Why rejected |
|---|---|
| Drop ~701 `idx_scan = 0` indexes (4.7 GB) | Codex review 2026-12-14 and the precedent in `docs/verification/database-efficiency/20261122T0208Z/unused-index-live-proof.md`: some "unused" indexes serve rare reads or constraints. Not proven to cost anything users feel. |
| Add indexes on 431 unindexed foreign keys | Adds write cost on hot tables; no slow join or delete was shown to need them. |
| Vacuum `asset_tags` / `asset_effective_tags` / `coldlion.change_log` | All under the 20 % autovacuum threshold; no blocker; autovacuum will run. |
| Make PopDAM page the screen | It already pages (`fetchRowsPage`, 1,000 + 500 then 4,000). |
| Rewrite the ERP lateral set-wise | Codex 2026-12-14: risks the ERP identity precedence (division-code match, `source_id`, `id` order; legacy identity rules in `20261029162652_masterdata_view_indexed_erp_identity.sql`) and the fast single-row read. Not in scope. |
| GIN index on `to_tsvector('english', plain_phrase)` | The only caller of that expression is retired. Also, a cast alone would not make PostgREST/driver generic plans use a partial expression index; constants must match. |
| Count via `count: "estimated"` or `planned` in PopDAM | Changes the number shown on screen; the goal forbids that. |

### 8. Decisions

Locked (2026-12-14, Claude after two Codex reviews; do not relitigate):
- L1. Fix only measured problems; every fix ships with before/after timing.
- L2. The view's output (columns, types, values, row count, order) must stay identical.
- L3. The ERP lateral is not touched.
- L4. No new indexes and no index drops in this plan.
- L5. Structural changes go through shared-db migrations + preview rehearsal + automatic
  promotion; app changes go through each app's own route.

Open (implementer judges, criteria given in the step):
- O1. The exact SQL form of the RFQ fix (step 2).
- O2. Whether HTS gets a fix at all (step 6).

---

## Part 3 — How to build it

Phases: **A** = steps 1–4 (Master Data). **B** = steps 5–6 (HTS). A and B are
independent and may run in parallel sessions. Context cut point: between A and B.

### Step 1 — PopDAM counts the base table (PopDAM repo) — `lead-only`

Reason: it changes a number users see; the equality check is a judgment.

1. Pre-check (read-only SQL, production):
   - `select (select count(*) from public.style_tracker_rows) a, (select count(*) from public.style_tracker_rows_with_bridge) b, (select count(*) - count(distinct style_tracker_row_id) from plm.style_tracker_item_bridge) dupes;` → need `a = b` and `dupes = 0`.
   - Confirm the signed-in PopDAM role can read `public.style_tracker_rows` with the same
     row visibility as the view: compare `relrowsecurity`, policies (`pg_policies` for both
     relations) and the view's `security_invoker` option (`select reloptions from pg_class where oid='public.style_tracker_rows_with_bridge'::regclass`).
     If visibility differs, **stop and flag on #7709** (do not change RLS).
2. Edit `src/pages/styles/api.ts` `fetchCount`: `.from("style_tracker_rows")` instead of
   the view; keep `select("id", { count: "exact", head: true })` and `.eq("source_sheet", sourceSheet)`.
   Add a one-line comment: the view is one row per base row; counting the base table avoids
   running the view's per-row lookups.
3. Behavior when done: same count, returned in milliseconds.
4. **You'll know it worked when:** PopDAM's unit/type check passes; in the running app
   the License.Style sheet shows 13,173-ish (the current production count) and the network
   request for the count returns in < 300 ms (browser devtools or Grafana).

### Step 2 — View migration: RFQ lookup keyed on the normalized code (shared-db) — `lead-only`

Reason: it rewrites a production view used by several screens; L2 must be proven.

1. New migration `supabase/migrations/<UTC timestamp>_style_tracker_view_rfq_key_memo.sql`.
   Follow the pattern of `20261225120502_c4_retire_dam_legacy_lists.sql`: read
   `pg_get_viewdef`, replace exactly the RFQ lateral text, assert the replacement matched
   **exactly once** (raise otherwise), recreate the view with the same options and grants.
2. Intent: the RFQ lookup must depend only on the normalized code, not the whole jsonb,
   and rows with no code must skip the lookup cheaply. Two acceptable forms (O1):
   - **(a)** add `LEFT JOIN LATERAL (SELECT NULLIF(upper(TRIM(BOTH FROM r.row_data ->> 'rfq_code')), '') AS rfq_key) rk ON true`
     before the RFQ lateral, and make the RFQ lateral filter on `upper(TRIM(BOTH FROM i."rfqItem_style_number")) = rk.rfq_key`
     (so Memoize keys on a short text that is NULL for ~82 % of rows); or
   - **(b)** pre-aggregate RFQ groups per normalized style number in a subquery over
     `dflow_prod."RFQItem"` (7,533 rows) and LEFT JOIN it on the key.
   Choose the one with the lower page time in step 3; prefer (a) if within 10 %, because
   it is the smaller change. Keep `rfq_groups` NULL (not `[]`) when there is no code or no
   match, exactly as today. Keep the partial-index conditions so
   `idx_dflow_prod_rfqitem_style_number_normalized` is still used.
3. pgTAP test `supabase/tests/<n>_style_tracker_view_rfq_key.test.sql` (match the naming
   of neighboring files in `supabase/tests/`):
   - view column list and types unchanged (compare to a list captured before the change);
   - a row with `rfq_code` matching two RFQ groups returns both, newest first;
   - a row with `rfq_code` `'  abc '` matches style number `'ABC'` (trim + upper);
   - a row with empty / whitespace / missing `rfq_code` returns `rfq_groups IS NULL`;
   - a row whose code matches nothing returns NULL.
4. **You'll know it worked when:** `supabase/tests` passes in CI ("supabase/tests against an
   ephemeral database") and `SQL migration guards` is green.

### Step 3 — Preview rehearsal and proof — `lead-only`

Reason: live-proof judgment.

1. Before applying on preview, capture on preview:
   `create temp table before_v as select * from public.style_tracker_rows_with_bridge;`
   (or export `md5(string_agg(t::text, '' order by id))` per `source_sheet`).
2. Let the normal lane apply the migration to preview (see `docs/agents/current-workflow.md`).
3. After: the same checksum per `source_sheet` must be identical; row counts identical.
4. Timing on preview, 3 runs each, report the median:
   page query (`... where source_sheet='License.Style' order by source_row_number desc offset 1500 limit 4000`)
   and single-row query (`where id = ...`).
5. **You'll know it worked when:** checksums match exactly and the page median drops
   (target: at least 25 % faster; if under 10 %, stop and flag — the change is not worth
   it, revert the PR before promotion). Single-row read stays under 50 ms. Write the
   numbers to `docs/verification/perf-style-tracker-hts/<UTC>/preview-proof.md`.

### Step 4 — Production live proof (steps 1 + 2) — `lead-only`

After automatic promotion and PopDAM deploy: re-run the evidence-file queries read-only
on production; record count and page times; open the Master Data screen in the browser,
check the License.Style sheet loads with the same count and an RFQ group still shows on a
row that has one. Record in `docs/verification/perf-style-tracker-hts/<UTC>/production-proof.md`
and tick the #7709 checklist.

### Step 5 — HTS profiling on preview — `lead-only`

Reason: needs judgment about representative inputs.

1. On the **preview** project, as a role that can execute `hts_rag.*` (the migration
   owner role used by the preview lane; never production writes), run
   `explain (analyze, buffers)` of `hts_rag.hts_rag_search_rulings_pass` and the outer
   function for 5 real query shapes: with and without `p_chapters`, with and without
   `p_query_embedding`, one broad query ("toy"), one narrow ("ceramic mug with decal").
   Take query texts from DesignFlow test fixtures or logs, not invented.
2. Also profile `hts_rag.hts_rag_nearest_products` and the product FTS statement in
   `designflow-backend/helpers/hts-rag/nearest-product-retrieval.js:177`.
3. Record plans and times in `docs/verification/perf-style-tracker-hts/<UTC>/hts-profile.md`.
4. **You'll know it worked when:** each slow path has a named dominant plan node
   (e.g. "seq scan on X", "ts_rank_cd over N rows") with its share of runtime.

### Step 6 — HTS fix decision — `lead-only`

Criteria: a fix is in scope only if it (a) targets the dominant node from step 5,
(b) keeps result ranking identical on the 5 profiled queries plus DesignFlow's HTS test
suite, (c) needs no new index on `hts_rag_ruling_products` during active ingest, or if it
does, proves build lock and ingest write cost on preview first. If no fix meets this,
write "no proven fix" with the reason on #7709 and close the HTS part. Any fix follows
steps 2–4's pattern (migration + test + preview proof + production proof), or the
`dflow-ship` route if the change is in DesignFlow code.

### 9b. Helper use

All steps are `lead-only`. Mechanical sub-tasks a helper may do, each with a
**stop-and-ask trigger**:
- Copy the evidence-file SQL into the proof files and run it read-only, returning raw output
  — stop and ask if any number differs from the evidence file by more than 20 %.
- Scaffold the pgTAP file from a neighboring test — stop and ask before choosing fixture data.

### 10. Tests required

- New: `supabase/tests/<n>_style_tracker_view_rfq_key.test.sql` (five cases in step 2.3).
- Existing that must stay green: the full `supabase/tests` suite; `SQL migration guards`;
  PopDAM's own test/typecheck command (from its `AGENTS.md`); DesignFlow HTS tests if step 6 changes code.

### 11. Constraints and gotchas

- Never hand-edit `types/database.types.ts`; regenerate via the generate-database-types
  workflow (the view's columns do not change, so it should be a no-op).
- New migration file only; never edit a migration already applied.
- Rollback = a new forward migration restoring the previous view text (keep a copy in the
  migration's comment header).
- The view is rewritten by text replacement — if `pg_get_viewdef` output differs from the
  text in §5 (another migration changed it), re-read it and adapt; never force.
- `row_data ->> 'rfq_code'` comes from imported sheets: values may have spaces, mixed case,
  or be absent — covered by tests in step 2.3.
- Grafana scrape errors rise during heavy queries; ignore them during proofs.
- Times in human-facing notes are EST/EDT.
- Sign GitHub posts with `$AI_GH_SIGNATURE`.

### 12. Access and environment

- Supabase MCP (read-only user on production) and the preview lane workflows.
- `gh` authenticated as `u2giants` for `popcre/*`.
- Grafana Cloud connector (read; admin role) for before/after load graphs.
- No secrets are needed by this plan; any credential lives in 1Password vault `vibe_coding`.

---

## Part 4 — Landing it

### 13. Definition of done, risks, open questions

Done when: steps 1–6 are ✅ with artifacts; PopDAM change merged and deployed (SHA
verified on its host); shared-db migration promoted to production; proofs committed;
#7709 checklist ticked including "live proof"; this plan's status set to `done`; the
handoff file removed or marked complete.

Risks: (1) count drift if the bridge ever gets duplicate rows — step 1 pre-check, and a
duplicate would already show as duplicate grid rows today; (2) RFQ output change — guarded by
checksum proof and pgTAP; (3) preview data smaller than production → timing gain may differ;
production proof in step 4 is the real gate.

Open: whether HTS has a safe fix (step 6).

### Self-audit (2026-12-14)

1. *Could a fresh session execute this without asking?* Yes — goal §1, apps and paths §2,
   exact current SQL §5, root cause with numbers §6, each step names files, SQL and a gate §9.
2. *Does it carry the background, including what was ruled out?* Yes — §3 trigger, §7 table
   of seven rejected approaches with reasons, §8 locked decisions.
3. *Is the goal clear enough to steer when a step is wrong?* Yes — §1 states "same data, faster;
   speed never beats a changed value", and steps 3 and 6 give stop criteria.

## Lead launch prompt

```text
You are the lead session for popcre/shared-db plan_perf-style-tracker-hts.md (issue #7709).
Read, in order: AGENTS.md, docs/agents/current-workflow.md, plan_perf-style-tracker-hts.md
(STATUS first), docs/verification/perf-style-tracker-hts/20261214T1818Z/measurements.md.
Work in your own git worktree from origin/main; declare `ai-task-gates start --class shared-db`
before the migration, and work in PopDAM per its own AGENTS.md.
Do every step yourself (all are lead-only). Your helper is your own tool's smaller model —
Haiku (high effort) for Claude Opus, Luna (high) for Sol, GLM Flash for GLM MAX, Mimo Flash
for Mimo Pro. Never a full-strength model. Give it only the sub-tasks in plan §9b. Helper
rules: return finished work or an evidenced blocker; no design decisions; no merges or posts;
ask you when a stop-and-ask trigger fires; taken back after 30 minutes stuck.
Rules: https://github.com/popcre/ai-devops/blob/main/templates/system/model-tier-delegation.md
You check yourself: step 1 pre-check, step 3 checksums and timings, step 4 production proof,
step 6 decision. Update the STATUS table with an artifact for every ✅.
```
