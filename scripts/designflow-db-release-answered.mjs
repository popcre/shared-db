#!/usr/bin/env node
// Every request for a readiness check waits its turn (#8183), and each check reads
// everything as it is at that moment. So a check that STARTED after this run was
// requested has already answered it, and this run has nothing left to do. A waiting
// run keeps the code and policy of its own commit, so only the same commit counts.
//
//   designflow-db-release-answered.mjs <this run id>   writes answered=true|false
import { appendFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { runGitHubCommand } from './lib/github-transport.mjs'

export const CHECK_STEP = 'Observe exact releases and reuse qualified canonical promotion'
// Runs that stepped aside also count as finished; look past this many of them.
const LOOK_BACK = 20

/** The finished run that answered this one, or null. `read` takes an API path. */
export function answeredBy(runId, read) {
  const base = `repos/${process.env.GITHUB_REPOSITORY ?? 'popcre/shared-db'}/actions`
  const own = read(`${base}/runs/${runId}`)
  // The start of this attempt: a retry asks again.
  const requested = Date.parse(own.run_started_at)
  if (!Number.isFinite(requested) || !own.head_sha) throw new Error('this run has no request time or commit')
  const { workflow_runs: runs } = read(`${base}/workflows/designflow-db-release.yml/runs?head_sha=${own.head_sha}&status=success&per_page=${LOOK_BACK}`)
  for (const run of runs) {
    if (run.id === Number(runId) || run.head_sha !== own.head_sha || run.event === 'pull_request') continue
    for (const job of read(`${base}/runs/${run.id}/jobs`).jobs) {
      // A run that stepped aside skipped this step, so it can never answer for another.
      const step = job.steps?.find((entry) => entry.name === CHECK_STEP)
      if (step?.conclusion === 'success' && Date.parse(step.started_at) > requested) return run.id
    }
  }
  return null
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let run = null
  try {
    run = answeredBy(process.argv[2], (path) => JSON.parse(runGitHubCommand(['api', path])))
  } catch (error) {
    // Not knowing is no reason to skip the check.
    console.log(`Could not tell, so this run checks for itself: ${error.message}`)
  }
  if (run) console.log(`Run ${run} started its check after this one was requested and succeeded. Nothing left to do.`)
  appendFileSync(process.env.GITHUB_OUTPUT, `answered=${run !== null}\n`)
}
