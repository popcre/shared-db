import test from 'node:test';
import assert from 'node:assert/strict';
import { alterStatement, constantArguments, planSchema, wrapExpression } from './rls-request-constant-wrap.mjs';

const ADMIN = "app.has_role('administrator'::app.app_role)";

test('constant helper calls are wrapped whole, one by one', () => {
  assert.equal(wrapExpression(ADMIN).text, `(select ${ADMIN})`);
  assert.equal(
    wrapExpression(`((profile_id = app.current_profile_id()) OR ${ADMIN})`).text,
    `((profile_id = (select app.current_profile_id())) OR (select ${ADMIN}))`,
  );
  const any = "app.has_any_role(ARRAY['administrator'::app.app_role, 'sales'::app.app_role])";
  assert.equal(
    wrapExpression(`(${any} AND (ocr_status = 'pending'::text))`).text,
    `((select ${any}) AND (ocr_status = 'pending'::text))`,
  );
});

test('row-dependent helper calls are never wrapped', () => {
  for (const call of [
    'app.has_role(required_role)',
    "app.has_role((metadata ->> 'role'::text)::app.app_role)",
    'app.has_app_access(t.app)',
    "app.has_any_role(ARRAY['sales'::app.app_role, owner_role])",
    'app.has_role("Role")',
  ]) {
    const result = wrapExpression(`(${call} OR ${ADMIN})`);
    assert.deepEqual(result.rowDependent, [call]);
    assert.equal(result.text, `(${call} OR (select ${ADMIN}))`);
  }
  assert.equal(constantArguments("'administrator'::app.app_role"), true);
  assert.equal(constantArguments(''), true);
  assert.equal(constantArguments('role_name'), false);
});

test('already wrapped calls and look-alike text are left alone', () => {
  for (const text of [
    `( SELECT ${ADMIN} AS has_role)`,
    `( SELECT (app.has_app_access('pm'::app.app_name) OR ${ADMIN}))`,
    "(note = 'app.has_role(x)'::text)",
    'true',
  ]) {
    const result = wrapExpression(text);
    assert.equal(result.text, text);
    assert.equal(result.wrapped.length, 0);
  }
});

test('wrapping twice changes nothing', () => {
  const once = wrapExpression(`(${ADMIN} OR (id = app.current_profile_id()))`).text;
  assert.equal(wrapExpression(once).text, once);
});

test('wrapped plus excluded accounts for every rule that calls a function', () => {
  const plan = planSchema([
    { s: 'x', t: 'a', p: 'one', q: ADMIN, w: ADMIN },
    { s: 'x', t: 'a', p: 'two', q: 'app.has_role(role_name)', w: null },
    { s: 'x', t: 'a', p: 'three', q: "((auth.jwt() ->> 'email'::text) = 'a'::text)", w: null },
    { s: 'x', t: 'a', p: 'four', q: 'true', w: null },
    { s: 'y', t: 'a', p: 'other schema', q: ADMIN, w: null },
  ], 'x');
  assert.deepEqual([plan.total, plan.calling, plan.wrapped.length, plan.excluded.length], [4, 3, 1, 2]);
  assert.match(
    alterStatement(plan.wrapped[0]),
    /^alter policy one on x\.a\n {2}using \(\(select .*\)\)\n {2}with check \(\(select .*\)\);$/,
  );
});
