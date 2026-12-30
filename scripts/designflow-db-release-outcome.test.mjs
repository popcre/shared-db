// A blocked application is not a broken checker, and a settled application is
// not checked again (#8183).
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { manifestDigest } from './lib/designflow-db-release.mjs';
import { runObserver, reportOutcome, redactedMessage, isOwnAlarm, isSettled, releasePolicy, OperationalError, BASIS_TREES } from './designflow-db-release.mjs';
import { alarmPlan, applyAlarmPlan, URGENT_AFTER_MS } from './lib/designflow-release-alarm.mjs';

const head = 'a'.repeat(40), moved = 'b'.repeat(40), pr = 'f'.repeat(40);
const APPS = ['popcre/designflow-tracking', 'popcre/designflow-backend'];
const manifestOf = repository => ({ schema_version: 1, repository, production_project_ref: 'qsllyeztdwjgirsysgai', requirements: [],
  contracts: [{ schema: 'dflow_prod', relation: 'synthetic', columns: ['id'], privileges: [{ role: 'designflow_prod_backend_runtime', privileges: ['SELECT'] }] }] });

function fixture(overrides = {}) {
  const statuses = [], checked = [];
  const policy = { schema_version: 1, production_project_ref: 'qsllyeztdwjgirsysgai', branch: 'develop', repositories: APPS.map(repository => ({
    repository, roles: ['designflow_prod_backend_runtime'], schemas: ['dflow_prod'], required_sources: [], contract_manifest_sha256: manifestDigest(manifestOf(repository)) })) };
  const io = { applicationHead: async () => head, manifest: async repository => { checked.push(repository); return manifestOf(repository); },
    catalog: async () => ({ checked_contracts: 1, failures: [] }), status: async (...args) => { statuses.push(args); }, ...overrides };
  return { policy, io, statuses, checked };
}
async function observe(overrides) {
  const f = fixture(overrides), faults = [];
  const results = await runObserver(f.policy, f.io, faults);
  return { ...f, faults, results, code: exitCode(results, faults) };
}
function exitCode(results, faults) {
  const before = process.exitCode;
  process.exitCode = undefined;
  try { reportOutcome(results, faults, { write() {}, summary: null }); return process.exitCode ?? 0; } finally { process.exitCode = before; }
}
const only = (repository, normal, special) => async (repo, ...rest) => repo === repository ? special(repo, ...rest) : normal(repo, ...rest);
const secondIsReady = run => assert.equal(run.results.find(r => r.repository === APPS[1]).status, 'ready');

test('all ready is green', async () => {
  const run = await observe();
  assert.deepEqual([run.code, run.faults.length, run.results.map(r => r.status)], [0, 0, ['ready', 'ready']]);
});

test('blocked_on_bad_contract: missing, malformed or oversized contracts block the app and stay green', async () => {
  const bad = [async () => { throw Error('Source content is absent or exceeds the bounded file size'); },
    async () => null, async () => [], async () => 'text', async () => ({ ...manifestOf(APPS[0]), contracts: 'x' }),
    async () => ({ ...manifestOf(APPS[0]), contracts: [] })];
  for (const manifest of bad) {
    const run = await observe({ manifest: only(APPS[0], async repo => manifestOf(repo), manifest) });
    assert.equal(run.results[0].status, 'blocked');
    assert.deepEqual([run.code, run.faults], [0, []]);
    assert.equal(run.statuses.filter(s => s[0] === APPS[0]).at(-1)[2], 'failure');
    secondIsReady(run);
  }
  assert.throws(() => releasePolicy(null, fixture().policy), error => error.constructor === Error);
});

test('fails_when_status_not_published', async () => {
  const run = await observe({ status: only(APPS[0], async () => {}, async () => { throw Error('Readiness status was not published by the designated App'); }) });
  assert.equal(run.code, 1);
  assert.equal(run.results[0].status, 'blocked');
  secondIsReady(run);
});

test('a failure status that cannot be written is a fault even when the block is the app\'s own', async () => {
  let calls = 0;
  const run = await observe({ manifest: only(APPS[0], async repo => manifestOf(repo), async () => null),
    status: only(APPS[0], async () => {}, async () => { if (++calls > 1) throw Error('refused'); }) });
  assert.equal(run.code, 1);
  secondIsReady(run);
});

