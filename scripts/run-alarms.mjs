#!/usr/bin/env node
// Three alarms that open, update and close their own issues (#8189, #8190).
//   schedules [workflow.yml ...]  a scheduled job that fails, or silently stops starting
//   production <title> <conclusion> <run id>  the first failed production apply
//   landed <run id>  every merged change was found in production
//   mirror <run id>  an application that did not get its copy of this repository
// Neither starts, repeats or undoes a run.
//
// Exit 0 = every alarm is up to date, including one that was just raised.
// Exit 1 = something could not be read, so nothing may be concluded from it.
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { runGitHubCommand } from './lib/github-transport.mjs'

const REPOSITORY = 'popcre/shared-db'
const BOT = 'app/github-actions'
const STATE = /<!-- run-alarm: (\{[^\n]*\}) -->/
const HOUR = 3600_000
const LIMIT = 1000
export const PRODUCTION_TITLE = 'A database change failed to reach production'
export const MIRROR_TITLE = 'An application did not get its shared-db copy'
export const scheduleTitle = (workflow) => `Scheduled job needs attention: ${workflow}`

export function recorded(issue) {
  try { return JSON.parse(STATE.exec(issue?.body ?? '')?.[1]) } catch { return {} }
}

const page = (lines, state) => [...lines, '', '```db-work-scope', 'work_type: repo-maintenance', 'route: repo-maintenance', '```', '',
  'Posted by the shared-db run alarms', '', `<!-- run-alarm: ${JSON.stringify(state)} -->`].join('\n')

/** The issue change that makes `issue` say `state`; no entries means recovered. */
function step(title, issue, state, lines, recovery) {
  if (!Object.keys(state).length) return issue ? { action: 'close', number: issue.number, body: recovery } : { action: 'none' }
  const body = page(lines, state)
  if (!issue) return { action: 'open', title, body }
  return JSON.stringify(recorded(issue)) === JSON.stringify(state) ? { action: 'none' } : { action: 'update', number: issue.number, body }
}

/** One schedule's condition. `runs` are its own finished runs, newest first. */
export function judge(entry, runs, { now, since }) {
  const wins = runs.findIndex((run) => run.conclusion === 'success')
  const failures = wins < 0 ? runs.length : wins
  const newest = Math.max(Date.parse(since), runs[0] ? Date.parse(runs[0].createdAt) : 0)
  if (now - newest > entry.max_gap_hours * HOUR) {
    return { state: 'broken', why: runs[0] ? `has not run since ${runs[0].createdAt}` : `has not run since watching began (${since})` }
  }
  if (!runs.length) return { state: 'unseen', why: 'has not run yet' }
  if (failures === 0) return { state: 'healthy' }
  const why = `has not succeeded in its last ${failures} run(s); newest: ${runs[0].conclusion}`
  return { state: failures >= entry.failures_before_alarm ? 'broken' : 'recovering', why, url: runs[0].url }
}

export function planWorkflow({ workflow, entries, runs, issue, now, since }) {
  const before = recorded(issue), state = {}, lines = [`The scheduled workflow \`${workflow}\` has a schedule that stopped working.`, '']
  for (const entry of entries) {
    // A workflow with several schedules names the schedule in the run's title.
    const own = entries.length > 1 ? runs.filter((run) => run.displayTitle === `Schedule ${entry.cron}`) : runs
    const found = judge(entry, own, { now, since })
    // Only a success clears an alarm; one failure below the limit does not raise it.
    if (found.state === 'healthy' || (found.state !== 'broken' && !(entry.cron in before))) continue
    state[entry.cron] = found.why
    lines.push(`- \`${entry.cron}\` ${entry.job ? `(${entry.job}) ` : ''}${found.why}${found.url ? ` ([run](${found.url}))` : ''}`)
  }
  lines.push('', 'Repair the job, or retire it and remove it from `config/scheduled-workflows.json`. This issue closes by itself once every schedule named here has succeeded again.')
  return step(scheduleTitle(workflow), issue, state, lines, 'Every schedule of this workflow has succeeded again.')
}

export function parseProduction(title) {
  const match = /^DB production apply [0-9a-f]{40} PR(.*?) (\d{14}(?:[\s,]+\d{14})*)$/.exec(title)
  return match ? { source: match[1], versions: match[2].split(/[\s,]+/) } : null
}

export function planProduction({ title, conclusion, run, issue }) {
  const parsed = parseProduction(title)
  // A title nobody can read still counts: it is reported under its own name.
  const keys = parsed?.versions ?? [title]
  const state = { ...recorded(issue) }
  for (const key of keys) {
    // An older run that finishes late says nothing about now.
    if (state[key] && run < state[key].last) continue
    if (conclusion === 'success') delete state[key]
    else state[key] = { source: parsed?.source ?? '', first: state[key]?.first ?? run, last: run, result: conclusion }
  }
  const link = (id) => `[run ${id}](https://github.com/${REPOSITORY}/actions/runs/${id})`
  const lines = ['A merged database change did not reach production. The automatic retries continue; this only reports it.', '',
    ...Object.entries(state).map(([key, row]) => `- ${key}${row.source ? ` from pull request ${row.source}` : ''}: ${row.result}, first in ${link(row.first)}, last in ${link(row.last)}`), '',
    'This issue closes by itself when every change named here is in production.']
  return step(PRODUCTION_TITLE, issue, state, lines, `Every change named here is now in production: ${link(run)}`)
}

