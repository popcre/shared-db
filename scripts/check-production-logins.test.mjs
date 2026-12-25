import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import fs, { readFileSync, readdirSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { loginProblems, scriptProblems, jobsOf } from './check-production-logins.mjs'

const root = new URL('../.github/workflows/', import.meta.url)
const files = readdirSync(root).filter((name) => /\.ya?ml$/.test(name))
const read = (name) => readFileSync(new URL(name, root), 'utf8')
const job = (body, name = 'x') => `on: push\njobs:\n  ${name}:\n    runs-on: ubuntu-latest\n${body}`
const token = '    steps:\n      - run: true\n        env:\n          A: ${{ secrets.SUPABASE_ACCESS_TOKEN }}\n'

test('production_secret_requires_environment', () => {
  for (const name of files) assert.deepEqual(loginProblems(read(name)), [], name)
  assert.match(loginProblems(job(token)).join(), /without a protected environment/)
  assert.match(loginProblems(job(`    environment: anything\n${token}`)).join(), /without a protected environment/)
  assert.deepEqual(loginProblems(job(`    environment: preview\n${token}`)), [])
  const choice = (a, b) => loginProblems(job(`    environment: \${{ inputs.target == 'production' && '${a}' || '${b}' }}\n${token}`))
  assert.deepEqual(choice('production', 'preview'), [])
  for (const pair of [['production', 'open'], ['open', 'preview']]) assert.match(choice(...pair).join(), /without a protected environment/)
  assert.match(loginProblems(job(`    environment: \${{ inputs.name || 'production' }}\n${token}`)).join(), /without a protected environment/)
  const address = token.replace('SUPABASE_ACCESS_TOKEN', 'SUPABASE_DB_URL_PRODUCTION')
  assert.match(loginProblems(job(`    environment: preview\n${address}`)).join(), /outside the production environment/)
  assert.deepEqual(loginProblems(job(`    environment: production\n${address}`)), [])
  assert.match(loginProblems(job(`    #environment: production\n${address}`)).join(), /without a protected environment/)
  assert.match(loginProblems(job(address.replace('secrets.SUPABASE_DB_URL_PRODUCTION', "secrets['SUPABASE_DB_URL_PRODUCTION']"))).join(), /without/)
  assert.match(loginProblems(`env:\n  A: \${{ secrets.SUPABASE_ACCESS_TOKEN }}\n${job('')}`).join(), /every job/)
  assert.match(loginProblems(job('    steps:\n      - run: echo "$A"\n        env:\n          A: ${{ toJSON(secrets) }}\n')).join(), /as a whole/)
})

test('the pull-request job holds no database login at all', () => {
  const validate = jobsOf(read('shared-supabase-migrations.yml')).jobs.find((row) => row.name === 'validate')
  assert.ok(validate.lines.length > 100)
  assert.doesNotMatch(validate.lines.join('\n'), /secrets\.SUPABASE/)
})

test('refuses_unmerged_revision_before_use', () => {
  const checkout = '      - uses: actions/checkout@x\n        with:\n          ref: ${{ inputs.commit_sha }}\n          fetch-depth: 0\n'
  const body = (steps) => job(`    environment: production\n    env:\n      A: \${{ secrets.SUPABASE_ACCESS_TOKEN }}\n    steps:\n${steps}`)
  const text = read('shared-supabase-migrations.yml').replace(/\r\n/g, '\n')
  const guard = text.match(/^ {6}- name: Refuse a commit that is not on main\n(?: {8}.*\n)+/m)[0]
  assert.deepEqual(loginProblems(body(checkout + guard)), [])
  assert.match(loginProblems(body(checkout + '      - run: node scripts/a.mjs\n' + guard)).join(), /not on main/)
  assert.match(loginProblems(body(checkout)).join(), /not on main/)
  assert.match(loginProblems(body(checkout + guard.replace('exit 1;', 'true;'))).join(), /not on main/)
  assert.match(loginProblems(body(checkout.replace('fetch-depth: 0', 'fetch-depth: 1') + guard)).join(), /not on main/)
  // A later `if: always()` step must find main's files, not the refused commit's.
  assert.match(loginProblems(body(checkout + guard.replace('git checkout -qf --detach refs/remotes/origin/main', 'true'))).join(), /not on main/)
  for (const name of ['production-dry-run', 'production-apply-review', 'production-apply'])
    assert.match(jobsOf(text).jobs.find((row) => row.name === name).lines.join('\n'), /Refuse a commit that is not on main/, name)
})

test('inputs_never_inlined, and no secret is a command argument', () => {
  for (const name of files) assert.deepEqual(scriptProblems(read(name)), [], name)
  const run = (line) => job(`    steps:\n      - run: |\n          ${line}\n`)
  assert.match(scriptProblems(run('echo "${{ inputs.holder_id }}"')).join(), /free text/)
  assert.match(scriptProblems(job('    steps:\n      - run: echo "${{ inputs.holder_id }}"\n')).join(), /free text/)
  assert.match(scriptProblems(run('echo "${{ github.event.pull_request.title }}"')).join(), /free text/)
  assert.match(scriptProblems(run('echo "${{ secrets.X }}"')).join(), /written into a script/)
  for (const line of ['supabase login --token "$SUPABASE_ACCESS_TOKEN"', 'supabase link --password "$SUPABASE_DB_PASSWORD"',
    'supabase db push --password=$PW_PASSWORD', 'supabase db push --db-url "$DATABASE_URL"', 'psql "$DATABASE_URL" -c x'])
    assert.ok(scriptProblems(run(line)).length > 0, line)
  assert.deepEqual(scriptProblems(run('supabase link --project-ref "$REF"')), [])
  assert.deepEqual(scriptProblems(run('mkdir -p "$KEY_DIR/a"')).filter((p) => /argument/.test(p)).length, 1, 'over-refusal is accepted for -p with a KEY name')
})

test('rejects_unsafe_holder_id and keeps real holder names', () => {
  const text = read('recover-exclusive-db-lane.yml')
  const pattern = new RegExp(text.match(/"\$HOLDER_ID" =~ (\S+) \]\]/)[1])
  for (const good of ['github-actions:777', 'claude_0afaf473.edge-dev4']) assert.match(good, pattern)
  for (const bad of ['', 'a b', '$(id)', '"; id; "', 'a`id`', 'a\nb', 'é']) assert.doesNotMatch(bad, pattern)
})

