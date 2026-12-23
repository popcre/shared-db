---
issue: 7965
status: OPEN
owner: claude/friendly-rhodes-6f0aa7
---

# Handoff — land the plan-once pass 2

Written 2026-12-22 2:10 PM EST by Claude (chat 78f3712e, machine edge-dev4).
Plan: [plan_pass2-plan-once.md](../plan_pass2-plan-once.md). Read its STATUS table first.

**Goal.** Make the required database check more than a minute faster while catching the same problems.

**Done.** The change is built, unit-tested and trialled on throwaway databases (plan section 6). It
is open as pull request #7987, held by the session "shared-db resolve github issues" (2dca280f).

**Not done.** It has not merged and there is no live proof. The plan's STATUS table is the
authority on what is next.

**Do not retry.** The per-call cache and splitting the job were both rejected (plan section 7).

**Keep.** Branch `throwaway/pass2-trial` holds the comparison harness; plan step 3 deletes it.
