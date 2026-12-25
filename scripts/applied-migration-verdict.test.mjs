import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { CONTEXT, MAX_AGE_MS, digestOf, publishVerdict, readVerdict, requireVerdict } from './applied-migration-verdict.mjs'
import { atomicPreviewStatements, ioFor, runCheck, main as checkMain } from './check-applied-migration-edit.mjs'

const NOW = Date.parse('2026-12-25T01:30:00Z')
const head = 'a'.repeat(40), other = 'b'.repeat(40)
const edit = (file = 'supabase/migrations/20261225000000_x.sql') => ({ kind: 'added', file, version: '20261225000000' })
const status = (over = {}) => ({ context: CONTEXT, state: 'success', creator: { login: 'github-actions[bot]' },
  description: 'No applied migration is edited [d1]', created_at: new Date(NOW - 60_000).toISOString(), ...over })

function io(over = {}) {
  let clock = NOW
  return { edits: () => [edit()], digest: () => 'd1', queued: () => null, heads: () => [['f'.repeat(40), head]], statuses: () => [status()],
    now: () => clock, sleep: async (ms) => { clock += ms }, ...over }
}
const quiet = () => {}

test('a current verdict for the exact content passes; no migration needs none', async () => {
  assert.equal(await requireVerdict('origin/main', io(), quiet), 0)
  assert.equal(await requireVerdict('origin/main', io({ edits: () => [], statuses: () => assert.fail('must not read') }), quiet), 0)
})

test('fails_when_evidence_missing_or_stale', async () => {
  const bad = [[], [status({ description: 'No applied migration is edited [other]' })], [status({ creator: { login: 'someone' } })],
    [status({ created_at: new Date(NOW - MAX_AGE_MS - 60_000).toISOString() })], [status({ created_at: 'x' })], [status({ state: 'pending' })],
    [status({ context: 'other' })]]
  for (const rows of bad) await assert.rejects(requireVerdict('origin/main', io({ statuses: () => rows }), quiet), /no current trusted verdict/)
})

test('a refusal refuses, and the newest verdict wins', async () => {
  assert.equal(await requireVerdict('origin/main', io({ statuses: () => [status({ state: 'failure' }), status()] }), quiet), 1)
  assert.equal(await requireVerdict('origin/main', io({ statuses: () => [status({ state: 'error' })] }), quiet), 1)
  assert.equal(readVerdict([status(), status({ state: 'failure' })], 'd1', NOW), 'success')
})

test('it waits for the trusted run to finish', async () => {
  let reads = 0
  assert.equal(await requireVerdict('origin/main', io({ statuses: () => (++reads < 4 ? [] : [status()]) }), quiet), 0)
  assert.equal(reads, 4)
})

test('in the merge queue only a verdict on the queue\'s own commit counts', async () => {
  const queue = 'c'.repeat(40), earlier = (sha) => sha === head ? [status()] : []
  await assert.rejects(requireVerdict('origin/main', io({ queued: () => queue, statuses: earlier }), quiet), new RegExp(`no current trusted verdict exists for ${queue}`))
  assert.equal(await requireVerdict('origin/main', io({ queued: () => queue, heads: () => assert.fail('must not use pull request heads'), statuses: (sha) => sha === queue ? [status()] : [] }), quiet), 0)
})

