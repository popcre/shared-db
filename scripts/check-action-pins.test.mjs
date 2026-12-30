import test from 'node:test'
import assert from 'node:assert/strict'
import { unpinnedReferences, workflowFiles } from './check-action-pins.mjs'
import fs from 'node:fs'

const SHA = 'a'.repeat(40)

test('actions_pinned_to_commit: every reference in this repository is an exact commit', () => {
  const files = workflowFiles('.github')
  assert.ok(files.length > 20)
  for (const file of files) assert.deepEqual(unpinnedReferences(fs.readFileSync(file, 'utf8')), [], file)
})

test('movable labels, short commits, missing references and missing comments are refused', () => {
  for (const value of ['actions/checkout@v4', 'actions/checkout@main # main', `a/b@${SHA.slice(1)} # v1`, 'a/b', `a/b@${SHA}`, `"a/b@v1"`, 'docker://alpine:3']) {
    assert.equal(unpinnedReferences(`      - uses: ${value}\n`).length, 1, value)
    assert.equal(unpinnedReferences(`      - name: x\r\n        uses: ${value}\r\n`)[0].line, 2, value)
  }
  assert.equal(unpinnedReferences('      - {name: x, uses: a/b@v1}\n').length, 1)
  assert.equal(unpinnedReferences('    steps: [{uses: a/b@v1}]\n').length, 1)
  assert.equal(unpinnedReferences('      - "uses": a/b@v1\n').length, 1)
})

test('exact commits and local references pass', () => {
  assert.deepEqual(unpinnedReferences(`- uses: a/b/c@${SHA} # v1.2.3\n- uses: ./.github/actions/x\n    uses: ./.github/workflows/y.yml\n`), [])
})
