import test from 'node:test'
import assert from 'node:assert/strict'
import { compareOnMain, renamedCommit, renamedMainCommits } from './renamed-main-commits.mjs'

const [OLD, NEW, MAIN, OLDMAIN] = ['a', 'b', 'c', 'd'].map((x) => x.repeat(40))
const ahead = { status: 'ahead', behind_by: 0 }, diverged = { status: 'diverged', behind_by: 4 }
const reader = (contained, calls = []) => (b, h) => { calls.push([b, h]); return contained.some(([x, y]) => x === b && y === h) ? ahead : diverged }

test('a commit that is on main needs no list entry', () => {
  const calls = []
  assert.equal(compareOnMain(reader([[OLD, MAIN]], calls), OLD, MAIN, {}), ahead)
  assert.equal(calls.length, 1)
})
test('an old id passes only through its exact entry, with either side renamed', () => {
  assert.equal(compareOnMain(reader([[NEW, MAIN]]), OLD, MAIN, { [OLD]: NEW }), ahead)
  assert.equal(compareOnMain(reader([[NEW, MAIN]]), OLD, OLDMAIN, { [OLD]: NEW, [OLDMAIN]: MAIN }), ahead)
  assert.equal(compareOnMain(reader([[NEW, MAIN]]), OLD, MAIN, {}), diverged)
})
test('an entry whose new id is not on main is still refused', () => {
  assert.equal(compareOnMain(reader([]), OLD, MAIN, { [OLD]: NEW }), diverged)
})
test('an unreadable comparison stays an error unless the renamed pair is proven', () => {
  const gone = (b) => { if (b === OLD) throw new Error('HTTP 404'); return ahead }
  assert.equal(compareOnMain(gone, OLD, MAIN, { [OLD]: NEW }), ahead)
  assert.throws(() => compareOnMain(gone, OLD, MAIN, {}), /404/)
})
test('the committed list is exact and one-to-one', () => {
  const map = renamedMainCommits()
  assert.ok(Object.keys(map).length > 4000)
  assert.equal(new Set(Object.values(map)).size, Object.keys(map).length)
})

test('files at an old id are read at its new id, only in shared-db', () => {
  assert.equal(renamedCommit('popcre/shared-db', OLD, { [OLD]: NEW }), NEW)
  assert.equal(renamedCommit('popcre/shared-db', MAIN, { [OLD]: NEW }), MAIN)
  assert.equal(renamedCommit('popcre/designflow-bff', OLD, { [OLD]: NEW }), OLD)
})
