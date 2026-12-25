import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { CHECK_STEP, answeredBy, waitingAfter } from './designflow-db-release-answered.mjs'

const check = (conclusion, started_at) => ({ name: 'observe', steps: [{ name: 'Set up job', conclusion: 'success', started_at }, { name: CHECK_STEP, conclusion, started_at }] })
const world = (runs) => (path) => {
  if (path.endsWith('/runs/9')) return { created_at: '2026-12-25T01:00:00Z', run_started_at: '2026-12-25T05:00:00Z', head_sha: 'new' }
  if (path.includes('/workflows/')) return { workflow_runs: runs.map(({ id, event = 'schedule', head_sha = 'new' }) => ({ id, event, head_sha })) }
  return { jobs: runs.find((run) => path.endsWith(`/runs/${run.id}/jobs`)).jobs }
}

test('only a real check that started after the request answers it', () => {
  const later = { id: 1, jobs: [check('success', '2026-12-25T05:00:01Z')] }
  assert.equal(answeredBy('9', world([later])), 1)
  for (const other of [
    { id: 2, jobs: [check('success', '2026-12-25T04:59:59Z')] }, // too early, also for a retry of an old run
    { id: 3, jobs: [check('skipped', '2026-12-25T05:10:00Z')] }, // stepped aside itself
    { id: 4, jobs: [check('failure', '2026-12-25T05:10:00Z')] },
    { id: 5, jobs: [{ name: 'test' }] },
    { id: 6, event: 'pull_request', jobs: [check('success', '2026-12-25T05:10:00Z')] },
    { id: 7, head_sha: 'old', jobs: [check('success', '2026-12-25T05:10:00Z')] }, // older rules
    { id: 9, jobs: [check('success', '2026-12-25T05:10:00Z')] }, // itself
  ]) assert.equal(answeredBy('9', world([other])), null, `run ${other.id}`)
  assert.equal(answeredBy('9', world([{ id: 3, jobs: [check('skipped', '2026-12-25T05:10:00Z')] }, later])), 1)
  assert.equal(answeredBy('9', world([])), null)
  assert.throws(() => answeredBy('9', () => ({})), /request time/)
})

test('a run steps aside for a later request in line, but never when no recent run really checked', () => {
  const main = (id, extra = {}) => ({ id, event: 'workflow_dispatch', head_branch: 'main', ...extra })
  const line = (waiting, steps, status = 'pending') => (path) => {
    if (path.includes('status=success')) return { workflow_runs: steps.map((_, index) => main(index + 1)) }
    if (path.includes('/workflows/')) return { workflow_runs: path.includes(`status=${status}&`) ? waiting : [] }
    return { jobs: [check(steps[Number(path.match(/runs\/(\d+)\/jobs/)[1]) - 1], '2026-12-25T04:00:00Z')] }
  }
  assert.equal(waitingAfter('9', line([main(12), main(8)], ['skipped', 'success'])), 12)
  assert.equal(waitingAfter('9', line([main(12)], ['success'], 'queued')), 12)
  assert.equal(waitingAfter('9', line([main(12)], ['skipped', 'skipped'])), null) // a steady stream still gets a check
  for (const other of [main(8), main(9), main(12, { event: 'pull_request' }), main(12, { head_branch: 'other' })]) {
    assert.equal(waitingAfter('9', line([other], ['success'])), null)
  }
})

test('the workflow asks first, never skips the hourly full recheck, and skips every later step', () => {
  const text = readFileSync('.github/workflows/designflow-db-release.yml', 'utf8')
  const observe = text.slice(text.indexOf('\n  observe:'), text.indexOf('\n  contract-sync:'))
  assert.match(observe, /id: answered\n\s+if: github\.event\.schedule != '17 \* \* \* \*'\n/)
  assert.equal(observe.split(`- name: ${CHECK_STEP}\n        if: steps.answered.outputs.answered != 'true'\n`).length, 2)
  const steps = observe.slice(observe.indexOf('id: answered')).split('\n      - name: ').slice(1)
  assert.equal(steps.length, 5)
  for (const step of steps) assert.match(step, /\n {8}if: (always\(\) && )?steps\.answered\.outputs\.answered != 'true'\n/)
  assert.match(text.slice(text.indexOf('\n  contract-sync:')), /needs\.observe\.outputs\.answered != 'true'/)
})
