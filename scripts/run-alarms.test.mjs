import test from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { judge, main, parseProduction, planLanded, planProduction, planWorkflow, PRODUCTION_TITLE, recorded, scheduleTitle, MIRROR_TITLE, planMirror } from './run-alarms.mjs'

const now = Date.parse('2026-12-30T12:00:00Z'), since = '2026-12-01T00:00:00Z'
const ago = (hours) => new Date(now - hours * 3600_000).toISOString()
const run = (hours, conclusion = 'success', displayTitle = 'x') => ({ createdAt: ago(hours), conclusion, displayTitle, url: `https://example.test/${hours}` })
const daily = { workflow: 'a.yml', cron: '1 1 * * *', max_gap_hours: 40, failures_before_alarm: 1 }
const often = { workflow: 'a.yml', cron: '*/5 * * * *', max_gap_hours: 24, failures_before_alarm: 2 }
const plan = (entries, runs, issue) => planWorkflow({ workflow: 'a.yml', entries, runs, issue, now, since })
const issueOf = (change, number = 7) => ({ number, title: change.title, body: change.body, author: { login: 'app/github-actions' } })

test('missing_run_raises_alarm', () => {
  assert.equal(plan([daily], [run(41)]).action, 'open')
  assert.equal(plan([daily], []).action, 'open')
  assert.equal(plan([daily], [run(39)]).action, 'none')
  // A new schedule has its full time from the day watching began.
  assert.equal(judge(daily, [], { now, since: ago(3) }).state, 'unseen')
  assert.equal(judge(daily, [run(100)], { now, since: ago(3) }).state, 'healthy')
})

test('cancelled_is_not_success', () => {
  for (const conclusion of ['cancelled', 'failure', 'timed_out', 'skipped', 'startup_failure', null]) {
    assert.equal(plan([daily], [run(1, conclusion), run(25)]).action, 'open', String(conclusion))
  }
})

test('a frequent schedule alarms on its second failure and clears only on a success', () => {
  assert.equal(plan([often], [run(1, 'failure'), run(5)]).action, 'none')
  const opened = plan([often], [run(1, 'failure'), run(5, 'cancelled'), run(9)])
  assert.equal(opened.action, 'open')
  const issue = issueOf(opened)
  assert.equal(plan([often], [run(1, 'failure'), run(5)], issue).action, 'update')
  assert.deepEqual(plan([often], [run(1)], issue).action, 'close')
})

test('one stale schedule in an otherwise green workflow raises the alarm, and all must recover', () => {
  const green = run(1, 'success', `Schedule ${often.cron}`)
  const opened = plan([often, daily], [green])
  assert.equal(opened.action, 'open')
  assert.deepEqual(Object.keys(recorded(issueOf(opened))), [daily.cron])
  const both = plan([often, daily], [run(1, 'failure', `Schedule ${daily.cron}`), run(2, 'failure', green.displayTitle), run(3, 'failure', green.displayTitle)], issueOf(opened))
  assert.equal(both.action, 'update')
  assert.equal(plan([often, daily], [green], { ...issueOf(both), title: opened.title }).action, 'update')
  assert.equal(plan([often, daily], [green, run(2, 'success', `Schedule ${daily.cron}`)], issueOf(both)).action, 'close')
})

test('an unchanged alarm is not written again', () => {
  const runs = [run(1, 'failure')]
  assert.equal(plan([daily], runs, issueOf(plan([daily], runs))).action, 'none')
})

const config = { since, schedules: [daily, { ...daily, workflow: 'b.yml' }] }
function github({ issues = [], runs = {} } = {}) {
  const calls = []
  const gh = (args) => {
    calls.push(args)
    if (args[0] === 'issue' && args[1] === 'list') return JSON.stringify(issues)
    if (args[0] === 'run') {
      const found = runs[args[args.indexOf('--workflow') + 1]]
      if (!found) throw new Error('unreadable')
      return JSON.stringify(found)
    }
    return ''
  }
  return { gh, writes: () => calls.filter((args) => args[0] === 'issue' && args[1] !== 'list') }
}
const quiet = { log() {}, now, config }