test('code planted in the judged folder never runs, and a link is not followed', (t) => {
  const root = mkdtempSync(path.join(tmpdir(), 'planted-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  for (const name of ['json.py', 'sys.py', 'pathlib.py', 'sitecustomize.py']) writeFileSync(path.join(root, name), `open(${JSON.stringify(path.join(root, 'ran').replaceAll('\\', '/'))}, 'w').close()\n`)
  const seen = []
  atomicPreviewStatements('supabase/migrations/20261225000000_x.sql', 'select 1;', { cwd: root,
    executor: (command, args, options) => { seen.push({ args, options }); return execFileSync(process.platform === 'win32' ? 'python' : command, args, options) } })
  assert.equal(existsSync(path.join(root, 'ran')), false)
  assert.equal(seen[0].args[0], '-I')
  assert.notEqual(path.resolve(seen[0].options.cwd), path.resolve(root))
  assert.deepEqual(Object.keys(seen[0].options.env).filter((name) => /TOKEN|PASSWORD|SECRET/i.test(name)), [])
  mkdirSync(path.join(root, 'folder'))
  assert.equal(ioFor(root).readMigration('folder'), null)
})

test('every queued pull request needs its own verdict, and nothing may be unaccounted for', async () => {
  const second = 'supabase/migrations/20261225000001_y.sql'
  const edits = (_, at) => at === 'HEAD' ? [edit(), edit(second)] : at === head ? [edit()] : [edit(second)]
  const heads = () => [['f'.repeat(40), other], ['f'.repeat(40), head]]
  const seen = []
  assert.equal(await requireVerdict('origin/main', io({ edits, heads, statuses: (sha) => { seen.push(sha); return [status()] } }), quiet), 0)
  assert.deepEqual(seen, [other, head])
  await assert.rejects(requireVerdict('origin/main', io({ edits, heads: () => [['f'.repeat(40), head]] }), quiet), /no pull request head accounts/)
  await assert.rejects(requireVerdict('origin/main', io({ heads: () => [['f'.repeat(40)]] }), quiet), /not a merge/)
})

test('the published verdict is the one the other side accepts', () => {
  for (const [code, state] of [[0, 'success'], [1, 'failure'], [2, 'error'], [137, 'error']]) {
    let sent
    assert.equal(publishVerdict('origin/main', head, code, io({ publish: (sha, body) => { sent = [sha, body] } })), state)
    assert.equal(sent[0], head)
    assert.ok(sent[1].description.length <= 140)
    const row = { ...sent[1], creator: { login: 'github-actions[bot]' }, created_at: new Date(NOW).toISOString() }
    assert.equal(readVerdict([row], 'd1', NOW), state === 'success' ? 'success' : 'failure')
  }
  assert.throws(() => publishVerdict('origin/main', 'main', 0, io()), /exact head/)
})

test('the digest changes with content, path and kind', () => {
  const base = digestOf([edit()], () => 'blob1')
  assert.notEqual(base, digestOf([edit()], () => 'blob2'))
  assert.notEqual(base, digestOf([edit('supabase/migrations/20261225000000_z.sql')], () => 'blob1'))
  assert.notEqual(base, digestOf([{ ...edit(), kind: 'modified' }], () => 'blob1'))
})

test('the trusted copy judges a second folder, and scripts in that folder never run', async (t) => {
  const root = mkdtempSync(path.join(tmpdir(), 'applied-edit-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', ['-C', root, '-c', 'user.name=Test', '-c', 'user.email=test@example.org', '-c', 'core.autocrlf=false', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })
  const put = (file, text) => { mkdirSync(path.dirname(path.join(root, file)), { recursive: true }); writeFileSync(path.join(root, file), text) }
  const applied = 'supabase/migrations/20261201000000_applied.sql'
  git('init', '-q', '-b', 'main')
  put(applied, 'select 1;\n'); git('add', '.'); git('commit', '-qm', 'base')
  git('update-ref', 'refs/remotes/origin/main', 'HEAD'); git('checkout', '-qb', 'change')
  put(applied, 'select 2;\n')
  put('scripts/check-applied-migration-edit.mjs', 'process.exit(0)\n')
  git('add', '.'); git('commit', '-qm', 'edit an applied migration and the script that checks it')
  const appliedVersions = async () => new Set(['20261201000000'])
  const result = await runCheck({ baseRef: 'origin/main', io: { ...ioFor(root), appliedVersions } })
  assert.deepEqual(result.findings.map((finding) => finding.file ?? finding.edit?.file), [applied])
  const lines = []
  const code = await checkMain(['--repo', root], { log: (line) => lines.push(line), error: (line) => lines.push(line),
    run: (options) => runCheck({ ...options, io: { ...options.io, appliedVersions } }) })
  assert.equal(code, 1, lines.join('\n'))
  await assert.rejects(runCheck({ baseRef: 'origin/main', io: { ...ioFor(root), appliedVersions: async () => new Set() } }), /came back empty/)
})

const workflow = (name) => readFileSync(new URL(`../.github/workflows/${name}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n')

test('applied_check_runs_from_base: the pull request side holds no database token', () => {
  const validate = workflow('shared-supabase-migrations.yml').split('\n  validate:\n')[1].split(/\n  [a-z][\w-]*:\n/)[0].replace(/^\s*#.*$/gm, '')
  assert.doesNotMatch(validate, /SUPABASE_ACCESS_TOKEN/)
  assert.match(validate, /applied-migration-verdict\.mjs --require --base/)
  assert.doesNotMatch(validate, /check-applied-migration-edit\.mjs --base/)
})

test('the trusted workflow runs main\'s code and only reads the change', () => {
  const text = workflow('applied-migration-edit.yml').replace(/^\s*#.*$/gm, '')
  assert.match(text, /pull_request_target:/)
  assert.match(text, /workflow_run:\n {4}workflows: \[Merge Queue Gate\]\n {4}types: \[requested\]/)
  assert.match(text, /workflow_run\.event == 'merge_group'/)
  assert.match(workflow('merge-queue-gate.yml'), /^name: Merge Queue Gate$/m)
  assert.match(text, /ref: refs\/heads\/main/)
  assert.match(text, /environment: preview/)
  assert.match(text, /node scripts\/check-applied-migration-edit\.mjs --base origin\/main --repo "\$RUNNER_TEMP\/change"/)
  assert.doesNotMatch(text, /working-directory|cd "?\$RUNNER_TEMP|npm |node "?\$RUNNER_TEMP/)
  assert.doesNotMatch(text, /head\.ref|head_ref/)
})