/** `jobs` are one sync run's jobs; only a finished copy says anything about its application. */
export function planMirror({ jobs, run, issue }) {
  const state = { ...recorded(issue) }
  let seen = 0
  for (const job of jobs) {
    const target = /^sync \(([\w.-]+\/[\w.-]+)\)$/.exec(job.name)?.[1]
    if (!target) continue
    seen += 1
    if (!['success', 'failure', 'timed_out'].includes(job.conclusion) || (state[target] && run < state[target].last)) continue
    if (job.conclusion === 'success') delete state[target]
    else state[target] = { first: state[target]?.first ?? run, last: run }
  }
  if (!seen) throw new Error(`run ${run} lists no copy jobs`)
  const link = (id) => `[run ${id}](https://github.com/${REPOSITORY}/actions/runs/${id})`
  const lines = ['These applications still hold an older copy of this repository. The next merge tries again.', '',
    ...Object.entries(state).map(([target, row]) => `- ${target}: first failed in ${link(row.first)}, last in ${link(row.last)}`), '',
    'This issue closes by itself when every application named here has the newest copy.']
  return step(MIRROR_TITLE, issue, state, lines, `Every application named here has the newest copy: ${link(run)}`)
}

/** The ledger holds every merged change, so the alarm has nothing left to report (#8344). */
export function planLanded({ run, issue }) {
  return step(PRODUCTION_TITLE, issue, {}, [], `Every merged change was found in production: [run ${run}](https://github.com/${REPOSITORY}/actions/runs/${run})`)
}

export function apply(change, gh) {
  const at = ['--repo', REPOSITORY]
  if (change.action === 'open') gh(['issue', 'create', ...at, '--title', change.title, '--label', 'now', '--body', change.body])
  else if (change.action === 'update') gh(['issue', 'edit', String(change.number), ...at, '--body', change.body])
  else if (change.action === 'close') gh(['issue', 'close', String(change.number), ...at, '--comment', change.body])
  return change.action
}

const USAGE = 'usage: run-alarms.mjs schedules [workflow.yml ...] | production <title> <conclusion> <run id> | landed <run id> | mirror <run id>'

function productionRun([title, reported, run], gh) {
  if (!title || !reported || !/^\d+$/.test(run ?? '')) throw new Error(USAGE)
  // The dispatch comes from the closing job, before GitHub finalizes the run.
  for (let attempt = 0; attempt <= 24; attempt++) {
    const result = JSON.parse(gh(['api', `repos/${REPOSITORY}/actions/runs/${run}`]))
    if (String(result.id) !== run || result.path !== '.github/workflows/shared-supabase-migrations.yml' ||
        result.head_branch !== 'main' || result.event !== 'workflow_dispatch' ||
        result.display_title !== title || !title.startsWith('DB production apply ')) {
      throw new Error(`Run ${run} is not the expected production apply on main`)
    }
    if (result.status === 'completed' && result.conclusion) {
      return { title, conclusion: result.conclusion, run: result.id }
    }
    if (attempt < 24) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5000)
  }
  throw new Error(`Run ${run} has no final result`)
}

export function main([mode, ...rest], { gh = (args) => runGitHubCommand(args), now = Date.now(), log = console.log, config } = {}) {
  if (!['schedules', 'production', 'landed', 'mirror'].includes(mode)) throw new Error(USAGE)
  const production = mode === 'production' && productionRun(rest, gh)
  // A plain list, not a search: a search can answer from before the last alarm.
  const open = JSON.parse(gh(['issue', 'list', '--repo', REPOSITORY, '--state', 'open', '--limit', '2000', '--json', 'number,title,body,author']))
  // Anyone may open an issue with the same title; only our own is ours to change.
  const mine = (title) => open.find((row) => row.title === title && row.author?.login === BOT)
  if (mode === 'mirror') {
    const [run] = rest
    if (!/^\d+$/.test(run ?? '')) throw new Error(USAGE)
    const { jobs } = JSON.parse(gh(['run', 'view', run, '--repo', REPOSITORY, '--json', 'jobs']))
    log(`Copy alarm: ${apply(planMirror({ jobs, run: Number(run), issue: mine(MIRROR_TITLE) }), gh)}`)
    return 0
  }
  if (mode === 'landed') {
    const [run] = rest
    if (!/^\d+$/.test(run ?? '')) throw new Error(USAGE)
    log(`Production alarm: ${apply(planLanded({ run, issue: mine(PRODUCTION_TITLE) }), gh)}`)
    return 0
  }
  if (mode === 'production') {
    log(`Production alarm: ${apply(planProduction({ ...production, issue: mine(PRODUCTION_TITLE) }), gh)}`)
    return 0
  }
  const { since, schedules } = config ?? JSON.parse(readFileSync(new URL('../config/scheduled-workflows.json', import.meta.url), 'utf8'))
  const names = [...new Set(schedules.map((entry) => entry.workflow))].filter((name) => !rest.length || rest.includes(name))
  if (!names.length || (rest.length && names.length !== rest.length)) throw new Error(`not in the watch list: ${rest.join(', ')}`)
  let unread = 0
  for (const workflow of names) {
    try {
      const entries = schedules.filter((entry) => entry.workflow === workflow)
      const runs = JSON.parse(gh(['run', 'list', '--repo', REPOSITORY, '--workflow', workflow, '--branch', 'main', '--event', 'schedule', '--status', 'completed', '--limit', String(LIMIT), '--json', 'createdAt,conclusion,displayTitle,url']))
      const reach = Math.max(...entries.map((entry) => entry.max_gap_hours)) * HOUR
      if (runs.length === LIMIT && now - Date.parse(runs.at(-1).createdAt) < reach) throw new Error('its run history is longer than one read')
      log(`${workflow}: ${apply(planWorkflow({ workflow, entries, runs, issue: mine(scheduleTitle(workflow)), now, since }), gh)}`)
    } catch (error) {
      unread += 1
      console.error(`::error::${workflow} could not be judged: ${error.message}`)
    }
  }
  return unread ? 1 : 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) process.exitCode = main(process.argv.slice(2))