test('an unreadable workflow fails the watch and does not hide another one', () => {
  const g = github({ runs: { 'b.yml': [run(1, 'failure')] } })
  assert.equal(main(['schedules'], { ...quiet, gh: g.gh }), 1)
  assert.deepEqual(g.writes().map((args) => args[1]), ['create'])
  assert.ok(g.writes()[0].includes(scheduleTitle('b.yml')))
})

test('a history longer than one read is not judged', () => {
  const g = github({ runs: { 'a.yml': Array(1000).fill(run(1)), 'b.yml': [run(1)] } })
  assert.equal(main(['schedules'], { ...quiet, gh: g.gh }), 1)
  assert.equal(g.writes().length, 0)
})

test('the watcher can be watched by name, and an unknown name is refused', () => {
  const g = github({ runs: { 'b.yml': [] } })
  assert.equal(main(['schedules', 'b.yml'], { ...quiet, gh: g.gh }), 0)
  assert.equal(g.writes()[0][1], 'create')
  assert.throws(() => main(['schedules', 'gone.yml'], { ...quiet, gh: g.gh }), /not in the watch list/)
  assert.throws(() => main([], { ...quiet, gh: g.gh }), /usage/)
})

test('reopens_or_recreates_once, and never touches an issue somebody else opened', () => {
  const runs = { 'a.yml': [run(1, 'failure')], 'b.yml': [run(1)] }
  const stranger = { number: 3, title: scheduleTitle('a.yml'), body: '', author: { login: 'someone' } }
  const first = github({ runs, issues: [stranger] })
  main(['schedules'], { ...quiet, gh: first.gh })
  assert.deepEqual(first.writes().map((args) => args[1]), ['create'])
  const body = first.writes()[0].at(-1)
  const second = github({ runs, issues: [stranger, issueOf({ title: scheduleTitle('a.yml'), body })] })
  main(['schedules'], { ...quiet, gh: second.gh })
  assert.equal(second.writes().length, 0)
})

const sha = 'a'.repeat(40)
const apply = (versions, pr = '10') => `DB production apply ${sha} PR${pr} ${versions}`
const production = (title, conclusion, id, issue) => planProduction({ title, conclusion, run: id, issue })

test('the first failed production apply is recorded, whatever its result', () => {
  for (const conclusion of ['failure', 'timed_out', 'cancelled', 'startup_failure', 'action_required']) {
    const change = production(apply('20261226164908'), conclusion, 5)
    assert.equal(change.action, 'open')
    assert.equal(change.title, PRODUCTION_TITLE)
    assert.match(change.body, new RegExp(`20261226164908 from pull request 10: ${conclusion}`))
  }
  assert.equal(production(apply('20261226164908'), 'success', 5).action, 'none')
})

test('a retry that succeeds clears its own entry while another stays open', () => {
  const one = production(apply('20261226164908'), 'failure', 5)
  const two = production(apply('20261226164909', '11'), 'failure', 6, issueOf(one))
  assert.equal(two.action, 'update')
  const left = production(apply('20261226164908'), 'success', 7, issueOf(two))
  assert.equal(left.action, 'update')
  assert.deepEqual(Object.keys(recorded(issueOf(left))), ['20261226164909'])
  assert.equal(production(apply('20261226164909', '11'), 'success', 8, issueOf(left)).action, 'close')
})

test('an older run that finishes late neither clears nor repeats a newer failure', () => {
  const newer = issueOf(production(apply('20261226164908'), 'failure', 9))
  assert.equal(production(apply('20261226164908'), 'success', 5, newer).action, 'none')
  assert.equal(production(apply('20261226164908'), 'failure', 5, newer).action, 'none')
  const again = production(apply('20261226164908'), 'failure', 12, newer)
  assert.equal(recorded(issueOf(again))['20261226164908'].first, 9)
})

test('a change that landed although its run failed is cleared by the ledger, not by another run', () => {
  const one = issueOf(production(apply('20261226164908,20261226164909'), 'failure', 5))
  const rest = production(apply('20261226164909'), 'success', 6, one)
  assert.deepEqual(Object.keys(recorded(issueOf(rest))), ['20261226164908'])
  assert.equal(planLanded({ run: 7, issue: issueOf(rest) }).action, 'close')
  assert.equal(planLanded({ run: 7 }).action, 'none')
  assert.match(text('sync.yml'), /if: steps\.check\.outputs\.clean == 'true' && matrix\.target == 'production'\n[\s\S]{0,120}run-alarms\.mjs landed/)
})