test('a failed pull-request listing and unreadable evidence are faults; the other apps are still checked', async () => {
  const listing = await observe({ mainPullHeads: only(APPS[0], async () => [], async () => { throw Error('no'); }) });
  assert.equal(listing.code, 1);
  assert.deepEqual(listing.results.map(r => r.status), ['ready', 'ready', 'blocked']);
  for (const error of [new OperationalError('Live migration ledger is unreadable'), new TypeError('x is not a function'), Error('GitHub command failed: timeout')]) {
    let first = true;
    const run = await observe({ catalog: async () => { if (first) { first = false; throw error; } return { failures: [] }; } });
    assert.equal(run.code, 1, error.message);
    assert.equal(run.results[0].fault, true);
    secondIsReady(run);
  }
});

test('no verdict at all is never green', () => assert.equal(exitCode([], []), 1));

test('redacts_error_message', () => {
  const text = redactedMessage(Error('connect postgresql://user:pw@db.example.com:5432/postgres password=hunter2 token: Bearer abc.def ghp_abcdefghij sbp_0123456789 eyJhbGciOi.J9.x'));
  for (const secret of ['user:pw', 'db.example.com', 'hunter2', 'abc.def', 'ghp_abc', 'sbp_012', 'eyJhbG']) assert.ok(!text.includes(secret), `${secret} in ${text}`);
  assert.ok(redactedMessage(Error('x'.repeat(5000))).length <= 300);
});

test('rechecks_moved_head_once', async () => {
  const heads = [head, moved, moved, moved, moved];
  const run = await observe({ applicationHead: only(APPS[0], async () => head, async () => heads.shift()) });
  assert.deepEqual([run.results[0].status, run.results[0].head_sha, run.code], ['ready', moved, 0]);
  assert.ok(!run.statuses.some(s => s[1] === head && s[0] === APPS[0] && s[2] === 'success'));
  let n = 0;
  const always = await observe({ applicationHead: only(APPS[0], async () => head, async () => (++n % 2 ? head : moved)) });
  assert.deepEqual([always.results.length, always.results[0].status, always.code], [2, 'blocked', 0]);
});

const basis = '0123456789abcdef';
const proven = (over = {}) => ({ state: 'success', creator: { login: 'pop-ai-watchers[bot]' }, description: `Required production database changes and contracts verified [basis ${basis}]`, ...over });

test('one changed head gives one check; settled heads are skipped', async () => {
  const run = await observe({ basis, latestStatus: async repo => repo === APPS[0] ? null : proven() });
  assert.deepEqual(run.checked, [APPS[0]]);
  assert.deepEqual(run.results.map(r => [r.status, r.settled ?? false]), [['ready', false], ['ready', true]]);
  assert.ok(!run.statuses.some(s => s[0] === APPS[1]));
  const published = run.statuses.at(-1)[3];
  assert.ok(isSettled(proven({ description: published }), basis));
  assert.ok(published.length <= 140);
});

test('a changed basis, an unresolved row, a foreign writer or an unreadable status is always checked', async () => {
  const cases = [proven({ description: proven().description.replace(basis, 'f'.repeat(16)) }), proven({ state: 'pending' }), proven({ state: 'failure' }),
    proven({ creator: { login: 'someone' } }), undefined];
  for (const status of cases) assert.equal((await observe({ basis, latestStatus: async () => status })).checked.length, 2);
  assert.equal((await observe({ basis, latestStatus: async () => { throw Error('x'); } })).checked.length, 2);
  assert.equal((await observe({ basis: null, latestStatus: async () => proven() })).checked.length, 2);
  assert.equal((await observe({ basis, latestStatus: null })).checked.length, 2);
});

test('the basis covers the workflows and migrations that evidence rests on', () => {
  assert.deepEqual(BASIS_TREES, ['scripts', 'config', '.github/workflows', 'supabase/migrations']);
});

