import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { CHECK_STEP, answeredBy } from './designflow-db-release-answered.mjs'

const check = (conclusion, started_at) => ({ name: 'observe', steps: [{ name: 'Set up job', conclusion: 'success', started_at }, { name: CHECK_STEP, conclusion, started_at }] })
const world = (runs) => (path) => {
  if (path.endsWith('/runs/9')) return { created_at: '2026-12-25T05:00:00Z', head_sha: 'current' }
  if (path.includes('/workflows/')) return { workflow_runs: runs.map(({ id, event = 'schedule', head_sha = 'current' }) => ({ id, event, head_sha })) }
  return { jobs: runs.find((run) => path.endsWith(`/runs/${run.id}/jobs`)).jobs }
}

test('only a real check that started after the request answers it', () => {
  const later = { id: 1, jobs: [check('success', '2026-12-25T05:00:01Z')] }
  assert.equal(answeredBy('9', world([later])), 1)
  const queued = { ...later, id: 7, head_sha: 'older' }
  assert.equal(answeredBy('9', world([queued])), null)
  assert.equal(answeredBy('9', world([queued, later])), 1)
  for (const other of [
    { id: 2, jobs: [check('success', '2026-12-25T04:59:59Z')] }, // read the state too early
    { id: 3, jobs: [check('skipped', '2026-12-25T05:10:00Z')] }, // stepped aside itself
    { id: 4, jobs: [check('failure', '2026-12-25T05:10:00Z')] },
    { id: 5, jobs: [{ name: 'test' }] },
    { id: 6, event: 'pull_request', jobs: [check('success', '2026-12-25T05:10:00Z')] },
    { id: 9, jobs: [check('success', '2026-12-25T05:10:00Z')] }, // itself
  ]) assert.equal(answeredBy('9', world([other])), null, `run ${other.id}`)
  assert.equal(answeredBy('9', world([{ id: 3, jobs: [check('skipped', '2026-12-25T05:10:00Z')] }, later])), 1)
  assert.equal(answeredBy('9', world([])), null)
  assert.throws(() => answeredBy('9', () => ({})), /request time/)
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
