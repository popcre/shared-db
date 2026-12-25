// One issue per DesignFlow application whose release is blocked (#8183).
// Opened at the first confirmed block, updated while it lasts, marked urgent
// after 30 minutes, closed when every row of that application is ready. A row
// still waiting for a promotion keeps an open alarm open.
// Rows the checker could not decide are faults of the checker: they neither
// open nor close anything here.
export const URGENT_AFTER_MS = 30 * 60_000;
const TITLE = 'DesignFlow release blocked: ';
const SEEN = /<!-- first-seen: (\S+) -->/;
const REASONS = /<!-- reasons: ([a-f0-9]+) -->/;

const eastern = iso => new Date(iso).toLocaleString('en-US', {
  timeZone: 'America/New_York', year: 'numeric', month: 'long', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' });

export function alarmPlan(results, faults, openIssues, { now = new Date(), digest, url }) {
  const plan = [];
  const undecided = new Set(faults.map(fault => fault.repository));
  for (const repository of new Set(results.map(row => row.repository))) {
    const title = TITLE + repository;
    const issue = openIssues.find(row => row.title === title);
    const rows = results.filter(row => row.repository === repository);
    const blocked = rows.filter(row => row.status === 'blocked' && !row.fault);
    if (!blocked.length) {
      if (issue && !undecided.has(repository) && rows.every(row => row.status === 'ready')) plan.push({ action: 'close', number: issue.number,
        body: `Every release check of \`${repository}\` is clear again. ${url}` });
      continue;
    }
    const recorded = SEEN.exec(issue?.body ?? '')?.[1];
    const firstSeen = Number.isFinite(Date.parse(recorded)) ? recorded : now.toISOString();
    const reasons = blocked.map(row =>
      `- ${row.branch}${row.pull_request ? ` (pull request ${row.pull_request})` : ''}: ${row.reason}`).sort().join('\n');
    const fingerprint = digest(reasons);
    const urgent = now - Date.parse(firstSeen) >= URGENT_AFTER_MS;
    const body = `The database release check blocks \`${repository}\`.\n\n${reasons}\n\n`
      + `First seen: ${eastern(firstSeen)}. The check runs again by itself and closes this issue when the application is ready.\n\n`
      + 'If the reason is a contract mismatch, the contract sync opens a pull request, or an issue that says why it cannot.\n\n'
      + `Latest run that changed this text: ${url}\n\n<!-- first-seen: ${firstSeen} -->\n<!-- reasons: ${fingerprint} -->`;
    if (!issue) plan.push({ action: 'open', title, body, urgent });
    else {
      const changed = REASONS.exec(issue.body ?? '')?.[1] !== fingerprint;
      const raise = urgent && !(issue.labels ?? []).some(label => (label.name ?? label) === 'now');
      if (changed || raise) plan.push({ action: 'update', number: issue.number, body, urgent });
    }
  }
  return plan;
}

export function applyAlarmPlan(plan, run, repository) {
  const at = ['--repo', repository];
  for (const step of plan) {
    if (step.action === 'open') run(['issue', 'create', ...at, '--title', step.title, '--body', step.body]);
    else if (step.action === 'update')
      run(['issue', 'edit', String(step.number), ...at, '--body', step.body, ...(step.urgent ? ['--add-label', 'now'] : [])]);
    else run(['issue', 'close', String(step.number), ...at, '--comment', step.body]);
  }
}
