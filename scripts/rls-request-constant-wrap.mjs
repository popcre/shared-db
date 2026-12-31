#!/usr/bin/env node
// Issue #8160 step 2: turn live row-level rules that call a request-constant
// helper for every row into rules that call it once per query.
//
//   node scripts/rls-request-constant-wrap.mjs policies.json --schema core [--sql]
//
// policies.json is the output of docs/verification/rls-initplan/8160/live-policies.sql:
// [{ s: schema, t: table, p: policy, cmd, q: using text, w: with-check text }]
//
// Only a whole helper call whose arguments are all constants is wrapped. A call
// that receives a row's column is reported as excluded and never rewritten.
// Wrapped plus excluded must equal the number of rules that call any function
// outside a sub-select; otherwise the command fails.
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const HELPERS = ['has_role', 'has_any_role', 'has_app_access', 'has_explicit_app_access', 'current_profile_id'];
const HELPER_AT = new RegExp(`app\\.(?:${HELPERS.join('|')})\\(`, 'y');
const FUNCTION_AT = /(?:[a-z_][a-z0-9_]*\.)?[a-z_][a-z0-9_]*\(/iy;
const SUBSELECT_AT = /\(\s*SELECT\b/iy;
// Built-in expression syntax and pure functions; they read no helper.
const BUILTINS = new Set(['lower(', 'coalesce(', 'any(', 'all(', 'and(', 'or(', 'not(', 'numeric(', 'exists(']);

const matchAt = (re, text, i) => { re.lastIndex = i; return re.exec(text); };

function literalEnd(text, start) {
  let i = start + 1;
  while (i < text.length) {
    if (text[i] !== "'") i += 1;
    else if (text[i + 1] === "'") i += 2;
    else return i;
  }
  throw new Error(`unterminated literal: ${text}`);
}

function closing(text, open) {
  let depth = 0;
  for (let i = open; i < text.length; i += 1) {
    if (text[i] === "'") i = literalEnd(text, i);
    else if (text[i] === '(') depth += 1;
    else if (text[i] === ')') {
      depth -= 1;
      if (depth === 0) return i;
    }
  }
  throw new Error(`unbalanced expression: ${text}`);
}

// Constants are literals, casts of them and ARRAY[...] of them.
export function constantArguments(args) {
  const rest = args
    .replace(/'(?:[^']|'')*'/g, ' ')
    .replace(/::\s*(?:"[^"]+"|[a-z_][a-z0-9_]*)(?:\.(?:"[^"]+"|[a-z_][a-z0-9_]*))?(?:\[\])?/gi, ' ')
    .replace(/\b(?:ARRAY|NULL|true|false)\b/gi, ' ');
  return !/[a-z_"$]/i.test(rest);
}

export function wrapExpression(expression) {
  const result = { text: expression, wrapped: [], rowDependent: [], other: [] };
  if (expression == null) return result;
  let out = '';
  let i = 0;
  const copyTo = (end) => { out += expression.slice(i, end + 1); i = end + 1; };
  while (i < expression.length) {
    if (expression[i] === "'") { copyTo(literalEnd(expression, i)); continue; }
    if (matchAt(SUBSELECT_AT, expression, i)) { copyTo(closing(expression, i)); continue; }
    const boundary = i === 0 || !/[A-Za-z0-9_.]/.test(expression[i - 1]);
    const helper = boundary && matchAt(HELPER_AT, expression, i);
    if (helper) {
      const open = i + helper[0].length - 1;
      const end = closing(expression, open);
      const call = expression.slice(i, end + 1);
      if (constantArguments(expression.slice(open + 1, end))) {
        result.wrapped.push(call);
        out += `(select ${call})`;
      } else {
        result.rowDependent.push(call);
        out += call;
      }
      i = end + 1;
      continue;
    }
    const other = boundary && matchAt(FUNCTION_AT, expression, i);
    if (other && !BUILTINS.has(other[0].toLowerCase())) result.other.push(other[0].slice(0, -1));
    copyTo(i);
  }
  result.text = out;
  return result;
}

export function planSchema(policies, schema) {
  const inSchema = policies.filter((policy) => policy.s === schema);
  const wrapped = [];
  const excluded = [];
  let calling = 0;
  for (const policy of inSchema) {
    const using = wrapExpression(policy.q);
    const check = wrapExpression(policy.w);
    const calls = using.wrapped.length + check.wrapped.length;
    const rowDependent = [...using.rowDependent, ...check.rowDependent];
    const other = [...new Set([...using.other, ...check.other])];
    if (calls + rowDependent.length + other.length === 0) continue;
    calling += 1;
    if (calls > 0) wrapped.push({ ...policy, newQ: using.text, newW: check.text, rowDependent });
    else {
      const reason = rowDependent.length ? 'helper receives a row column' : `no unwrapped role helper; calls ${other.join(', ')}`;
      excluded.push({ s: policy.s, t: policy.t, p: policy.p, reason });
    }
  }
  if (wrapped.length + excluded.length !== calling) throw new Error(`${schema}: ${wrapped.length} + ${excluded.length} != ${calling}`);
  return { schema, total: inSchema.length, calling, wrapped, excluded };
}

const ident = (name) => (/^[a-z_][a-z0-9_]*$/.test(name) ? name : `"${name.replaceAll('"', '""')}"`);

export function alterStatement(policy) {
  const parts = [`alter policy ${ident(policy.p)} on ${policy.s}.${ident(policy.t)}`];
  if (policy.newQ != null) parts.push(`  using (${policy.newQ})`);
  if (policy.newW != null) parts.push(`  with check (${policy.newW})`);
  return `${parts.join('\n')};`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [file, ...flags] = process.argv.slice(2);
  const at = flags.indexOf('--schema');
  const schema = at < 0 ? undefined : flags[at + 1];
  if (!file || !schema) {
    console.error('usage: rls-request-constant-wrap.mjs policies.json --schema NAME [--sql]');
    process.exit(2);
  }
  const plan = planSchema(JSON.parse(readFileSync(file, 'utf8')), schema);
  if (flags.includes('--sql')) console.log(plan.wrapped.map(alterStatement).join('\n'));
  else {
    console.log(`${schema}: ${plan.total} rules, ${plan.calling} call a function per row = ${plan.wrapped.length} wrapped + ${plan.excluded.length} excluded`);
    for (const row of plan.excluded) console.log(`excluded ${row.s}.${row.t} / ${row.p}: ${row.reason}`);
    for (const row of plan.wrapped.filter((item) => item.rowDependent.length)) {
      console.log(`left unwrapped inside ${row.s}.${row.t} / ${row.p}: ${row.rowDependent.join(', ')}`);
    }
  }
}
