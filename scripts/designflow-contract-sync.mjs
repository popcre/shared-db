// Automated contract-sync for DesignFlow application contracts (issue #6092).
//
// When an application's contract digest on develop differs from the reviewed
// central contract in config/designflow-db-releases.json, this script:
//   1. Accepts the manifest only if the central policy allow-lists still hold
//      (the same releasePolicy check the readiness observer enforces).
//   2. Verifies the new contract against the live production database with the
//      same productionCatalogQuery/verifyCatalogProof machinery the observer
//      uses.
//   3. If both pass: opens a contract-update PR cut from fresh origin/main and
//      merges it only when it is green (GitHub auto-merge, bounded fallback).
//   4. If either refuses: opens a labeled, routed issue instead. Nothing that
//      failed verification is ever merged.
//
// Idempotent: re-verifies matching open contract-update PRs; skips open issues.
// Fail-safe: a failure for one application never stops the others; the loop
// never merges on an unproven contract.

import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { manifestDigest } from './lib/designflow-db-release.mjs';
import { productionCatalogQuery, verifyCatalogProof } from './lib/designflow-db-catalog.mjs';
import { runGitHubCommand } from './lib/github-transport.mjs';
import { createTreeReader } from './lib/github-tree.mjs';
import { releasePolicy } from './designflow-db-release.mjs';
import { fetchReadOnlyQuery } from './lib/designflow-db-query-fetch.mjs';

const CANONICAL = 'popcre/shared-db';
const PROJECT = 'qsllyeztdwjgirsysgai';
const POLICY_PATH = 'config/designflow-db-releases.json';
const SYNC_EMAIL = 'github-actions[bot]@users.noreply.github.com';

// All GitHub access goes through the one shared transport (issue #2342).
function command(args, { input, timeout = 60_000 } = {}) {
  try {
    return runGitHubCommand(args, { input, timeoutMs: timeout, maxBuffer: 20 * 1024 * 1024 });
  } catch {
    throw Error(`GitHub operation refused or unavailable: ${args[0]}`);
  }
}

function api(endpoint, body) {
  const args = ['api', endpoint];
  if (body !== undefined) args.push('--method', 'POST', '--input', '-');
  const output = command(args, { input: body === undefined ? undefined : JSON.stringify(body) });
  return output.trim() ? JSON.parse(output) : null;
}

// File content comes from one tree read per ref, then blobs by SHA (issue #2342).
const manifestTree = createTreeReader({
  json: args => JSON.parse(command(args)),
  raw: args => command(args),
  wrapError: () => Error('Application manifest tree is unavailable or incomplete'),
});

