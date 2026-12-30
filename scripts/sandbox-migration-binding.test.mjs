import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { checkSourcePr, checkDryRun, isOnMain, BindingRefusal, SANDBOX_WORKFLOW_PATH } from './sandbox-migration-binding.mjs'

const MAIN = 'a'.repeat(40)
const pr = { number: 7, merged: true, merge_commit_sha: 'b'.repeat(40), head: { sha: 'c'.repeat(40) } }
const files = [{ status: 'added', filename: 'supabase/migrations/20260101000000_x.sql' }]
const yes = () => true

test('a merged, on-main source PR that added every version yields its head', () => {
  assert.equal(checkSourcePr({ pr, files, commitSha: MAIN, allowlist: '20260101000000', isAncestor: yes }), 'c'.repeat(40))
})

test('unmerged, off-main, unauthored, modified-only and malformed inputs refuse', () => {
  const cases = [
    { pr: { ...pr, merged: false } },
    { isAncestor: () => false },
    { allowlist: '20260102000000' },
    { files: [{ status: 'modified', filename: files[0].filename }] },
    { allowlist: '' },
    { allowlist: '20260101000000,20260101000000' },
    { allowlist: '20260102000000,20260101000000' },
    { commitSha: 'main' },
    { pr: { ...pr, merge_commit_sha: null } },
  ]
  for (const c of cases) {
    assert.throws(() => checkSourcePr({ pr, files, commitSha: MAIN, allowlist: '20260101000000', isAncestor: yes, ...c }), BindingRefusal)
  }
})

test('dry-run evidence must be a successful dispatch of this workflow at the exact commit', () => {
  const run = { id: 1, path: SANDBOX_WORKFLOW_PATH, conclusion: 'success', head_sha: MAIN, event: 'workflow_dispatch' }
  const artifacts = [{ name: `sandbox-migration-dry-run-${MAIN}` }]
  checkDryRun({ run, artifacts, commitSha: MAIN })
  for (const change of [{ path: '.github/workflows/shared-supabase-migrations.yml' }, { conclusion: 'failure' }, { head_sha: 'd'.repeat(40) }, { event: 'push' }]) {
    assert.throws(() => checkDryRun({ run: { ...run, ...change }, artifacts, commitSha: MAIN }), BindingRefusal)
  }
  for (const bad of [[], [{ name: `sandbox-migration-apply-${MAIN}` }], [...artifacts, { name: `sandbox-migration-apply-${MAIN}` }]]) {
    assert.throws(() => checkDryRun({ run, artifacts: bad, commitSha: MAIN }), BindingRefusal)
  }
})

test('a merge commit counts as on main directly, or by its exact recorded new id only', () => {
  const repo = mkdtempSync(join(tmpdir(), 'sandbox-binding-'))
  try {
    const git = (...args) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...args], { cwd: repo, encoding: 'utf8' }).trim()
    const commit = (name) => { git('commit', '-q', '--allow-empty', '-m', name); return git('rev-parse', 'HEAD') }
    git('init', '-q', '-b', 'main')
    const renamed = commit('new id')
    git('checkout', '-q', '--orphan', 'old')
    const original = commit('original id')
    const unknown = commit('never merged')
    git('checkout', '-q', 'main')
    const before = commit('main without the record')
    assert.equal(isOnMain(renamed, before, repo), true)
    assert.equal(isOnMain(original, before, repo), false)

    mkdirSync(join(repo, 'config'))
    writeFileSync(join(repo, 'config/renamed-main-commits.json'), JSON.stringify({ [original]: renamed }))
    assert.equal(isOnMain(original, before, repo), false, 'an uncommitted record proves nothing')
    git('add', '.')
    const after = commit('record')
    assert.equal(isOnMain(original, after, repo), true)
    assert.equal(isOnMain(unknown, after, repo), false)
  } finally {
    rmSync(repo, { recursive: true, force: true })
  }
})
