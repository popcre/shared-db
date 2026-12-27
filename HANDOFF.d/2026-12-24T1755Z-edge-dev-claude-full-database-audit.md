---
issue: 8169
status: OPEN
owner: claude/exciting-stonebraker-ffdd48
repo: popcre/shared-db
---

# Handoff: 21 planned fixes from the full database audit of December 24, 2026

First written December 24, 2026 by the Claude chat "Database audit with Supabase MCP" (9a40a5e7). Rewritten by the same chat on December 24, 2026 at 4:13 PM EST for a coordinator session. The file name stays because all 21 issues link to it. Times are EST.

## 0. Business decisions only the owner can make

**Blocking:** none.

**Recoverable, not blocking:**

- How long must DesignFlow change history be kept ([popcre/shared-db#8166](https://github.com/popcre/shared-db/issues/8166))? Recommendation: keep all of it, which is the default in the plan.
- Answered: a factory may quote one item more than once, so `RFQVendor` has no unique rule ([popcre/shared-db#8170](https://github.com/popcre/shared-db/issues/8170); `docs/business-rules/rfq-pricing.md`, "Duplicate factory rule").

**Not part of this work, and nobody is on it:** none that needs a business ruling. Backup retention and the last restore test were not visible to the audit; that is a technical check for an AI session.

**Already settled, do not re-ask:**

- The owner wants every finding fixed by a coordinator session with one nested session per fix, on Claude Opus 5.6 at low effort. Owner's words, December 24, 2026: "act as coordinator and have opus 5.6 low nested subsessions fix each".
- Leaked-password protection was declined. The image search index stays.
- No human approval is needed for database changes or merges. Reviews are advice only.

## 1. What this application is

One Supabase Postgres database serves POP Creations' applications: The Oracle (AI assistant), PopDAM (picture library), PopCRM (customer records) and DesignFlow (product design, quotes and production). Its structure is defined only in [popcre/shared-db](https://github.com/popcre/shared-db). Merged migrations reach production through automatic promotion. Read [AGENTS.md](https://github.com/popcre/shared-db/blob/main/AGENTS.md) and [the current workflow](https://github.com/popcre/shared-db/blob/main/docs/agents/current-workflow.md) first.

## 2. What we set out to do this session, and why

The owner asked for a rigorous audit of the whole database, and a planned GitHub issue for every problem. The aim is working pages, less wasted work on a small server, and rules in the database that are true.

## 3. Current state

Read on December 24, 2026 at 4:13 PM EST; `main` was [4b05dae2c](https://github.com/popcre/shared-db/commit/4b05dae2c). Re-check everything that can move.

- **Done:** [the full audit report](https://github.com/popcre/shared-db/blob/main/docs/verification/database-efficiency/20261224T1755Z/full-database-audit.md) is on `main`, merged by [popcre/shared-db#8173](https://github.com/popcre/shared-db/pull/8173). All 21 issues are open, each with a self-contained plan.
- **Not done:** this session fixed nothing. It wrote nothing to preview or production, held no claim, and started no other session.
- **Someone else is on finding 3** ([popcre/shared-db#8154](https://github.com/popcre/shared-db/issues/8154)): the Claude chat "Search and database speed issues (8 issues)" (96cb4a46) on edge-dev4 claimed it at 3:02 PM and has [popcre/shared-db#8233](https://github.com/popcre/shared-db/pull/8233) open. That pull request changes the ColdLion loader files that finding 7 also changes.
- **Finding 6 has better evidence now** ([popcre/shared-db#8157](https://github.com/popcre/shared-db/issues/8157)): the DesignFlow performance review commented with heavier callers, a better index order for `licensingStatus`, an existing index name to reuse for `user_notification`, and a fifth table, `itemDetail`. Read that comment before step 1.

**Coordinator update, December 26, 2026, 5:45 PM EST** (chat edac47be). This replaces the lines above where they differ.

- **Finished:** findings 1, 2, 4, 8, 11, 14, 16 and 21. Left from 16, on [popcre/shared-db#8412](https://github.com/popcre/shared-db/issues/8412): only removing the eight archived backups, from February 22, 2027. The permanent status history is live and the temporary watch schema was removed December 25, 8:02 PM.
- **Released, waiting only for the live proof.** The exact re-check is on each issue: finding 6 ([popcre/shared-db#8157](https://github.com/popcre/shared-db/issues/8157), December 28, 6:45 PM; on the December 25 holiday four of five tables passed), finding 5 ([popcre/shared-db#8156](https://github.com/popcre/shared-db/issues/8156), December 28, 6:25 PM, because nothing was prepared over the holiday), finding 13 ([popcre/shared-db#8164](https://github.com/popcre/shared-db/issues/8164), January 1, 2027, 3:15 AM).
- **Released, one step left:** finding 15 ([popcre/shared-db#8166](https://github.com/popcre/shared-db/issues/8166)). The old copy is archived and locked. It may be dropped from January 24, 2027, after the three checks in the last comment there; until then its 407 MB is not returned.
- **Released, proof running:** finding 7 ([popcre/shared-db#8158](https://github.com/popcre/shared-db/issues/8158)), due December 28, 9:30 AM, after three nightly loads and the three-day look-back; the first night passed. Then the same change is still to be built for the other three ColdLion tables; the design is in the release comment there.
- **Partly released:** finding 9 ([popcre/shared-db#8160](https://github.com/popcre/shared-db/issues/8160)). `core` and `pim` are live and proven. `app`, one `plm` table and `crm` are left for the December 28 task; start from [the hand-over](https://github.com/popcre/shared-db/issues/8160#issuecomment-8098710742).
- **Released December 25, 2:07 PM, checks left:** finding 19 ([popcre/shared-db#8170](https://github.com/popcre/shared-db/issues/8170)). The apps and the attachment rule are live and no row was removed. The 24-hour check found no fault but proves nothing yet, because nobody added an attachment or quote ([result](https://github.com/popcre/shared-db/issues/8170#issuecomment-8095680458)). The 7-day check is due January 2, 2:10 PM; [the last comment there](https://github.com/popcre/shared-db/issues/8170#issuecomment-8074278911) holds the exact queries and pass values.
- **Released December 26, 7:33 PM, check left:** finding 20 ([popcre/shared-db#8171](https://github.com/popcre/shared-db/issues/8171)). The twelve rules are gone and every right is unchanged; the 24-hour check is due December 27, 7:35 PM ([steps](https://github.com/popcre/shared-db/issues/8171#issuecomment-8107640822)).
- **Order for finding 9:** leave the `crm` rules until the coordinator of popcrm-web#147 says its changes are live; see [popcre/shared-db#8160](https://github.com/popcre/shared-db/issues/8160).
- **Restart:** done December 25, 9:07 AM ([popcre/shared-db#8154](https://github.com/popcre/shared-db/issues/8154)). Production was then upgraded to Postgres 17.12 on December 26 (last start 6:30:36 PM), which reset the use counters: never compare a counter with a value from before that. Those for findings 10 and 11 are also saved in `docs/verification/database-efficiency/20261224T200848Z/run1/indexes.csv`.
- **Scheduled on edge-dev (desktop app, all times EST).** Each task holds its own full brief and runs once; if the app is closed, it runs at the next start: December 27, 7:40 PM, finding 20 ([popcre/shared-db#8171](https://github.com/popcre/shared-db/issues/8171)), `audit-fix-20-oracle-reads-check`; December 28, 9:40 AM, finding 7 ([popcre/shared-db#8158](https://github.com/popcre/shared-db/issues/8158)), `audit-fix-7-coldlion-final`; December 28, 2:10 PM, finding 9 ([popcre/shared-db#8160](https://github.com/popcre/shared-db/issues/8160)), `audit-fix-9-access-checks-rest`; December 28, 6:25 PM, finding 5 ([popcre/shared-db#8156](https://github.com/popcre/shared-db/issues/8156)), `audit-fix-5-customs-text-check`; December 28, 6:45 PM, finding 6 ([popcre/shared-db#8157](https://github.com/popcre/shared-db/issues/8157)), `audit-fix-6-lookup-indexes-check`; January 1, 2027, 9:25 AM, finding 13 ([popcre/shared-db#8164](https://github.com/popcre/shared-db/issues/8164)), `audit-fix-13-login-limits-proof`; January 2, 2:10 PM, finding 19 ([popcre/shared-db#8170](https://github.com/popcre/shared-db/issues/8170)), `audit-fix-19-duplicate-saves-proof`; January 9, 6:40 PM, finding 10 ([popcre/shared-db#8161](https://github.com/popcre/shared-db/issues/8161)), `audit-fix-10-unused-indexes`, moved because its 14 days of use counts restarted; January 24, 10:00 AM, finding 15 ([popcre/shared-db#8166](https://github.com/popcre/shared-db/issues/8166)), `shared-db-8166-drop-archived-audit-copy`; March 4, 9:40 AM, finding 16 ([popcre/shared-db#8412](https://github.com/popcre/shared-db/issues/8412)), `audit-fix-16-remove-archived-backups`. If a date passed and its issue shows nothing new, do that step by hand from the issue.

## 4. Everything we tried that did not work

- **Trusting a code search to find function callers.** The page broken by finding 1 was missed that way by an earlier clean-up. Check the live page as well.
- **Statistics as proof that an index is unused.** Counters restarted December 14 at 5:42 PM, so the audit had only 10 days. The rule is at least 14 days.
- **The local `supabase` tool server** failed to connect all day. The claude.ai Supabase connector worked for logs, at most 24 hours per query, and rejects backslashes.
- **The read-only login** (`ai_readonly_reader`) cannot read the `cron`, `storage` or `extensions` schemas. Do not switch to a stronger login.
- **`ai-pr-wait` without `--repo popcre/shared-db`** stopped at once: it could not determine the repository.

## 5. Root causes and key findings

Each issue holds its own evidence and root cause. Four patterns explain most of them:

- Permissions removed without opening the affected page (finding 1).
- Errors that are swallowed or logged but never raised as an alert (findings 2, 4, 5).
- Rows rewritten when nothing changed, or when only a status changed (findings 7, 8, 18).
- Temporary settings and copies with no end date (findings 3, 15, 16).

## 6. Exact next steps

One nested session per issue. Run lanes side by side. Inside a lane, run the issues one after another, because most share tables or files. Start with the first issue of lanes A to E, no more than five sessions at once. Start the next issue when one finishes.

**You'll know a line is finished when** its issue is closed, every box in its section 13 is ticked with evidence, and the coordinator has opened that evidence.

### Lane A: PopCRM

- [x] **1.** PopCRM Overview panels are refused by the database since a permission clean-up (Critical; [popcre/shared-db#8152](https://github.com/popcre/shared-db/issues/8152)). Proven live December 24, 2026: released 5:41 PM, page loads, no refusals since; the coordinator confirmed it in the production logs.

### Lane B: Oracle

- [x] **2.** Oracle AI health reports open unlimited database connections; about 20,000 a day are refused (High; [popcre/shared-db#8153](https://github.com/popcre/shared-db/issues/8153)). Proven live December 25, 2026: 0 refusals in 24 hours (19,782 the day before); every report since the last start was saved.

### Lane C: DesignFlow code

- [x] **4.** DesignFlow item page asks for a column that does not exist, silently disabling a cutover check (Medium; [popcre/shared-db#8155](https://github.com/popcre/shared-db/issues/8155)). Proven live December 25, 2026: 38 item pages compared, no lookup error in 24 hours (403 in the day before).
- [ ] **5.** DesignFlow HTS preparation queries name tables without their schema and fail (Medium; [popcre/shared-db#8156](https://github.com/popcre/shared-db/issues/8156)).

### Lane D: DesignFlow tables

- [ ] **6.** DesignFlow notification, attachment, licensing and product-code lookups scan whole tables (Medium; [popcre/shared-db#8157](https://github.com/popcre/shared-db/issues/8157)). Read the new comment first.
- [ ] **19.** DesignFlow "find or create" saves are slow and have already allowed duplicates (Low; [popcre/shared-db#8170](https://github.com/popcre/shared-db/issues/8170)).
- [ ] **20.** Nine access rules have no effect because row security is off on their tables (Low; [popcre/shared-db#8171](https://github.com/popcre/shared-db/issues/8171)).
- [ ] **17.** DesignFlow stores some prices as approximate numbers and many dates as text (Low; [popcre/shared-db#8168](https://github.com/popcre/shared-db/issues/8168)).

### Lane E: PopDAM and large indexes

- [x] **21.** An idle PopDAM worker asks for style-guide work every second and never finds any (Medium; [popcre/shared-db#8172](https://github.com/popcre/shared-db/issues/8172)). Proven live December 25, 2026: about 2,380 idle checks a day, new pictures searchable in 12 seconds. A slow large load is separate: [u2giants/popdam3#2600](https://github.com/u2giants/popdam3/issues/2600).
- [ ] **10.** About 5 GB of indexes were never used in 10 days, including 2.6 GB behind AI search (Medium; [popcre/shared-db#8161](https://github.com/popcre/shared-db/issues/8161)). Save the index counters before any restart. Remove nothing before December 28 at 5:42 PM; if a restart resets the counters, the 14 days start again.
- [ ] **12.** A few customer and factory links have no index, so changes to a customer scan large tables (Low; [popcre/shared-db#8163](https://github.com/popcre/shared-db/issues/8163)).
- [ ] **18.** The main PopDAM assets table does too many jobs, making every update expensive (Medium; [popcre/shared-db#8169](https://github.com/popcre/shared-db/issues/8169)). Last: fewer indexes change its case.

### Lane F: rules and access

- [x] **14.** Ten data rules were added but never verified; three of them are already broken (Medium; [popcre/shared-db#8165](https://github.com/popcre/shared-db/issues/8165)).
- [ ] **9.** 410 access rules re-check the user's role for every row instead of once per query (Medium; [popcre/shared-db#8160](https://github.com/popcre/shared-db/issues/8160)).

### Lane G: independent small work

- [ ] **13.** Most application logins have no query time limit, and some have no connection limit (Medium; [popcre/shared-db#8164](https://github.com/popcre/shared-db/issues/8164)).
- [x] **11.** Twelve exact-duplicate indexes and about sixty overlapping ones add write cost for no benefit (Low; [popcre/shared-db#8162](https://github.com/popcre/shared-db/issues/8162)). Twelve duplicates and six covered indexes dropped December 25, 2026; the 24-hour check [passed December 26, 11:33 AM EST](https://github.com/popcre/shared-db/issues/8162#issuecomment-8097946667).
- [x] **8.** PopDAM heartbeat and crawl-tracking rows are rewritten constantly (Low; [popcre/shared-db#8159](https://github.com/popcre/shared-db/issues/8159)). Live December 25, 2026; the 24-hour check [passed December 26, 5:41 PM EST](https://github.com/popcre/shared-db/issues/8159#issuecomment-8105208604).

### Lane H: history and leftovers

- [ ] **15.** The audit history has no lifecycle, and an old frozen copy takes another 407 MB (Medium; [popcre/shared-db#8166](https://github.com/popcre/shared-db/issues/8166)).
- [x] **16.** Temporary backup tables and an overdue watch schema are still in production (Low; [popcre/shared-db#8167](https://github.com/popcre/shared-db/issues/8167)). Eight backups archived; their later removal and the watch decision are in [popcre/shared-db#8412](https://github.com/popcre/shared-db/issues/8412).

### Lane I: ColdLion loader

- [ ] **7.** The nightly ColdLion load rewrites every row even when nothing changed (Medium; [popcre/shared-db#8158](https://github.com/popcre/shared-db/issues/8158)). Start only after popcre/shared-db#8233 has merged or closed.

### Owned by another session

- [ ] **3.** Statement statistics grew eightfold for a finished test and now write about 310 GB of temporary files a day (High; [popcre/shared-db#8154](https://github.com/popcre/shared-db/issues/8154)). Do not start it. Take it over only if its owner releases it, or shows no progress for 30 minutes and does not answer.

## 7. Constraints and gotchas in force

- Structure changes only by a new migration in `popcre/shared-db`, claim-first on the existing issue. Never edit an applied migration. No manual production command.
- Each session has its own worktree in each repository it edits. Never push to a protected `main`. DesignFlow goes from the owner's sandbox branch to `develop` and `main` by pull request under that repository's `GATEKEEPER.md`.
- Promotion to production is shared. Keep migration pull requests small, and confirm each one reached production before calling it done.
- This repository is public: no secrets, project identifiers, personal names or customer rows.
- One issue per need. Leave a proof gap as a checklist item on the same issue, never as a new issue.
- No wait or hold longer than 30 minutes. A longer measurement is recorded on the issue while other work continues.

## 8. Access and environment

- GitHub: `gh`, signed in as `u2giants`, which also covers `popcre`.
- Read-only production checks: login `ai_readonly_reader`; steps and the 1Password location are in [the credentials runbook](https://github.com/popcre/shared-db/blob/main/docs/agents/runbooks-credentials-cli-and-gotchas.md). Wrap checks in `BEGIN READ ONLY; … COMMIT;`.
- Applications: [popcrm-web](https://github.com/u2giants/popcrm-web), [theoracle](https://github.com/u2giants/theoracle), [popdam3](https://github.com/u2giants/popdam3), and the `popcre/designflow-*` repositories. Each `AGENTS.md` gives its run, test and deploy steps.

## 9. Open questions and risks

- Several figures were 24-hour or 10-day samples. Every plan re-measures first; if a problem is already gone, record the proof and close the issue.
- The restart in finding 3 clears usage counters and briefly disconnects every application.
- Findings 15 to 17 remove or convert data. Each needs a tested, restorable copy first.
- About 9% of transactions roll back, and only part is explained. The report lists this as an unknown, not a finding.

## Coordinator launch prompt

```text
You are the coordinator for the 21 fixes from the December 24, 2026 audit of POP Creations' shared database. Goal: every fix is live in production and proven, with nothing broken on the way.

Read first, in this order:
1. https://github.com/popcre/shared-db/blob/main/HANDOFF.d/2026-12-24T1755Z-edge-dev-claude-full-database-audit.md (current state, lanes, order, traps)
2. https://github.com/popcre/shared-db/blob/main/AGENTS.md
Each issue, popcre/shared-db#8152 to #8172, holds its own complete plan. The audit is done; do not redo it.

You coordinate; you do not write the fixes. I am asking you to start one nested session per issue, now and without checking with me, each on Claude Opus 5.6 at low effort. With mcp__ccd_session__start_session use: initiation "user_asked", context "fresh", model "claude-opus-5-6", effort "low", use_worktree true. Sessions may also work in the application repositories an issue names (popcrm-web, theoracle, popdam3, designflow-*), in their own worktree there.

Order: run the handoff's lanes side by side, one issue at a time inside each lane, at most five sessions at once. Start with #8152 (a live PopCRM page is broken), #8153, #8155, #8157 and #8172. When one finishes, start the next.
- #8154 belongs to another chat (96cb4a46). Do not start it.
- #8158 waits until pull request popcre/shared-db#8233 has merged or closed.
- #8161 and #8162: save the index-use counters before any database restart. #8161 removes nothing before December 28, 5:42 PM EST, and later if a restart resets the counters.

Before starting each session, check that its issue is still open and unclaimed, and read its newest comments. Give each session this brief, filled in:
"You own popcre/shared-db#<n> from start to live proof. Read the whole issue and its comments, then AGENTS.md in every repository you touch. Re-check the problem first; if it is already gone, prove it, record it and close the issue. Follow the plan; the goal in section 1 wins over any step. Claim the exact database objects on the issue before structural work. Change the database only through a migration in popcre/shared-db and its automatic promotion. Merge your own pull requests through the normal route. Your helper is your own tool's smaller model — Haiku (high effort) for Claude Opus. Never a full-strength model. Update the issue's STATUS table with evidence. Report back only when finished, blocked, or needing a decision or a shared resource. Finished means live in production, proven on the issue, claims released, issue closed."

Your own duties:
- Open the evidence yourself before accepting "finished". A session's report is not proof.
- Never let two sessions change the same table, file or migration at once.
- Treat 30 minutes without progress as broken: step in or reassign. Do not poll.
- Decide technical questions yourself. Bring me only business questions, all at once, through the Questions for Albert page.
- Tick each finished line in the handoff, in small batches, by pull request. When all 21 are proven, remove the handoff and tell me in plain words what improved.
- If your session wears out, use the close-nested skill to hand over.

Start now: verify the current state, then start the first five sessions.
```

Posted by Claude chat "Database audit with Supabase MCP" (9a40a5e7) on edge-dev