test('a new release pull request is checked on its own head', async () => {
  const run = await observe({ basis, latestStatus: async (repo, sha) => sha === pr ? undefined : proven(),
    mainPullHeads: async repo => repo === APPS[0] ? [{ number: 7, head: pr }] : [], pullHead: async () => pr });
  assert.deepEqual(run.checked, [APPS[0]]);
  assert.ok(run.statuses.some(s => s[1] === pr && s[2] === 'success'));
});

const digest = value => createHash('sha256').update(value).digest('hex').slice(0, 16);
const row = (over = {}) => ({ repository: APPS[0], branch: 'develop', status: 'blocked', reason: 'Application contracts do not match', ...over });
const start = new Date('2026-12-24T20:00:00Z'), url = 'https://example.invalid/run';
const at = (minutes, results, issues, faults = []) => alarmPlan(results, faults, issues, { now: new Date(+start + minutes * 60_000), digest, url });

test('one alarm per app: opened, kept, made urgent after 30 minutes, closed on recovery', () => {
  const [opened, ...rest] = at(0, [row(), row({ branch: 'main' })], []);
  assert.deepEqual([opened.action, opened.urgent, rest.length], ['open', false, 0]);
  assert.match(opened.body, /December 24, 2026.*3:00.*EST/);
  const issue = { number: 9, title: opened.title, body: opened.body, labels: [] };
  assert.deepEqual(at(10, [row(), row({ branch: 'main' })], [issue]), []);
  const [changed] = at(10, [row({ reason: 'Other' })], [issue]);
  assert.equal(changed.action, 'update');
  assert.ok(changed.body.includes(start.toISOString()), 'keeps the first-seen time');
  const [urgent] = at(URGENT_AFTER_MS / 60_000, [row(), row({ branch: 'main' })], [issue]);
  assert.deepEqual([urgent.action, urgent.urgent], ['update', true]);
  assert.deepEqual(at(45, [row(), row({ branch: 'main' })], [{ ...issue, labels: [{ name: 'now' }] }]), []);
  assert.deepEqual(at(50, [row({ status: 'ready' }), row({ branch: 'main', status: 'pending' })], [issue]), [], 'waiting is not recovered');
  assert.deepEqual(at(50, [row({ status: 'ready' })], [issue]).map(s => [s.action, s.number]), [['close', 9]]);
});

test('a checker fault neither opens nor closes an app alarm', () => {
  const issue = { number: 9, title: `DesignFlow release blocked: ${APPS[0]}`, body: '', labels: [] };
  assert.deepEqual(at(0, [row({ fault: true })], [], [{ repository: APPS[0] }]), []);
  assert.deepEqual(at(0, [row({ fault: true })], [issue], [{ repository: APPS[0] }]), []);
});

test('the alarm plan becomes exact issue commands', () => {
  const calls = [];
  applyAlarmPlan([{ action: 'open', title: 't', body: 'b' }, { action: 'update', number: 9, body: 'c', urgent: true }, { action: 'close', number: 9, body: 'd' }], args => calls.push(args.join(' ')), 'o/r');
  assert.deepEqual(calls, ['issue create --repo o/r --title t --body b', 'issue edit 9 --repo o/r --body c --add-label now', 'issue close 9 --repo o/r --comment d']);
});

test('the checker recognises its own alarms and no stranger\'s issue', () => {
  const row = (login, author_association, extra = {}) => ({ user: { login }, author_association, ...extra });
  assert.equal(isOwnAlarm(row('popcre-shared-db-automation[bot]', 'NONE')), true);
  assert.equal(isOwnAlarm(row('u2giants', 'MEMBER')), true);
  assert.equal(isOwnAlarm(row('popcre-shared-db-automation', 'NONE')), false);
  assert.equal(isOwnAlarm(row('stranger', 'CONTRIBUTOR')), false);
  assert.equal(isOwnAlarm(row('u2giants', 'MEMBER', { pull_request: {} })), false);
});

test('no workflow but the mirror fallback may use the owner\'s key', () => {
  const dir = new URL('../.github/workflows/', import.meta.url);
  const users = readdirSync(dir).filter(name => /secrets\.SYNC_TOKEN/.test(readFileSync(new URL(name, dir), 'utf8')));
  assert.deepEqual(users, ['sync.yml']);
});
