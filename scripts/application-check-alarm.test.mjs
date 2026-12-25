import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { TITLE, apply, main, plan } from './application-check-alarm.mjs'

const report = (failures = {}, over = {}) => ({ applied: ['20261226165200'], not_applied: [], passed: !Object.values(failures).flat().length,
  applications: Object.fromEntries(['PopPIM', 'PopDAM', 'PopCRM', 'DesignFlow'].map((app) => [app, { failures: failures[app] ?? [], known: [] }])), ...over })
const url = 'https://example.invalid/run'
const opened = (failures, run = 10) => ({ number: 7, title: TITLE, author: { login: 'app/github-actions' }, body: plan({ report: report(failures), run, url }).body })

test('a pass with no issue does nothing; a failure opens one that names everything needed', () => {
  assert.equal(plan({ report: report(), run: 1, url }).action, 'none')
  const step = plan({ report: report({ PopDAM: ['table assets'] }, { not_applied: ['20261226165300'] }), run: 1, url, lastGood: 'https://example.invalid/good' })
  assert.equal(step.action, 'open')
  for (const text of ['PopDAM: table assets', '20261226165200', '20261226165300', 'https://example.invalid/good', url]) assert.ok(step.body.includes(text), text)
})

test('a repeat updates the same issue', () => {
  const step = plan({ report: report({ PopCRM: ['page'] }), issue: opened({ PopDAM: ['table assets'] }), run: 11, url })
  assert.deepEqual([step.action, step.number], ['update', 7])
  assert.ok(step.body.includes('PopCRM: page') && !step.body.includes('PopDAM: table assets'))
})

test('an older result changes nothing', () => {
  const issue = opened({ PopDAM: ['table assets'] })
  for (const run of [9, 10]) for (const failures of [{}, { PopCRM: ['page'] }]) assert.equal(plan({ report: report(failures), issue, run, url }).action, 'none')
})

test('only a newer pass of the same application closes it', () => {
  const issue = opened({ PopDAM: ['table assets'] }), partial = report()
  delete partial.applications.PopDAM
  assert.equal(plan({ report: partial, issue, run: 11, url }).action, 'none')
  assert.equal(plan({ report: report(), issue, run: 11, url }).action, 'close')
})

test('an application that could not be read keeps its earlier failure', () => {
  const step = plan({ report: report({ PopDAM: ['database check'] }), issue: opened({ PopDAM: ['table assets'], PopCRM: ['page'] }), run: 11, url })
  assert.ok(step.body.includes('PopDAM: table assets') && step.body.includes('PopDAM: database check') && !step.body.includes('PopCRM: page'))
})

test('no report, or answers that were not steady, is a failure and never closes an issue', () => {
  assert.equal(plan({ report: null, run: 1, url }).action, 'open')
  assert.equal(plan({ report: report({}, { passed: false }), run: 1, url }).action, 'open')
  const step = plan({ report: null, issue: opened({ PopDAM: ['table assets'] }), run: 11, url })
  assert.equal(step.action, 'update')
  assert.ok(step.body.includes('PopDAM: table assets'))
  const next = plan({ report: report(), issue: { number: 7, body: step.body }, run: 12, url })
  assert.equal(next.action, 'close')
})

test('someone else\'s issue with the same title is not used', () => {
  const calls = []
  const gh = (args) => { calls.push(args); return args[1] === 'list' ? JSON.stringify(args[0] === 'issue' ? [{ ...opened({}), author: { login: 'visitor' } }] : []) : '' }
  main(['x'], { env: { GITHUB_RUN_ID: '12' }, gh, read: () => JSON.stringify(report({ PopDAM: ['page'] })) })
  assert.deepEqual(calls.at(-1).slice(0, 2), ['issue', 'create'])
  assert.equal(apply({ action: 'none' }, () => assert.fail('must not write')), 'none')
})

const workflow = (name) => readFileSync(new URL(`../.github/workflows/${name}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n')

test('checks_partial_apply: every attempted production apply asks for the check, whatever its result', () => {
  const notify = workflow('shared-supabase-migrations.yml').split('\n  notify-production-queue:\n')[1]
  assert.match(notify, /if: always\(\) && github\.event_name == 'workflow_dispatch'/)
  const step = notify.split('- name: Ask for the application check')[1].split('\n      - name:')[0]
  const condition = step.match(/if: (.*)/)[1]
  const asks = (result, target = 'production', mode = 'apply') => Function('always', 'inputs', 'env', `return ${condition.replaceAll("== ", "=== ").replaceAll("!= ", "!== ")}`)(() => true, { target, mode }, { PRODUCTION_APPLY_RESULT: result })
  for (const result of ['success', 'failure', 'cancelled']) assert.equal(asks(result), true, result)
  assert.equal(asks('skipped'), false)
  assert.equal(asks('success', 'preview'), false)
  assert.equal(asks('success', 'production', 'dry-run'), false)
  assert.match(notify, /PRODUCTION_APPLY_RESULT: \$\{\{ needs\.production-apply\.result \}\}/)
  assert.match(step, /VERSIONS: \$\{\{ inputs\.production_allowlist \}\}/)
  assert.match(step, /event_type=production-applied/)
  assert.match(step, /continue-on-error: true/)
})

test('the check runs from main, read-only on the repository, and always reaches the alarm', () => {
  const text = workflow('application-check.yml')
  assert.match(text, /types: \[production-applied\]/)
  assert.match(text, /environment: production/)
  assert.match(text, /timeout-minutes: 10\n/)
  assert.match(text, /if: always\(\)\n {8}env:\n {10}GH_TOKEN/)
  assert.doesNotMatch(text, /contents: write|run:.*\$\{\{ (inputs|github\.event)/)
})
