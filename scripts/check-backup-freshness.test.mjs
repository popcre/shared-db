import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { assess, readBackups, report, restorePoint, MARKER, TITLE } from './check-backup-freshness.mjs';

const now = new Date('2026-12-25T01:03:00Z');
const unix = minutesAgo => Math.floor(now / 1000) - minutesAgo * 60;
const reply = (newest = 2, oldest = 7 * 1440, over = {}) => ({ pitr_enabled: true, backups: null,
  physical_backup_data: { earliest_physical_backup_date_unix: unix(oldest), latest_physical_backup_date_unix: unix(newest) }, ...over });

test('a current backup is healthy and reports its position', () => {
  const result = assess(reply(), now);
  assert.deepEqual([result.ok, result.problems, result.ageMinutes, result.windowDays], [true, [], 2, 7]);
  assert.match(result.newest, /December 24, 2026.*8:01 PM EST/);
});

test('unreadable_is_alarm', async () => {
  for (const bad of [null, undefined, {}, [], 'x', { pitr_enabled: true }, { physical_backup_data: {} },
    reply(2, 10080, { physical_backup_data: { earliest_physical_backup_date_unix: 'x', latest_physical_backup_date_unix: 0 } }),
    reply(2, 10080, { physical_backup_data: { earliest_physical_backup_date_unix: unix(10080), latest_physical_backup_date_unix: Number.MAX_SAFE_INTEGER } })])
    assert.equal(assess(bad, now).ok, false, JSON.stringify(bad));
  assert.match(assess(reply(-60), now).problems.join(), /in the future/);
  let calls = 0;
  assert.equal(await readBackups({ token: 't', send: async () => { calls++; return { ok: false }; } }), null);
  assert.equal(calls, 3);
  assert.equal(await readBackups({ token: 't', send: async () => { throw Error('network'); } }), null);
  assert.equal(await readBackups({ token: '', send: () => assert.fail('must not call') }), null);
});

test('stale_is_alarm', () => {
  assert.equal(assess(reply(60), now).ok, true);
  assert.match(assess(reply(61), now).problems.join(), /61 minutes old/);
  assert.match(assess(reply(2, 2 * 1440), now).problems.join(), /Only 2\.0 days/);
  assert.match(assess(reply(2, 10080, { pitr_enabled: false }), now).problems.join(), /switched off/);
});

test('one issue: opened, updated in place, closed on recovery', () => {
  const calls = [];
  const go = (result, open) => { calls.length = 0; return report(result, { now, repository: 'o/r', url: 'u',
    run: args => { calls.push(args.slice(0, 3).join(' ')); return args[1] === 'list' ? JSON.stringify(open) : ''; } }); };
  const bad = assess(null, now), good = assess(reply(), now), issue = { number: 5, title: TITLE, body: `x ${MARKER}` };
  assert.equal(go(bad, [{ number: 4, title: 'other' }]), 'alarm');
  assert.deepEqual(calls, ['issue list --repo', 'issue create --repo']);
  go(bad, [issue]);
  assert.deepEqual(calls, ['issue list --repo', 'issue edit 5']);
  assert.equal(go(good, [issue]), 'healthy');
  assert.deepEqual(calls, ['issue list --repo', 'issue close 5']);
  go(good, [{ number: 6, title: TITLE, body: 'written by a person' }]);
  assert.deepEqual(calls, ['issue list --repo']);
});

test('the daily job proves the check first and writes nothing but issues', () => {
  const workflow = readFileSync(new URL('../.github/workflows/repo-automation.yml', import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const job = workflow.split('\n  backup-freshness:\n')[1].split(/\n  [a-z][\w-]*:\n/)[0];
  assert.ok(job.indexOf('check-backup-freshness.test.mjs') < job.indexOf('check-backup-freshness.mjs --report'));
  assert.match(job, /permissions:\n      contents: read\n      issues: write\n    concurrency/);
  const cron = /github\.event\.schedule == '([^']+)'/.exec(job)[1];
  assert.equal(workflow.split(`- cron: '${cron}'`).length, 2);
});

test('the restore point names the last applied migration, never one that is only local', () => {
  const ledger = '   Local          | Remote         | Time (UTC)\n  ----------------|----------------|----\n'
    + '   20261226164909 | 20261226164909 | 2026\n   20261226164908 | 20261226164908 | 2026\n   20261226165400 |                | 2026\n';
  const point = restorePoint(assess(reply(), now), ledger, now);
  assert.deepEqual([point.ledgerHead, point.gapMinutes, point.problems], ['20261226164909', 2, []]);
  assert.match(point.recordedAt, /8:03 PM EST/);
  const blind = restorePoint(assess(null, now), '', now);
  assert.deepEqual([blind.ledgerHead, blind.newestRestorable, blind.gapMinutes], ['unreadable', 'unreadable', 'unreadable']);
});

test('the production apply records the restore point first, saves it, and is never stopped by it', () => {
  const workflow = readFileSync(new URL('../.github/workflows/shared-supabase-migrations.yml', import.meta.url), 'utf8').replace(/\r\n/g, '\n');
  const job = workflow.slice(workflow.indexOf('\n    name: Production apply (automatic evidence gates)\n'));
  const at = text => { const i = job.indexOf(text); assert.ok(i >= 0, text); return i; };
  const step = at('- name: Record the restore point before the apply');
  assert.ok(at('production-ledger-before.txt"\n') < step);
  assert.ok(step < at('- name: Fresh dry-run, then apply'));
  assert.match(job.slice(step, step + 200), /continue-on-error: true\n        timeout-minutes: 2\n/);
  assert.ok(job.indexOf('runner.temp }}/production-restore-point.json', at('- name: Save apply evidence')) > 0);
});