async function readProduction(query) {
  const response = await fetchReadOnlyQuery(`https://api.supabase.com/v1/projects/${PROJECT}/database/query`, {
    method: 'POST',
    redirect: 'error',
    headers: {
      Authorization: `Bearer ${process.env.SUPABASE_ACCESS_TOKEN}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ query, read_only: true }),
  });
  if (!response.ok) throw Error(`Production catalog service refused (${response.status})`);
  const body = await response.json();
  if (!Array.isArray(body)) throw Error('Production catalog envelope changed');
  return body;
}

function fetchManifest(repository, manifestPath) {
  const text = manifestTree.readFileAtRef(repository, manifestPath, 'develop');
  if (typeof text !== 'string' || Buffer.byteLength(text) > 8 * 1024 * 1024)
    throw Error('Manifest content is absent or exceeds the bounded file size');
  return JSON.parse(text);
}

// One application's digest update on top of the exact policy bytes that will be
// on the new branch. Never writes from stale in-memory state (issue #6110
// finding 1): each call deep-copies its input and touches exactly one digest.
export function buildPolicyUpdate(policy, repository, newDigest) {
  const updated = JSON.parse(JSON.stringify(policy));
  const app = updated.repositories.find(row => row.repository === repository);
  if (!app) throw Error(`Repository ${repository} is not in the central policy`);
  app.contract_manifest_sha256 = newDigest;
  return updated;
}

// Validate the exact fresh policy that will be committed, not the job snapshot.
export function verifiedPolicyUpdate(policy, repository, newDigest, manifest) {
  const updated = buildPolicyUpdate(policy, repository, newDigest);
  releasePolicy(manifest, updated);
  return updated;
}

function readPRPolicy(pr) {
  return JSON.parse(manifestTree.readFileAtRef(CANONICAL, POLICY_PATH, pr.head.sha));
}

// A refusal we can prove (catalog proof failures, policy allow-list refusal)
// is a mismatch. Anything else means verification could not run, which must
// never be reported as a contract mismatch (issue #6110 finding 4).
export function classifyVerificationError(error) {
  if (error && Array.isArray(error.failures)) return 'refused';
  if (error && error.refused === true) return 'refused';
  return 'could-not-verify';
}

function findOpenPR(repository) {
  const titlePrefix = `Contract sync: ${repository}`;
  const prs = api(`repos/${CANONICAL}/pulls?state=open&per_page=100`);
  return prs.find(p => p.title.startsWith(titlePrefix)) ?? null;
}

function openIssues() {
  const rows = [];
  for (let page = 1; page <= 10; page++) {
    const batch = api(`repos/${CANONICAL}/issues?state=open&labels=db-work&per_page=100&page=${page}`);
    rows.push(...batch.filter(i => !i.pull_request));
    if (batch.length < 100) return rows;
  }
  throw Error('Open issue list is too long to read completely');
}

function findOpenIssue(title) {
  return openIssues().find(i => i.title === title) ?? null;
}

// Every issue this sync opened about one application, whatever contract it named.
export function isSyncIssue(title, repository) {
  return ['Contract sync', 'Contract sync could not verify', 'Contract sync needs a decision']
    .some(prefix => title === `${prefix}: ${repository}` || title.startsWith(`${prefix}: ${repository} develop `));
}

function closeSyncIssues(repository, reason) {
  for (const issue of openIssues().filter(i => isSyncIssue(i.title, repository)))
    command(['issue', 'close', String(issue.number), '--repo', CANONICAL, '--comment', `${reason}${signLine()}`]);
}

// The sync makes one commit, as the Actions robot, that replaces one line of the
// policy. An author name can be copied or kept by an amended commit, so the change
// itself must fit too. Anything else is somebody's work: never merged or discarded.
export function isSyncChange(commits, files) {
  return commits.length === 1 && commits[0].commit?.author?.email === SYNC_EMAIL &&
    commits[0].commit?.message?.startsWith('Contract sync: ') === true &&
    files.length === 1 && files[0].filename === POLICY_PATH && files[0].status === 'modified' &&
    files[0].additions === 1 && files[0].deletions === 1;
}

function onlySyncCommits(pr) {
  const read = (part) => api(`repos/${CANONICAL}/pulls/${pr.number}/${part}?per_page=100`);
  return isSyncChange(read('commits'), read('files'));
}

function retirePR(pr, replacement) {
  command(['pr', 'close', String(pr.number), '--repo', CANONICAL, '--comment',
    `Replaced by pull request ${replacement}: the application's contract changed after this one was opened.${signLine()}`]);
}

function signLine() {
  return `\n\nPosted by MiMo chat ${process.env.MIMO_SESSION_ID ?? 'unknown'} on ${process.env.HOSTNAME ?? 'unknown'}`;
}

function routingBlock(workType, route) {
  return '\n\n```db-work-scope\n'
    + 'work_type: ' + workType + '\nroute: ' + route + '\n```\n';
}

function openIssue(title, body) {
  if (findOpenIssue(title)) return null;
  const output = command(['issue', 'create', '--repo', CANONICAL, '--title', title, '--body', body,
    '--label', 'db-work']);
  return output.trim().split('/').pop();
}

export function mismatchBody(repository, expectedDigest, actualDigest, reason) {
  return `Contract digest mismatch detected for \`${repository}\`.\n\n`
    + `Expected digest: \`${expectedDigest}\`\n`
    + `Actual digest: \`${actualDigest ?? 'unavailable'}\`\n\n`
    + `Automatic sync refused this contract: ${reason}\n\n`
    + `Nothing was merged into the central policy. The application's contract cannot be `
    + `accepted until the refusal is cleared — either a required production migration is `
    + `awaiting apply, or the application manifest is incorrect.`
    + routingBlock('repo-maintenance', 'repo-maintenance')
    + signLine();
}

export function unreachableBody(repository, digest, reason) {
  return `Contract sync could not verify \`${repository}\`.\n\n`
    + `Observed digest: \`${digest ?? 'unavailable'}\`\n\n`
    + `Reason: ${reason}\n\n`
    + `This is a verification failure, not a proven contract mismatch. Nothing was merged. `
    + `The next runs retry automatically; this issue records that verification has been `
    + `unreachable so the block is routed instead of silent.`
    + routingBlock('repo-maintenance', 'repo-maintenance')
    + signLine();
}

export function invalidManifestBody(repository, expectedDigest, reason) {
  return `Contract sync refused the application manifest of \`${repository}\`.\n\n`
    + `Expected digest: \`${expectedDigest}\`\n\n`
    + `The manifest on \`develop\` failed validation: ${reason}\n\n`
    + `Nothing was merged into the central policy. The manifest must be corrected before `
    + `the contract can be accepted.`
    + routingBlock('repo-maintenance', 'repo-maintenance')
    + signLine();
}

// Each contract-update PR is cut from a fresh origin/main in its own throwaway
// worktree, and its config edit is computed from the bytes checked out there.
// Two mismatches in one run therefore cannot corrupt each other (issue #6110
// finding 1): each PR touches exactly one digest line of the current policy.
function createContractPR(repository, newDigest, manifest) {
  const appName = repository.replace('popcre/designflow-', '');
  const branch = `contract-sync/${appName}-${newDigest.slice(0, 8)}`;
  execFileSync('git', ['fetch', 'origin', 'main'], { stdio: 'pipe' });
  const worktree = mkdtempSync(join(tmpdir(), 'contract-sync-'));
  try {
    execFileSync('git', ['worktree', 'add', '--detach', worktree, 'origin/main'], { stdio: 'pipe' });
    execFileSync('git', ['checkout', '-b', branch], { cwd: worktree, stdio: 'pipe' });
    const policy = JSON.parse(readFileSync(join(worktree, POLICY_PATH), 'utf8'));
    const updated = verifiedPolicyUpdate(policy, repository, newDigest, manifest);
    writeFileSync(join(worktree, POLICY_PATH), JSON.stringify(updated, null, 2) + '\n');
    execFileSync('git', ['config', 'user.name', 'github-actions[bot]'], { cwd: worktree });
    execFileSync('git', ['config', 'user.email', SYNC_EMAIL], { cwd: worktree });
    execFileSync('git', ['add', POLICY_PATH], { cwd: worktree });
    execFileSync('git', ['commit', '-m',
      `Contract sync: ${repository}\n\nNew digest: ${newDigest}\n`
      + `Contract verified against the live production database and accepted by the central release policy.${signLine()}`],
    { cwd: worktree });
    execFileSync('git', ['push', 'origin', branch], { cwd: worktree, stdio: 'pipe' });
    const prBody = `Automated contract sync for \`${repository}\`.\n\n`
      + `New digest: \`${newDigest}\`\n\n`
      + `The contract was verified against the live production database (${PROJECT}) and `
      + `accepted by the central release policy before this pull request was opened.`
      + signLine();
    const prOutput = command(['pr', 'create', '--repo', CANONICAL, '--title', `Contract sync: ${repository}`,
      '--body', prBody, '--base', 'main', '--head', branch]);
    const prNumber = prOutput.match(/pull\/(\d+)/)?.[1];
    if (!prNumber) throw Error('PR creation did not return a number');
    return Number(prNumber);
  } finally {
    try { rmSync(worktree, { recursive: true, force: true }); } catch { /* runner temp */ }
    try { execFileSync('git', ['worktree', 'prune'], { stdio: 'pipe' }); } catch { /* best effort */ }
  }
}

// Merge only when green. This repository merges through its merge queue: a
// plain `gh pr merge` enqueues the pull request and the queue lands it once its
// merge-group checks are green. Strategy flags (--squash) and --admin are
// refused while the queue is enabled, and a refused enqueue throws — the PR
// then stays open and is resumed on a later run, never merged unproven.
export function mergeWhenGreen(prNumber, headSha, run = command) {
  const headArgs = headSha ? ['--match-head-commit', headSha] : [];
  try {
    run(['pr', 'merge', String(prNumber), '--repo', CANONICAL, '--auto', ...headArgs]);
    return 'auto-merge queued; merges when required checks are green';
  } catch {
    run(['pr', 'checks', String(prNumber), '--repo', CANONICAL, '--watch', '--fail-fast', '--interval', '15'],
      { timeout: 10 * 60_000 });
    run(['pr', 'merge', String(prNumber), '--repo', CANONICAL, ...headArgs]);
    return 'merged after reported checks were green';
  }
}

// If a previous run left an open contract-update PR, finish it when green
// instead of stalling forever behind the idempotency skip.
function resumeOpenPR(prNumber, fx = {}, headSha) {
  const merge = fx.mergeWhenGreen ?? mergeWhenGreen;
  try {
    return { status: 'pr-resumed', pr: prNumber, merge: merge(prNumber, headSha) };
  } catch (error) {
    return { status: 'pr-open', pr: prNumber, reason: `not merged yet: ${error.message}` };
  }
}

export async function syncApp(app, policy, io = {}) {
  const fx = {
    fetchManifest: io.fetchManifest ?? fetchManifest,
    readProduction: io.readProduction ?? readProduction,
    findOpenPR: io.findOpenPR ?? findOpenPR,
    readPRPolicy: io.readPRPolicy ?? readPRPolicy,
    findOpenIssue: io.findOpenIssue ?? findOpenIssue,
    openIssue: io.openIssue ?? openIssue,
    createContractPR: io.createContractPR ?? createContractPR,
    closeSyncIssues: io.closeSyncIssues ?? closeSyncIssues,
    onlySyncCommits: io.onlySyncCommits ?? onlySyncCommits,
    retirePR: io.retirePR ?? retirePR,
    mergeWhenGreen: io.mergeWhenGreen ?? mergeWhenGreen,
    resumeOpenPR: io.resumeOpenPR ?? ((pr, head) => resumeOpenPR(pr, fx, head)),
  };

  let manifest;
  try {
    manifest = fx.fetchManifest(app.repository, policy.manifest_path);
  } catch (error) {
    const number = fx.openIssue(
      `Contract sync could not verify: ${app.repository} develop unknown`,
      unreachableBody(app.repository, null, `manifest fetch failed: ${error.message}`));
    return { repository: app.repository, status: 'could-not-verify', reason: error.message, issue: number ?? undefined };
  }

  let digest;
  try {
    digest = manifestDigest({ ...manifest, requirements: [] });
  } catch (error) {
    const number = fx.openIssue(
      `Contract sync: ${app.repository} develop invalid-manifest`,
      invalidManifestBody(app.repository, app.contract_manifest_sha256, error.message));
    return { repository: app.repository, status: 'issue-created', reason: error.message, issue: number ?? undefined };
  }

  if (digest === app.contract_manifest_sha256) {
    fx.closeSyncIssues(app.repository, 'The contract matches the central policy again.');
    return { repository: app.repository, status: 'in-sync', digest };
  }

  console.log(`Contract mismatch: ${app.repository} expected=${app.contract_manifest_sha256} actual=${digest}`);

  let existingPR = fx.findOpenPR(app.repository), stalePR = null;
  if (existingPR) {
    const prPolicy = fx.readPRPolicy(existingPR);
    const prApp = prPolicy.repositories.find(row => row.repository === app.repository);
    // Checked first: work this sync did not make is never merged or replaced by it.
    if (!fx.onlySyncCommits(existingPR)) {
      const title = `Contract sync needs a decision: ${app.repository}`;
      const number = fx.openIssue(title, `Pull request ${existingPR.number} holds a contract of \`${app.repository}\` and commits `
        + `this sync did not make, so it was left untouched. Merge or close it; the sync then continues by itself.`
        + routingBlock('repo-maintenance', 'repo-maintenance') + signLine());
      return { repository: app.repository, status: 'pr-open', pr: existingPR.number, issue: number ?? undefined,
        reason: 'Open PR holds commits made by someone else' };
    } else if (prApp?.contract_manifest_sha256 === digest) releasePolicy(manifest, prPolicy);
    else [stalePR, existingPR] = [existingPR, null];
  }
  // An open issue never stops the retry: what it reports may have been cured.

  // Central policy allow-lists (schemas, roles, required baseline sources) are
  // enforced here exactly as the readiness observer enforces them, so a digest
  // that would half-update the reviewed policy is refused before any PR
  // (issue #6110 finding 2).
  try {
    releasePolicy(manifest, buildPolicyUpdate(policy, app.repository, digest));
  } catch (error) {
    error.refused = true;
    const number = fx.openIssue(
      `Contract sync: ${app.repository} develop ${digest.slice(0, 12)}`,
      mismatchBody(app.repository, app.contract_manifest_sha256, digest, error.message));
    return { repository: app.repository, status: 'issue-created', reason: error.message, issue: number ?? undefined };
  }

  let rows;
  try {
    rows = await fx.readProduction(productionCatalogQuery(manifest.contracts));
  } catch (error) {
    const number = fx.openIssue(
      `Contract sync could not verify: ${app.repository} develop ${digest.slice(0, 12)}`,
      unreachableBody(app.repository, digest, `production catalog query failed: ${error.message}`));
    return { repository: app.repository, status: 'could-not-verify', reason: error.message, issue: number ?? undefined };
  }

  try {
    verifyCatalogProof(manifest.contracts, rows[0]?.production_catalog_proof);
  } catch (error) {
    const kind = classifyVerificationError(error);
    const reason = Array.isArray(error?.failures)
      ? `production catalog requirements failed: ${JSON.stringify(error.failures)}`
      : error.message;
    const number = fx.openIssue(
      kind === 'refused'
        ? `Contract sync: ${app.repository} develop ${digest.slice(0, 12)}`
        : `Contract sync could not verify: ${app.repository} develop ${digest.slice(0, 12)}`,
      kind === 'refused'
        ? mismatchBody(app.repository, app.contract_manifest_sha256, digest, reason)
        : unreachableBody(app.repository, digest, `catalog proof could not be verified: ${reason}`));
    return { repository: app.repository, status: kind === 'refused' ? 'issue-created' : 'could-not-verify',
      reason, issue: number ?? undefined };
  }

  const accepted = pr => fx.closeSyncIssues(app.repository, `The contract now passes every check. Pull request ${pr} carries it.`);
  if (existingPR) {
    accepted(existingPR.number);
    return fx.resumeOpenPR(existingPR.number, existingPR.head.sha);
  }

  const prNumber = fx.createContractPR(app.repository, digest, manifest);
  if (stalePR) fx.retirePR(stalePR, prNumber);
  accepted(prNumber);
  const merge = fx.mergeWhenGreen(prNumber);
  return { repository: app.repository, status: 'pr-merged', pr: prNumber, digest, merge };
}

export async function runSync(policy, io = {}) {
  const results = [];
  for (const app of policy.repositories) {
    try {
      results.push(await syncApp(app, policy, io));
    } catch (error) {
      // One application's failure never stops the others (issue #6110 finding 3).
      results.push({ repository: app.repository, status: 'error', reason: error.message });
    }
  }
  return results;
}

async function main() {
  const policy = JSON.parse(readFileSync(POLICY_PATH, 'utf8'));
  const results = await runSync(policy);
  console.log(JSON.stringify(results, null, 2));
  if (results.some(r => r.status === 'error')) process.exitCode = 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => {
    console.error('Contract sync failed:', error);
    process.exitCode = 1;
  });
}
