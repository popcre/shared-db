#!/usr/bin/env node
// Every `uses:` in a workflow or local action must name a full 40-character
// commit, with the release it came from in a trailing comment (#8182).
// A label such as `v4` can be moved by its publisher at any time, and these
// jobs run beside production database credentials.
// Local references (`./...`) follow this repository's own commit.
//
// Run: node scripts/check-action-pins.mjs [.github directory]
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const PINNED = /^[\w.-]+\/[\w./-]+@[0-9a-f]{40}\s+#\s*\S+/

/** Problems in one file's text, as `{ line, value }`. */
export function unpinnedReferences(text) {
  const problems = []
  text.split(/\r?\n/).forEach((raw, index) => {
    const found = raw.match(/^\s*(?:-\s+)?["']?uses["']?\s*:\s*(.*)$/) ?? raw.match(/^\s*(?:-\s+)?\{.*?\buses["']?\s*:\s*(.*)$/)
    if (!found) return
    const value = found[1].trim()
    if (/^["']?\.\//.test(value)) return
    if (!PINNED.test(value)) problems.push({ line: index + 1, value })
  })
  return problems
}

export function workflowFiles(root) {
  return fs.readdirSync(root, { recursive: true })
    .map((name) => path.join(root, name))
    .filter((name) => /\.ya?ml$/.test(name) && /[\\/](workflows|actions)[\\/]/.test(name))
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const files = workflowFiles(process.argv[2] ?? '.github')
  if (files.length === 0) {
    console.error('check-action-pins: no workflow files found; refusing a vacuous pass')
    process.exit(1)
  }
  const problems = files.flatMap((file) => unpinnedReferences(fs.readFileSync(file, 'utf8')).map((p) => `${file}:${p.line}: ${p.value}`))
  if (problems.length > 0) {
    console.error(`check-action-pins: use a full commit plus a version comment, e.g. owner/action@<40 hex> # v1.2.3\n${problems.join('\n')}`)
    process.exit(1)
  }
  console.log(`check-action-pins: OK (${files.length} files)`)
}
