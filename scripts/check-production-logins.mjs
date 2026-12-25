#!/usr/bin/env node
// Production logins stay with code from main (#8181). In every workflow:
//   1. a job that names a production login declares an environment, because the
//      environments accept only main;
//   2. no secret is passed as a command argument, where a process list shows it;
//   3. no free-text input is placed inside a script, where it could alter it;
//   4. a job that holds a login and checks out a requested commit proves that the
//      commit is on main in the very next step, before any of its files run.
//
// Run: node scripts/check-production-logins.mjs [workflows directory]
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const PRODUCTION_ONLY = ['SUPABASE_DB_PASSWORD_PRODUCTION', 'SUPABASE_DB_URL_PRODUCTION', 'DESIGNFLOW_HTS_EVALUATION_PASSWORD_PRODUCTION',
  'MONITOR_AI_ROUTING_PASSWORD_PRODUCTION', 'AI_DEVOPS_PROVIDER_REPORTER_PASSWORD_PRODUCTION']
// One account-wide token reaches production as well as preview and the sandbox.
const ANY_ENVIRONMENT = ['SUPABASE_ACCESS_TOKEN']
const ENVIRONMENTS = ['production', 'preview', 'designflow-sandbox']

/** Comments and blank lines become empty, so line numbers stay true. */
const stripped = (text) => text.split(/\r?\n/).map((line) => (/^\s*#/.test(line) ? '' : line))

export function jobsOf(text) {
  const lines = stripped(text)
  const start = lines.findIndex((line) => /^jobs:\s*$/.test(line))
  if (start < 0) return { head: lines.join('\n'), jobs: [] }
  const jobs = []
  for (let index = start + 1; index < lines.length; index += 1) {
    if (/^\S/.test(lines[index])) break
    const found = lines[index].match(/^ {2}["']?([\w-]+)["']?:\s*(?:#.*)?$/)
    if (found) jobs.push({ name: found[1], lines: [] })
    else if (jobs.length > 0) jobs.at(-1).lines.push(lines[index])
  }
  return { head: lines.slice(0, start).join('\n'), jobs }
}

export function loginProblems(text) {
  const problems = []
  const names = (block) => [...PRODUCTION_ONLY, ...ANY_ENVIRONMENT].filter((name) => new RegExp(`secrets\\s*(?:\\.\\s*|\\[\\s*["'])${name}\\b`, 'i').test(block))
  const { head, jobs } = jobsOf(text)
  if (names(head).length > 0) problems.push(`${names(head).join(', ')} is given to every job of the workflow`)
  for (const job of jobs) {
    const block = job.lines.join('\n')
    if (/toJSON\(\s*secrets\s*\)|secrets\s*\[\s*(?!["'])/i.test(block)) problems.push(`${job.name}: secrets are read as a whole or by a computed name`)
    const used = names(block)
    if (used.length === 0) continue
    const declared = block.match(/^ {4}environment:\s*(.+?)\s*$/m)?.[1] ?? ''
    // An expression counts only in the one form whose every outcome is a literal.
    const choice = declared.match(/^\$\{\{\s*[\w.]+\s*==\s*'[^']*'\s*&&\s*'([^']+)'\s*\|\|\s*'([^']+)'\s*\}\}$/)
    const values = choice ? [choice[1], choice[2]] : [declared.replace(/["']/g, '')]
    const protectedNames = values.filter((value) => ENVIRONMENTS.includes(value))
    if (protectedNames.length !== values.length) problems.push(`${job.name}: uses ${used.join(', ')} without a protected environment`)
    else if (used.some((name) => PRODUCTION_ONLY.includes(name)) && !protectedNames.includes('production')) problems.push(`${job.name}: uses a production login outside the production environment`)
    const steps = block.split(/^(?= {6}- )/m)
    steps.forEach((step, index) => {
      if (!/uses:\s*actions\/checkout@/.test(step) || !/\bref:.*\binputs\./.test(step)) return
      const next = steps[index + 1] ?? ''
      // Main's files are put on disk first: a later step that runs whatever happened
      // (`if: always()`) then runs main's code, not the refused commit's.
      const command = ['asked="$(git rev-parse HEAD)"',
        'git checkout -qf --detach refs/remotes/origin/main', 'git fetch --no-tags origin refs/heads/main',
        'git merge-base --is-ancestor "$asked" FETCH_HEAD || {'].join('\n          ')
      if (!/^ {6}- name: Refuse a commit that is not on main\n/.test(next) || !next.includes(command) || !/exit 1; \}\n {10}git checkout -qf --detach "\$asked"\s*$/.test(next) || !/fetch-depth: 0\b/.test(step)) {
        problems.push(`${job.name}: checks out a requested commit without first refusing one that is not on main`)
      }
    })
  }
  return problems
}

/** Every `run:` script, as `{ line, text }` rows. */
export function runLines(text) {
  const rows = []
  let inside = -1
  text.split(/\r?\n/).forEach((line, index) => {
    const indent = line.match(/^\s*/)[0].length
    if (inside >= 0 && line.trim() !== '' && indent <= inside) inside = -1
    if (inside >= 0) { rows.push({ line: index + 1, text: line }); return }
    const found = line.match(/^(\s*(?:-\s+)?)run:\s*(.*)$/)
    if (!found) return
    if (/^[|>][+-]?\d*\s*$/.test(found[2])) inside = found[1].length
    else rows.push({ line: index + 1, text: found[2] })
  })
  return rows
}

export function scriptProblems(text) {
  const problems = []
  for (const row of runLines(text)) {
    if (/^\s*#/.test(row.text)) continue
    if (/\$\{\{[^}]*\bsecrets\b/.test(row.text)) problems.push(`line ${row.line}: a secret is written into a script`)
    if (/\$\{\{[^}]*(?:\binputs\b|github\.head_ref|github\.event\.\S*(?:title|body|ref|message|label\.name)\b)/.test(row.text)) problems.push(`line ${row.line}: free text is placed inside a script; pass it through env`)
    if (/(?:^|\s)(?:--token|--password|--db-url|-p)(?:=|\s+)["']?\$\{?\w*(?:TOKEN|PASSWORD|DATABASE_URL|DB_URL|SECRET|KEY)/i.test(row.text)) problems.push(`line ${row.line}: a secret is passed as a command argument`)
    if (/\bpsql\s+["']?\$\{?\w*(?:DATABASE_URL|DB_URL)/i.test(row.text)) problems.push(`line ${row.line}: a database address is passed as a command argument`)
  }
  return problems
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const root = process.argv[2] ?? '.github/workflows'
  const files = fs.readdirSync(root).filter((name) => /\.ya?ml$/.test(name))
  if (files.length === 0) { console.error('check-production-logins: no workflow files found; refusing a vacuous pass'); process.exit(1) }
  const problems = files.flatMap((name) => {
    const text = fs.readFileSync(path.join(root, name), 'utf8')
    return [...loginProblems(text), ...scriptProblems(text)].map((problem) => `${name}: ${problem}`)
  })
  for (const problem of problems) console.error(`::error::${problem}`)
  if (problems.length > 0) process.exit(1)
  console.log(`OK: production logins are limited to protected environments in ${files.length} workflows.`)
}
