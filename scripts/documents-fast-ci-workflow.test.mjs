// Trusted pure-prose fast CI route (issue #3383): workflow integration.
//
// The classifier is only safe if the workflow that runs it is base-trusted and
// fails closed. These tests assert that shape. They fail if the route workflow
// ever checks out or executes the pull request head, if it publishes a status
// that could be mistaken for a merge authorization (issue #3505), or if any
// required engineering suite can be skipped without a proven pure-prose
// inventory.
import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const read = (name) => readFileSync(fileURLToPath(new URL(`../.github/workflows/${name}`, import.meta.url)), 'utf8').replace(/\r\n/g, '\n')

const tools = read('tools-offline-tests.yml')
const promotion = read('coldlion-promotion-contract-tests.yml')
const dbtests = read('database-contract-tests.yml')
const route = readFileSync(fileURLToPath(new URL('./ci-prose-route.sh', import.meta.url)), 'utf8').replace(/\r\n/g, '\n')
const ROUTE_STEP = '        id: route\n        env:\n          BASE_SHA: ${{ github.event.pull_request.base.sha || github.event.merge_group.base_sha || github.event.before }}\n' +
  '          HEAD_SHA: ${{ github.event.pull_request.head.sha || github.event.merge_group.head_sha || github.sha }}\n        run: bash scripts/ci-prose-route.sh\n'

test('no workflow references the always-empty dotted merge_group SHA fields', () => {
  // github.event.merge_group carries base_sha and head_sha. The dotted forms
  // (merge_group.base.sha / merge_group.head.sha) do not exist: they evaluate
  // to the empty string, which is how every merge-queue entry silently took
  // the full engineering path for prose-only changes -- and how the route
  // workflow's "trusted base" checkout fell through to the untrusted group
  // head (#4960). Ban the shape outright so it cannot come back by symmetry
  // with pull_request.base.sha.
  for (const [name, text] of [['tools-offline-tests.yml', tools], ['coldlion-promotion-contract-tests.yml', promotion], ['database-contract-tests.yml', dbtests]]) {
    assert.doesNotMatch(text, /merge_group\.(?:base|head)\.sha\b/, `${name} must use merge_group.base_sha/head_sha, never the dotted always-empty forms`)
  }
})

// ---------------------------------------------------------------------------
// Engineering-suite skip wiring
// ---------------------------------------------------------------------------

// The exact required-context names from the branch-protection mirror. A rename
// of these strings is a branch-protection change and must fail here (review M2).
const REQUIRED_CONTEXTS = {
  'tools-offline-tests.yml': 'Tools offline tests',
  'coldlion-promotion-contract-tests.yml': 'Promotion contract tests (offline)',
}
const mirror = JSON.parse(readFileSync(fileURLToPath(new URL('../docs/verification/main-required-status-checks.json', import.meta.url)), 'utf8'))

