#!/usr/bin/env node
// Daily read of the production backup position (#8185). Read-only: it raises,
// updates or closes one issue and changes nothing in the database project.
// An unreadable answer is an alarm, never a pass.
import { readFileSync, writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { runGitHubCommand } from './lib/github-transport.mjs';

export const TITLE = 'Production database backup needs attention';
// Only an issue this check wrote may be edited or closed by it.
export const MARKER = '<!-- backup-freshness -->';
export const MAX_AGE_MINUTES = 60;
// Seven days are kept; the oldest point moves in whole-day snapshots.
export const MIN_WINDOW_DAYS = 5.5;
const PRODUCTION = 'qsllyeztdwjgirsysgai';

const eastern = date => date.toLocaleString('en-US', { timeZone: 'America/New_York', year: 'numeric', month: 'long', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' });

export function assess(reply, now = new Date()) {
  const problems = [];
  const point = name => {
    const value = reply?.physical_backup_data?.[name];
    const date = Number.isSafeInteger(value) && value > 0 ? new Date(value * 1000) : null;
    return date && Number.isFinite(date.getTime()) ? date : null;
  };
  const newest = point('latest_physical_backup_date_unix'), oldest = point('earliest_physical_backup_date_unix');
  if (!newest || !oldest) return { ok: false, problems: ['The backup position could not be read.'] };
  const ageMinutes = Math.floor((now - newest) / 60_000), windowDays = (newest - oldest) / 86_400_000;
  if (reply.pitr_enabled !== true) problems.push('Continuous backup is switched off.');
  if (ageMinutes < -5) problems.push('The newest restorable time is in the future, so the answer cannot be trusted.');
  if (ageMinutes > MAX_AGE_MINUTES) problems.push(`The newest restorable time is ${ageMinutes} minutes old; the limit is ${MAX_AGE_MINUTES}.`);
  if (windowDays < MIN_WINDOW_DAYS) problems.push(`Only ${windowDays.toFixed(1)} days can be restored; the minimum is ${MIN_WINDOW_DAYS}.`);
  return { ok: problems.length === 0, problems, ageMinutes, windowDays: Number(windowDays.toFixed(1)), newest: eastern(newest), oldest: eastern(oldest) };
}

export async function readBackups({ token = process.env.SUPABASE_ACCESS_TOKEN, send = fetch } = {}) {
  if (!token) return null;
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      const response = await send(`https://api.supabase.com/v1/projects/${PRODUCTION}/database/backups`, {
        headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(20_000) });
      if (response.ok) return await response.json();
    } catch { /* retried; three failures are reported as unreadable */ }
  }
  return null;
}

/** What could be restored if the production change about to start goes wrong. */
export function restorePoint(result, ledger, now = new Date()) {
  // `supabase migration list` prints local | remote | time; only remote is applied.
  const applied = String(ledger ?? '').split('\n').map(line => line.split(/[|│]/)[1]?.trim()).filter(version => /^\d{14}$/.test(version));
  return { recordedAt: eastern(now), recordedAtUtc: now.toISOString(), ledgerHead: applied.sort().at(-1) ?? 'unreadable',
    newestRestorable: result.newest ?? 'unreadable', gapMinutes: result.ageMinutes ?? 'unreadable', problems: result.problems };
}

export function report(result, { run, repository, url, now = new Date() }) {
  const at = ['--repo', repository];
  const open = JSON.parse(run(['issue', 'list', ...at, '--state', 'open', '--limit', '1000', '--json', 'number,title,body']))
    .filter(issue => issue.title === TITLE && issue.body?.includes(MARKER));
  if (result.ok) {
    for (const issue of open) run(['issue', 'close', String(issue.number), ...at, '--comment', `The backup position is healthy again on ${eastern(now)}. ${url}`]);
    return 'healthy';
  }
  const body = [...result.problems.map(line => `- ${line}`), '', result.newest ? `Restorable from ${result.oldest} to ${result.newest}.` : '',
    `Last checked ${eastern(now)}: ${url}`, '', 'What to do: `docs/production-database-recovery-runbook.md`, section "Backup alarm".', MARKER].join('\n');
  if (open.length) run(['issue', 'edit', String(open[0].number), ...at, '--body', body]);
  else run(['issue', 'create', ...at, '--title', TITLE, '--label', 'now', '--body', body]);
  return 'alarm';
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const result = assess(await readBackups());
  const record = process.argv.indexOf('--record');
  if (record > 0) {
    let ledger = '';
    try { ledger = readFileSync(process.argv[record + 2], 'utf8'); } catch { /* recorded as unreadable */ }
    const text = JSON.stringify(restorePoint(result, ledger), null, 2);
    writeFileSync(process.argv[record + 1], `${text}\n`);
    console.log(`RESTORE POINT ${text}`);
  } else console.log(JSON.stringify(result, null, 2));
  if (process.argv.includes('--report')) {
    const url = `https://github.com/${process.env.GITHUB_REPOSITORY}/actions/runs/${process.env.GITHUB_RUN_ID}`;
    console.log(report(result, { run: args => runGitHubCommand(args), repository: process.env.GITHUB_REPOSITORY, url }));
  }
  if (!result.ok) process.exitCode = 1;
}
