#!/usr/bin/env bash
# Trusted pure-prose route (#3383, #4960): writes pure_prose=true|false to GITHUB_OUTPUT.
#
# The proof is an exact BASE_SHA/HEAD_SHA git inventory including file modes. The
# classifier comes from the protected base, never from the head, so a head cannot
# rewrite its own grader. Fail closed: every other outcome keeps the full suite.
set -euo pipefail
echo 'pure_prose=false' >> "$GITHUB_OUTPUT"
if [ -z "${BASE_SHA:-}" ] || [ -z "${HEAD_SHA:-}" ]; then
  echo 'Full engineering path: no base/head pair to prove an inventory against.'
  exit 0
fi
if ! git fetch --no-tags --depth=1 origin "$BASE_SHA" "$HEAD_SHA"; then
  echo 'Full engineering path: base/head objects could not be fetched.'
  exit 0
fi
# Outside the working tree, so the suites still test the head.
scratch="$(mktemp -d)"
if ! git archive "$BASE_SHA" scripts/check-documents-ci-route.mjs scripts/lib/documents-only-change.mjs | tar -x -C "$scratch"; then
  echo 'Full engineering path: the protected base does not carry the route classifier.'
  exit 0
fi
if node "$scratch/scripts/check-documents-ci-route.mjs" "$BASE_SHA" "$HEAD_SHA"; then
  echo 'pure_prose=true' >> "$GITHUB_OUTPUT"
  echo '::notice::Pure-prose fast route proven from a trusted inventory; the suites below are skipped.'
else
  echo 'Full engineering path: the change is not proven pure prose.'
fi
