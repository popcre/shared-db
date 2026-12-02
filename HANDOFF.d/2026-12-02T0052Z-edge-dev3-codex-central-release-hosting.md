---
issue: none
status: OPEN
owner: codex/central-release-hosting-handoff
summary: "Handoff for moving the central DesignFlow check off paid GitHub hosting."
kind: handoff
read-when: continuing the central release check hosting move
---

## 0. Business decisions
Albert said “No paid GitHub hosting for the central release check either.” He requested a new-session prompt. Confirm overlapping ownership before edits. No further business decision was identified.

## 1. Application
Shared-db centrally observes release readiness for six DesignFlow repositories. It verifies the current application heads and production database prerequisites. [Current release guide](https://github.com/popcre/shared-db/blob/main/docs/designflow-db-release.md)

## 2. Goal
Move the entire central release check off paid GitHub hosting while retaining notifications, readiness and status publication, and fallback operation.

## 3. Verified state
All original six issues are closed (#7258, #6904, #7277, #6807, #6968, #7150). GitHub sends signed consumer events directly to Monitor. The six former notification jobs are disabled and their dedicated key copies were removed. The receiver remains active. [Cutover proof](https://github.com/popcre/shared-db/issues/7150#issuecomment-7299249679)
The [central workflow](https://github.com/popcre/shared-db/blob/main/.github/workflows/designflow-db-release.yml) still selects GitHub-hosted runners for three jobs. No implementation for that separate move was started. No tracking issue or active owner for it was identified, so this branch preserves the handoff without opening a ticket during wrap-up.

## 4. Prior attempts
An earlier observer run rejected stale application heads after the branches moved. A new observer run completed successfully against current heads. Preserve that exact-head refusal. [Successful run](https://github.com/popcre/shared-db/actions/runs/46563222636)
Recent visible chats and GitHub search did not confirm another session owning the hosting move. Recheck current evidence before changing anything.

## 5. Findings
Direct notification delivery uses no runner. The central workflow still consumes hosted runner capacity. Credential-bearing steps need approved isolation. Simply relabeling those jobs to use a shared worker would not satisfy that requirement.

## 6. Next steps
1. Fetch current main and inspect open issues, PRs, and active chats for an owner. Coordinate if one exists. Otherwise establish one owning issue before making changes.
2. Inventory the three jobs, credentials, triggers, status publisher and fallback. Use an approved execution environment that isolates credentials and preserves exact-head readiness and existing permissions.
3. Implement and ship through the repository rules. Verify a genuine DesignFlow event triggers the central check and publishes readiness for current heads. Verify the fallback, confirm zero GitHub-hosted runner jobs for the central check, and attach live evidence to the owning issue.

## 7. Constraints
Keep the signed receiver, automatic promotion gates, read-only production defaults, and fixed dispatch destination. No manual production apply. Preserve the old delivery path until the replacement is verified. Use a new worktree based on current main.

## 8. Access
GitHub access was available here. Credentials are in 1Password vault vibe_coding. Do not move or disclose credential values in issue notes. [Monitor deployment](https://github.com/u2giants/synology-monitor/actions/runs/46561369566)

## 9. Open risk
Candidate hosting and actual ownership are unverified. Distinguish between a run losing readiness because a branch changed and a delivery failure. No database claim or migration is necessary for the hosting design unless the succeeding session independently finds a structural requirement.
