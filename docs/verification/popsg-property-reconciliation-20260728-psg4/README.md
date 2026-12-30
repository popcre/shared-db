---
summary: PSG-4 owner decision package for Batch 01 exact existing matches (51 rows, 44,331 files), pending Albert's explicit approval.
kind: proof
status: open
read-when: deciding whether to approve PopSG Batch 01 property matches
---

# PSG-4 owner decision package: Batch 01 exact existing

**Status:** PENDING ALBERT'S EXPLICIT PSG-4 APPROVAL
**Scope:** 51 same-parent exact matches affecting 44,331 active files
**Frozen source SHA-256:** `f59118aa0eac1772473ec21b427b6b79ad923c16328d5e8318015fd53a46643e`
**Immutable package SHA-256:** `e4ad02fd19491cef12a9a78204e7fca457c0ebefcc5197099e30cd39a64e0f68`

## Business decision

The recommendation is to approve all 51 rows. Each observed PopSG Property value exactly matches
an existing canonical Property name or code under the same resolved Licensor. This package creates
nothing and changes nothing. Approval only records the bounded PSG-4 business decision for later,
separately authorized PSG-5 work.

## Totals

| Decision | Rows | Files |
|---|---:|---:|
| Approve `exact_existing` same-parent target | 51 | 44,331 |
| Reject | 0 | 0 |
| Defer inside this package | 0 | 0 |
| Canonical create | 0 | 0 |

## Highest-impact rows

| Licensor | Observed value | Existing Property | Files |
|---|---|---|---:|
| DISNEY | DY/WP | WP / DY/WP | 6,887 |
| WARNER BROS | WB/LT | LT / WB/LT | 3,402 |
| VIACOM MULTI | VM/SB | SB / VM/SB | 2,868 |
| DISNEY | frozen | FZ / DY/FZ | 2,692 |
| AARDMAN ANIMATIONS | AA/SSE | SSE / AA/SSE | 2,657 |
| DISNEY | cars | CAR / property cade6ab2-d287-48e1-82f9-d1655c33030b,594 |
| NBC | NB/GD | GD / NB/GD | 1,902 |
| NBC | NB/SH | SH / NB/SH | 1,692 |
| NBC | NB/KP | KP / NB/KP | 1,325 |
| NBC | minions | MN / NB/MN | 1,284 |

## Parent proof

Every row fails closed unless its resolved Licensor ID exactly equals the target Property's parent
Licensor ID in the frozen PSG-2 evidence. All 51 rows passed. The package also requires an existing
target Property ID, an exact-name or exact-code reason, no fuzzy selection, no cross-parent flag,
and no already-effective proposal.

## Explicit exclusions

This package does not include or approve Batch 02, canonical creates, the 6,961 at-risk removals,
ambiguous or deferred rows, schema or migration work, RLS or RPC work, database writes, mapping
activation, tag rebuilds, deployment, production, or PSG-5.

## Exact owner approval language

Copy the single line from `approval-language.txt` exactly. The package remains pending until
Albert sends that exact bounded approval. The message timestamp becomes the owner decision
timestamp. Any changed decision row, source byte, or approval scope requires a new package and
new approval.

## Files and validation

- `decisions.csv`: one row per decision, including disposition, reason, parent evidence,
  evidence reviewer/time, and the pending owner reviewer/time contract.
- `manifest.json`: source binding, file hashes, exclusions, and immutable package hash.
- `approval-language.txt`: exact bounded words Albert must send.
- `node scripts/popsg-property-psg4-decision-package.test.cjs`: reproduces and verifies the
  source hash, 51 rows, 44,331 files, every parent edge, every exclusion, and all package hashes.
