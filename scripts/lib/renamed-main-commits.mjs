// main was renumbered on 2026-12-30: same files, new commit ids. GitHub keeps the
// original merge id on every older pull request. This is the JavaScript side of
// scripts/main_lineage.py: a commit is on main by plain ancestry, or by its exact
// entry in config/renamed-main-commits.json whose new id passes the same test.
import { readFileSync } from 'node:fs'

const SHA = /^[0-9a-f]{40}$/
let cached

export function renamedMainCommits() {
  if (cached) return cached
  const map = JSON.parse(readFileSync(new URL('../../config/renamed-main-commits.json', import.meta.url), 'utf8'))
  if (Object.entries(map).some(([from, to]) => !SHA.test(from) || !SHA.test(to))) throw new Error('config/renamed-main-commits.json must map exact commit ids')
  return (cached = map)
}

const contains = (c) => ['identical', 'ahead'].includes(c?.status) && c?.behind_by === 0

// compare(base, head) is GitHub's compare. The direct answer stands unless an exact
// entry renames one side AND the renamed pair is proven contained.
export function compareOnMain(compare, base, head, renames = renamedMainCommits()) {
  let direct, failure
  try { direct = compare(base, head) } catch (error) { failure = error }
  if (!failure && contains(direct)) return direct
  const from = Object.hasOwn(renames, base) ? renames[base] : base, to = Object.hasOwn(renames, head) ? renames[head] : head
  if (from !== base || to !== head) {
    const renamed = compare(from, to)
    if (contains(renamed)) return renamed
  }
  if (failure) throw failure
  return direct
}

// The id under which GitHub serves a shared-db commit today.
export function renamedCommit(repo, ref, renames = renamedMainCommits()) {
  return /^(?:popcre|u2giants)\/shared-db$/.test(repo) && Object.hasOwn(renames, ref) ? renames[ref] : ref
}