test('a role password is supplied only to the migration that needs it', () => {
  const text = read('shared-supabase-migrations.yml')
  const applier = readFileSync(new URL('atomic_migration_apply.py', import.meta.url), 'utf8')
  const version = (name) => applier.match(new RegExp(`^${name} = "(\\d{14})"`, 'm'))[1]
  const needs = { DESIGNFLOW_HTS_EVALUATION_PASSWORD: version('HTS_CREDENTIAL_VERSION'), MONITOR_AI_ROUTING_PASSWORD: version('MONITOR_CREDENTIAL_VERSION'), AI_DEVOPS_PROVIDER_REPORTER_PASSWORD: version('MONITOR_CREDENTIAL_VERSION') }
  for (const [name, migration] of Object.entries(needs)) {
    const uses = text.split(/\r?\n/).filter((line) => line.includes(`secrets.${name}_`))
    assert.ok(uses.length >= 2, name)
    for (const line of uses) assert.match(line, new RegExp(`contains\\(inputs\\.(preview|production)_allowlist, '${migration}'\\) && secrets\\.${name}_(PREVIEW|PRODUCTION) \\|\\| ''`))
  }
})

test('after a refusal main is on disk; an accepted commit is on disk again', () => {
  const text = read('shared-supabase-migrations.yml').replace(/\r\n/g, '\n')
  const guard = text.match(/^ {6}- name: Refuse a commit that is not on main\n(?: {8}.*\n)+/m)[0]
  const script = guard.split('run: |\n')[1].replace(/^ {10}/gm, '')
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'refusal-'))
  const git = (cwd, ...args) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.test', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
  try {
    const origin = path.join(root, 'origin'), work = path.join(root, 'work')
    fs.mkdirSync(origin)
    git(origin, 'init', '-qb', 'main')
    const commit = (word) => { fs.writeFileSync(path.join(origin, 'code'), word); git(origin, 'add', '.'); git(origin, 'commit', '-qm', word); return git(origin, 'rev-parse', 'HEAD') }
    const older = commit('older')
    commit('main')
    git(origin, 'switch', '-qc', 'other')
    const unmerged = commit('unmerged')
    git(root, 'clone', '-q', origin, work)
    const attempt = (sha) => {
      git(work, 'checkout', '-qf', '--detach', sha)
      const done = spawnSync('bash', ['-e'], { cwd: work, input: script, encoding: 'utf8' })
      return [done.status, fs.readFileSync(path.join(work, 'code'), 'utf8')]
    }
    assert.deepEqual(attempt(unmerged), [1, 'main'])
    assert.deepEqual(attempt(older), [0, 'older'])
    fs.rmSync(origin, { recursive: true })
    assert.deepEqual(attempt(older).at(1), 'main', 'an unreadable main refuses too')
  } finally { fs.rmSync(root, { recursive: true, force: true }) }
})
