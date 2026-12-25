#!/usr/bin/env node
// The applied-migration check needs the live ledgers, and so a database token.
// Code from a pull request must never hold one (#8181), so the check runs in
// `applied-migration-edit.yml` from trusted main and records its verdict as a
// commit status on the pull request head. This file has both ends:
//
//   --publish <head sha> <exit code>   trusted side: write the verdict
//   --require --base <ref>             change side: demand it, with no token
//
// In the merge queue the verdict is on the queue's own commit, which did not exist
// before the change was queued, so an earlier success can never stand in for it.
//
// A verdict names a digest of the exact migration files it judged, so it can
// never be reused for other content. Missing, old or foreign means refused.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { editedMigrations, Unknown } from './check-applied-migration-edit.mjs'
import { runGitHubCommand } from './lib/github-transport.mjs'
import { resolveBaseRef, gitProbe } from './lib/resolve-base-ref.mjs'

export const CONTEXT = 'applied-migration-edit'
export const MAX_AGE_MS = 24 * 60 * 60_000
const WAIT_MS = 8 * 60_000
const SHA = /^[0-9a-f]{40}$/

const git = (args) => execFileSync('git', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

export function digestOf(edits, blobAt) {
  const rows = edits.map((edit) => `${edit.kind} ${edit.file} ${blobAt(edit.file)}`).sort()
  return createHash('sha256').update(rows.join('\n')).digest('hex').slice(0, 24)
}

function blobAt(head) {
  return (file) => {
    // An absent file is a real answer (deleted); a git failure is not.
    const row = git(['ls-tree', head, '--', file]).trim()
    return row === '' ? 'absent' : row.split(/\s+/)[2]
  }
}

export const defaultIo = {
  edits: (baseRef, head) => editedMigrations(baseRef, { head }),
  digest: (edits, head) => digestOf(edits, blobAt(head)),
  // A pull request run checks out a merge of its head into main; a merge-queue
  // run checks out one such merge per queued pull request.
  heads(baseRef) {
    const base = resolveBaseRef(baseRef, { git: gitProbe(git) })
    return git(['log', '--first-parent', '--format=%P', `${base}..HEAD`]).trim().split('\n').filter(Boolean).map((parents) => parents.split(' '))
  },
  statuses: (sha) => JSON.parse(runGitHubCommand(['api', `repos/${process.env.GITHUB_REPOSITORY}/commits/${sha}/statuses?per_page=100`])),
  publish: (sha, body) => runGitHubCommand(['api', `repos/${process.env.GITHUB_REPOSITORY}/statuses/${sha}`, '--method', 'POST', '--input', '-'], { input: JSON.stringify(body) }),
  queued: () => process.env.GITHUB_EVENT_NAME === 'merge_group' ? git(['rev-parse', 'HEAD']).trim() : null,
  now: () => Date.now(),
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
}

/** 'success', 'failure' or 'missing' for one head and one digest. */
export function readVerdict(statuses, digest, now) {
  const row = statuses.find((status) => status.context === CONTEXT && status.creator?.login === 'github-actions[bot]')
  if (!row || !String(row.description ?? '').endsWith(`[${digest}]`)) return 'missing'
  const age = now - Date.parse(row.created_at)
  if (!(age >= -5 * 60_000 && age <= MAX_AGE_MS)) return 'missing'
  return row.state === 'success' ? 'success' : row.state === 'pending' ? 'missing' : 'failure'
}

export async function requireVerdict(baseRef, io = defaultIo, log = console.log) {
  const all = io.edits(baseRef, 'HEAD')
  if (all.length === 0) { log('OK: no migration file is added or changed, so no ledger verdict is needed.'); return 0 }
  const judged = new Set()
  const waiting = []
  const queued = io.queued()
  if (queued) {
    for (const edit of all) judged.add(edit.file)
    waiting.push({ head: queued, digest: io.digest(all, 'HEAD') })
  }
  for (const parents of queued ? [] : io.heads(baseRef)) {
    if (parents.length !== 2) throw new Unknown('the checkout is not a merge of pull request heads into main')
    const head = parents[1]
    const edits = io.edits(baseRef, head)
    if (edits.length === 0) continue
    for (const edit of edits) judged.add(edit.file)
    waiting.push({ head, digest: io.digest(edits, head) })
  }
  const unjudged = all.filter((edit) => !judged.has(edit.file))
  if (unjudged.length > 0) throw new Unknown(`no pull request head accounts for ${unjudged.map((edit) => edit.file).join(', ')}`)
  const deadline = io.now() + WAIT_MS
  for (const { head, digest } of waiting) {
    for (;;) {
      const verdict = readVerdict(io.statuses(head), digest, io.now())
      if (verdict === 'success') { log(`OK: trusted verdict for ${head} covers this exact content.`); break }
      if (verdict === 'failure') { log(`REFUSED: the trusted check refused ${head}. Open its "Applied migration check" run for the reason.`); return 1 }
      if (io.now() >= deadline) throw new Unknown(`no current trusted verdict exists for ${head}. Run applied-migration-edit.yml for that pull request, then run this again`)
      await io.sleep(15_000)
    }
  }
  return 0
}

export function publishVerdict(baseRef, head, code, io = defaultIo) {
  if (!SHA.test(head)) throw new Unknown('an exact head commit is required')
  const edits = io.edits(baseRef, head)
  const state = code === 0 ? 'success' : code === 1 ? 'failure' : 'error'
  const text = { success: 'No applied migration is edited', failure: 'An applied migration is edited', error: 'The check could not run' }[state]
  io.publish(head, { state, context: CONTEXT, description: `${text} [${io.digest(edits, head)}]`,
    target_url: `https://github.com/${process.env.GITHUB_REPOSITORY}/actions/runs/${process.env.GITHUB_RUN_ID}` })
  return state
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2)
  const base = args.includes('--base') ? args[args.indexOf('--base') + 1] : 'origin/main'
  try {
    if (args[0] === '--require') process.exitCode = await requireVerdict(base)
    else if (args[0] === '--publish' && /^\d+$/.test(args[2] ?? '')) console.log(publishVerdict(base, args[1], Number(args[2])))
    else throw new Unknown('use --require [--base ref] or --publish <head sha> <exit code> [--base ref]')
  } catch (problem) {
    console.error(`UNKNOWN: ${problem.message}`)
    process.exitCode = 2
  }
}
