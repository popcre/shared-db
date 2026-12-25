#!/usr/bin/env node
// One issue for "an application stopped working after a database change" (#8184).
// It opens or updates on failure and closes only when a newer check completes and
// every check named in the issue is clean. It never undoes anything.
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { runGitHubCommand } from './lib/github-transport.mjs'

export const TITLE = 'Application check failed after a production database change'
const STATE = /<!-- application-check: (\{[^\n]*\}) -->/
const REPOSITORY = 'popcre/shared-db'
const BOT = 'app/github-actions'
// When these fail, the application's other checks were not made.
const UNREAD = ['database check', 'running version']

export function recorded(issue) {
  try {
    const state = JSON.parse(STATE.exec(issue?.body ?? '')?.[1])
    return Array.isArray(state.failures) && Number.isFinite(state.run) ? state : null
  } catch { return null }
}

const rows = (report) => Object.entries(report?.applications ?? {})
export const failuresOf = (report) => rows(report).flatMap(([app, row]) => row.failures.map((check) => `${app}: ${check}`)).sort()

/** `report` is null when the check could not judge anything. */
export function plan({ report, issue, run, url, lastGood }) {
  const before = recorded(issue)
  // An older run that finishes late says nothing about now.
  if (before && run <= before.run) return { action: 'none', reason: 'a newer check already reported' }
  const now = report ? failuresOf(report) : ['Every application: the check itself could not finish']
  if (!now.length && report && !report.passed) now.push('Every application: answers were not steady')
  if (!now.length) {
    if (!issue) return { action: 'none', reason: 'every application passed' }
    const missing = before?.failures.filter((failure) => {
      const app = failure.split(': ')[0]
      return app !== 'Every application' && !report.applications[app]
    }) ?? []
    if (missing.length) return { action: 'none', reason: `not checked this time: ${missing.join(', ')}` }
    return { action: 'close', number: issue.number, body: `A newer check passed everything that had failed: ${url}` }
  }
  // An application whose code or database could not be read keeps its old failures.
  const unread = (app) => !report || !report.applications[app] || report.applications[app].failures.some((check) => UNREAD.includes(check))
  const kept = (before?.failures ?? []).filter((failure) => {
    const app = failure.split(': ')[0]
    return app !== 'Every application' && unread(app)
  })
  const failures = [...new Set([...now, ...kept])].sort()
  const state = JSON.stringify({ run, failures })
  const body = [
    'After a production database change, an application did not pass its check. Nothing was undone.', '',
    ...failures.map((failure) => `- ${failure}`), '',
    `Migrations applied: ${report?.applied.join(', ') || 'none confirmed'}`,
    `Named but not applied: ${report?.not_applied.join(', ') || 'none'}`,
    `Last check that passed: ${lastGood || 'none yet'}`,
    `This check: ${url}`, '',
    'Fix forward with a new migration or an application change, then start the workflow "Application check" again with the same versions. This issue closes by itself when they pass.',
    '', '```db-work-scope', 'work_type: repo-maintenance', 'route: repo-maintenance', '```', '',
    'Posted by the Application check workflow', '', `<!-- application-check: ${state} -->`,
  ].join('\n')
  return issue ? { action: 'update', number: issue.number, body } : { action: 'open', body }
}

export function apply(step, gh) {
  const at = ['--repo', REPOSITORY]
  if (step.action === 'open') gh(['issue', 'create', ...at, '--title', TITLE, '--label', 'now', '--body', step.body])
  else if (step.action === 'update') gh(['issue', 'edit', String(step.number), ...at, '--body', step.body])
  else if (step.action === 'close') gh(['issue', 'close', String(step.number), ...at, '--comment', step.body])
  return step.action
}

export function main([file], { env = process.env, gh = (args) => runGitHubCommand(args), read = readFileSync } = {}) {
  let report = null
  try { report = JSON.parse(read(file, 'utf8')) } catch { /* the check left no report: reported as unfinished */ }
  const issues = JSON.parse(gh(['issue', 'list', '--repo', REPOSITORY, '--state', 'open', '--search', `in:title "${TITLE}"`, '--limit', '30', '--json', 'number,title,body,author']))
  // Only this workflow's own issue: anyone may open one with the same title.
  const issue = issues.find((row) => row.title === TITLE && row.author?.login === BOT)
  const good = JSON.parse(gh(['run', 'list', '--repo', REPOSITORY, '--workflow', 'application-check.yml', '--branch', 'main', '--status', 'success', '--limit', '1', '--json', 'url']))
  const step = plan({ report, issue, run: Number(env.GITHUB_RUN_ID), lastGood: good[0]?.url,
    url: `https://github.com/${REPOSITORY}/actions/runs/${env.GITHUB_RUN_ID}` })
  apply(step, gh)
  return step
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const step = main(process.argv.slice(2))
  console.log(`Alarm: ${step.action}${step.reason ? ` (${step.reason})` : ''}`)
}