test('a batch is recorded change by change, and an unreadable title is still reported', () => {
  assert.deepEqual(parseProduction(apply('20261226164908,20261226164909', '{"1":2}')).versions, ['20261226164908', '20261226164909'])
  assert.equal(production('DB production apply something else', 'failure', 1).action, 'open')
})

const root = new URL('../', import.meta.url)
const text = (name) => readFileSync(new URL(`.github/workflows/${name}`, root), 'utf8')

test('every_schedule_is_watched', () => {
  const listed = JSON.parse(readFileSync(new URL('config/scheduled-workflows.json', root), 'utf8'))
  const real = []
  for (const name of readdirSync(new URL('.github/workflows', root))) {
    const lines = text(name).split(/\r?\n/).filter((line) => !/^\s*#/.test(line))
    const crons = lines.map((line) => /^\s*-\s*cron:\s*(["'])(.*?)\1/.exec(line)?.[2])
    assert.equal(crons.filter(Boolean).length, lines.filter((line) => /\bcron:\s/.test(line)).length, `${name}: a schedule this test cannot read`)
    const own = crons.filter(Boolean)
    real.push(...own.map((cron) => `${name} ${cron}`))
    const watched = listed.schedules.filter((entry) => entry.workflow === name)
    if (watched.length > 1) assert.match(text(name), /^run-name: .*format\('Schedule \{0\}', github\.event\.schedule\)/m, `${name} must name its schedule in the run title`)
  }
  const names = [...listed.schedules, ...listed.exempt].map((entry) => `${entry.workflow} ${entry.cron}`)
  assert.deepEqual([...names].sort(), real.sort(), 'config/scheduled-workflows.json must list each schedule exactly once')
  for (const entry of listed.schedules) assert.ok(entry.max_gap_hours > 0 && entry.failures_before_alarm > 0, entry.workflow)
  for (const entry of listed.exempt) assert.ok(entry.reason?.length > 20, `${entry.workflow} needs a reason`)
})

test('another workflow watches the watcher, and the four-name listener is unchanged', () => {
  const sync = text('sync.yml')
  assert.match(sync, /watch-the-schedule-watch:\n {4}if: github\.event_name == 'schedule'\n/)
  assert.match(sync, /run-alarms\.mjs schedules repo-automation\.yml/)
  assert.match(text('repo-automation.yml'), /run-alarms\.mjs schedules\n/)
  assert.match(sync, /workflows: \[Tools Offline Tests, PR Guards, Shared Supabase Migrations, Merge Queue Gate\]/)
})

test('every production run reports its own end, because GitHub announces no run its own token started', () => {
  const lf = (name) => text(name).replace(/\r\n/g, '\n')
  const notify = lf('shared-supabase-migrations.yml').split('\n  notify-production-queue:\n')[1]
  const step = notify.split('- name: Report how this production run ended')[1].split('\n      - name:')[0]
  const reports = (target, mode, ref = '') => Function('always', 'startsWith', 'inputs', `return ${step.match(/if: (.*)/)[1]}`)(() => true, (a, b) => a.startsWith(b), { target, mode, migration_train_ref: ref })
  assert.equal(reports('production', 'apply'), true)
  assert.equal(reports('preview', 'apply'), false)
  assert.equal(reports('production', 'dry-run'), false)
  assert.equal(reports('production', 'apply', 'refs/db-index-maintenance-operations/x'), false)
  assert.match(step, /continue-on-error: true/)
  assert.match(step, /event_type=production-run-finished .*run_id\]=\$GITHUB_RUN_ID" .*conclusion\]=\$RUN_RESULT"/)
  // A job before the apply can fail and leave the apply skipped; that must not read as success.
  const result = notify.match(/RUN_RESULT: \$\{\{ (.*) \}\}/)[1].replaceAll('needs.*.result', 'results')
  const ended = (...results) => Function('contains', 'results', `return ${result}`)((list, item) => list.includes(item), results)
  assert.equal(ended('success', 'failure', 'skipped'), 'failure')
  assert.equal(ended('success', 'cancelled'), 'cancelled')
  assert.equal(ended('success', 'skipped'), 'success')

  const sync = lf('sync.yml')
  assert.match(sync, /repository_dispatch:\n {4}types: \[production-run-finished\]/)
  const alarm = sync.split('\n  production-apply-alarm:\n')[1].split(/\n  [a-z][\w-]*:\n/)[0]
  assert.match(alarm, /if: github\.event_name == 'repository_dispatch'/)
  assert.match(alarm, /actions: read/)
  assert.doesNotMatch(alarm, /workflow_run\./)
  assert.match(alarm, /run-alarms\.mjs production "\$CONCLUSION" "\$RUN_ID"/)
})

test('the alarm reads which change it was from the run itself', () => {
  const calls = []
  const gh = (args) => {
    calls.push(args)
    if (args[0] === 'run') return JSON.stringify({ displayTitle: apply('20261226200600', '8540') })
    return args[1] === 'list' ? '[]' : ''
  }
  main(['production', 'failure', '5'], { ...quiet, gh })
  assert.deepEqual(calls[1].slice(0, 3), ['run', 'view', '5'])
  assert.equal(calls.at(-1)[1], 'create')
  assert.match(calls.at(-1).at(-1), /20261226200600 from pull request 8540: failure/)
  assert.throws(() => main(['production', 'failure', '../x'], { ...quiet, gh }), /usage/)
  assert.throws(() => main(['production', '', '5'], { ...quiet, gh }), /usage/)
})

test('the daily drift run reads both databases, each in its own group', () => {
  const sync = text('sync.yml')
  assert.match(sync, /github\.event_name == 'schedule' && '\["production","preview"\]'/)
  assert.match(sync, /group: migration-ledger-drift-\$\{\{ matrix\.target \}\}-\$\{\{ github\.event_name \}\}-/)
  assert.match(sync, /fail-fast: false/)
})

test('a failed copy is reported by application and cleared only by that application', () => {
  const job = (target, conclusion) => ({ name: `sync (${target})`, conclusion })
  const issueFrom = (change) => ({ number: 7, body: change.body })
  const opened = planMirror({ run: 10, jobs: [{ name: 'notify-designflow', conclusion: 'success' }, job('o/a', 'failure'), job('o/b', 'success'), job('o/c', 'timed_out')] })
  assert.equal(opened.action, 'open')
  assert.equal(opened.title, MIRROR_TITLE)
  assert.match(opened.body, /- o\/a: first failed/)
  assert.doesNotMatch(opened.body, /- o\/b/)
  // A cancelled copy says nothing, and another application's success does not clear this one.
  const still = planMirror({ run: 11, issue: issueFrom(opened), jobs: [job('o/a', 'cancelled'), job('o/b', 'success'), job('o/c', 'success')] })
  assert.equal(still.action, 'update')
  assert.doesNotMatch(still.body, /- o\/c/)
  assert.equal(planMirror({ run: 9, issue: issueFrom(still), jobs: [job('o/a', 'success')] }).action, 'none')
  assert.equal(planMirror({ run: 12, issue: issueFrom(still), jobs: [job('o/a', 'success')] }).action, 'close')
  assert.equal(planMirror({ run: 12, jobs: [job('o/a', 'success')] }).action, 'none')
  assert.throws(() => planMirror({ run: 12, jobs: [{ name: 'notify-designflow', conclusion: 'success' }] }), /lists no copy jobs/)
})

test('the copy alarm runs after every copy, also a failed one, and never at the same time as itself', () => {
  const text = readFileSync(new URL('../.github/workflows/sync.yml', import.meta.url), 'utf8').replace(/\r\n/g, '\n')
  const block = text.split('\n  mirror-alarm:\n')[1].split(/\n  [a-z][\w-]*:\n/)[0]
  assert.match(block, /needs: sync\n    if: always\(\) && needs\.sync\.result != 'skipped'\n/)
  assert.match(block, /cancel-in-progress: false/)
  assert.match(block, /run-alarms\.mjs mirror "\$RUN_ID"/)
})