for (const [name, text] of [['tools-offline-tests.yml', tools], ['coldlion-promotion-contract-tests.yml', promotion]]) {
  test(`${name} skips its engineering suite only on a proven pure-prose route`, () => {
    // The skip decision is produced by the trusted classifier, not by a paths
    // filter or a head-authored expression. Pin the actual invocation: a
    // comment mention of the classifier proves nothing (review M2).
    assert.ok(text.includes(ROUTE_STEP), `${name} must decide its route with the shared script`)
    assert.match(route, /node "\$scratch\/scripts\/check-documents-ci-route\.mjs"/, `${name} must invoke the base-extracted route classifier`)
    // Fail closed: an absent classifier or an unreadable inventory takes the
    // full path. The wiring must be able to write a non-pure-prose decision.
    assert.match(route, /pure_prose=false/, `${name} must be able to refuse the fast route`)
    assert.match(route, /pure_prose=true/, `${name} must record a proven fast route`)
    // The classifier is extracted from the protected base tree so a head cannot
    // rewrite its own grader.
    assert.match(route, /git archive "\$BASE_SHA" scripts\/check-documents-ci-route\.mjs/, `${name} must extract the classifier from the protected base`)
    assert.match(route, /scratch=/, `${name} must run the classifier outside the working tree`)
    // Required context name is unchanged: the skip must not rename the job.
    // Pin the exact context string as the name expression's default branch --
    // merely finding `name: ${` would pass a rename of the context itself.
    const context = REQUIRED_CONTEXTS[name]
    assert.ok(context, `no required context pinned for ${name}`)
    assert.ok(
      text.includes(`|| '${context}'`) || new RegExp(`^ {4}name: ${context.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm').test(text),
      `${name} must keep its stable required-context job name "${context}"`,
    )
    assert.ok(Array.isArray(mirror.contexts) && mirror.contexts.includes(context), `required-context mirror no longer lists "${context}"`)
    // A skipped suite must leave a visible signal on the check itself (review L3).
    assert.match(route, /::notice::/, `${name} must annotate the check when the suite is skipped`)
  })

  test(`${name} does not gain a paths filter or a weakened required context`, () => {
    const onBlock = /^on:\n([\s\S]*?)^\w/m.exec(text)?.[1] ?? ''
    assert.ok(!/^ {4}paths(-ignore)?:/m.test(onBlock), `${name} must not gain a paths filter`)
    assert.doesNotMatch(text, /continue-on-error:\s*true/, `${name} must not soften a failure into a warning`)
  })
}

test('the route-safety suites are invoked by the offline workflow', () => {
  // Review H1/M1: the classifier negative tests and these workflow-shape tests
  // must gate the required "Tools offline tests" context. A PR that deletes or
  // weakens them has to fail a required check to merge.
  assert.match(tools, /node --test scripts\/check-documents-ci-route\.test\.mjs scripts\/documents-fast-ci-workflow\.test\.mjs/, 'tools-offline-tests.yml must run both route-safety suites')
  assert.match(tools, /Route-safety test file is absent/, 'tools-offline-tests.yml must refuse to run without the route-safety suites')
})

// ---------------------------------------------------------------------------
// Queue and post-merge coverage (#4960): the skip must not evaporate the
// moment a proven pure-prose change leaves the pull-request event. A one-file
// handoff note merged 2026-10-28 (#4957) skipped the PR-side suite in 24
// seconds and then paid the FULL ephemeral-database suite twice -- once in the
// merge queue and once on the push to main. These assertions keep every event
// that can run a heavy suite deciding applicability first, and they run inside
// a deliberately unskippable route-safety suite, so removing the coverage
// again must fail a required check.
// ---------------------------------------------------------------------------

test('database-contract-tests.yml decides applicability on every event it runs on', () => {
  const classifyBlock = dbtests.slice(dbtests.indexOf('  classify:'), dbtests.indexOf('  contract-tests:'))
  // The classify job itself must carry no event guard: pull_request, merge_group,
  // push and workflow_dispatch all get a decision.
  assert.doesNotMatch(classifyBlock, /\bif:/, 'the classify job must run on every event; no event guard inside the job')
  // merge_group resolves its one queued PR through the queue contract, exactly
  // as pr-guards.yml does, and asks the same trusted policy.
  assert.match(classifyBlock, /merge-queue-contract\.mjs --resolve-queue-pr/, 'merge_group must resolve its queued pull request before classifying')
  // push has no pull request: it proves its own before..sha range with the
  // trusted inventory classifier from the trusted pushed main tree.
  assert.match(classifyBlock, /check-documents-ci-route\.mjs/, 'push must prove its range with the trusted inventory classifier')
  assert.match(classifyBlock, /github\.event\.before/, 'the push range starts at the previous main tip')
  // And no suite step may bypass the decision by event type: the decision alone
  // gates the steps, and an unreadable decision refuses instead of skipping.
  assert.doesNotMatch(dbtests, /github\.event_name != 'pull_request' \|\|/, 'no step may bypass the applicability decision by event type')
  assert.match(dbtests, /if: needs\.classify\.result != 'success'/, 'an unreadable applicability decision must refuse, on every event')
})

for (const [name, text] of [['tools-offline-tests.yml', tools], ['coldlion-promotion-contract-tests.yml', promotion]]) {
  test(`${name} classifies the merge queue and the push to main, not only pull requests`, () => {
    // The queue fields are base_sha/head_sha (the dotted forms are banned
    // above) and the push range is the previous main tip and the pushed
    // commit, so a proven pure-prose change skips the engineering suites on
    // every event that can run them.
    assert.match(text, /BASE_SHA: \$\{\{ github\.event\.pull_request\.base\.sha \|\| github\.event\.merge_group\.base_sha \|\| github\.event\.before \}\}/, `${name} must wire the queue base and the push previous tip`)
    assert.match(text, /HEAD_SHA: \$\{\{ github\.event\.pull_request\.head\.sha \|\| github\.event\.merge_group\.head_sha \|\| github\.sha \}\}/, `${name} must wire the queue head and the pushed commit`)
  })
}

test('the prose route uses the strict document rules, and every heavy job it covers skips on them', () => {
  const classifier = readFileSync(fileURLToPath(new URL('../scripts/lib/documents-only-change.mjs', import.meta.url)), 'utf8')
  assert.match(classifier, /RULEBOOK_BASENAMES = new Set\(\['agents\.md', 'claude\.md'\]\)/)
  assert.match(classifier, /DOCUMENT_EXTENSIONS = new Set\(\['\.md', '\.markdown', '\.txt', '\.rst'\]\)/)
  assert.match(classifier, /PROSE_FILE_MODE = '100644'/)
  for (const job of ['curation-sql', 'semantic-anchor-drills']) {
    const body = tools.split(`\n  ${job}:\n`)[1].split(/\n {2}[\w-]+:\n/)[0]
    const [before, after] = body.split(ROUTE_STEP)
    assert.doesNotMatch(before, /^ {8}run:/m, job)
    const steps = after.match(/^ {6}- name: .*$/gm)
    assert.equal(after.match(/^ {8}if: steps\.route\.outputs\.pure_prose != 'true'$/gm)?.length, steps.length, job)
  }
})

test('each ColdLion promotion test runs in one workflow, and both workflows start on the same events', () => {
  const events = (text) => /^on:\n([\s\S]*?)^\w/m.exec(text)[1].match(/^ {2}\w+:/gm).sort()
  assert.deepEqual(events(tools), events(promotion))
  const named = [...new Set(promotion.match(/tools\/[a-z0-9-]+\.test\.mjs/g))]
  assert.ok(named.length > 4)
  for (const file of named) assert.ok(existsSync(new URL(`../${file}`, import.meta.url)), `${file} is named but absent`)
  assert.match(tools, /comm -23 [^\n]*tools\/\*\.test\.mjs[\s\S]{0,120}coldlion-promotion-contract-tests\.yml/)
})
