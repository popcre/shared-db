// Behavioural test of the item, SKU and prepack loads (#8158 step 4) against an isolated
// PostgreSQL, set up like coldlion-item-slot-gate-pg.test.mjs. An unchanged xmin proves a row was
// not rewritten. The complete_load view is the migration's own text.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

import { buildMasterLoadSql } from "./coldlion-landing/lib/load-masters.mjs";
import { ITEM_SPECS } from "./coldlion-landing/lib/master-specs.mjs";
import { projectCurrentRows } from "./coldlion-landing/lib/project-masters.mjs";
import { PREPACK_DETAIL_SPEC, buildPrepackLoadSql, buildReconcileSql, projectPrepackRows } from "./coldlion-landing/lib/prepack-detail.mjs";

const container = process.env.COLDLION_WRITER_TEST_CONTAINER;
const dsn = process.env.COLDLION_WRITER_TEST_DSN;
const skip = !container && !dsn;
const DB = "coldlion_presence_test";

function psql(sql, db = DB) {
  const args = ["-X", "-d", dsn ? `${dsn}/${db}` : db, "-v", "ON_ERROR_STOP=1", "-qAt", "-F", "|"];
  const r = container
    ? spawnSync("docker", ["exec", "-i", container, "psql", "-U", "postgres", ...args], { input: sql, encoding: "utf8" })
    : spawnSync("psql", args, { input: sql, encoding: "utf8" });
  if (r.status !== 0) throw new Error(`psql failed: ${r.stderr}`);
  return r.stdout.replaceAll("\r", "").trim();
}

const PG = { text: "text", keytext: "text", num: "numeric", int: "integer", date: "date", ts: "timestamptz" };
const table = (name, spec, extra = "") => `create table coldlion.${name} (
  ${spec.fields.map((x) => `${x.column} ${PG[x.type]}`).join(", ")}, run_id uuid not null references coldlion.sync_run(id),
  fetched_at timestamptz not null, source_hash text not null, first_seen_at timestamptz not null, last_seen_at timestamptz not null${extra},
  primary key (${spec.key.join(", ")}), check (last_seen_at >= first_seen_at));`;
const migration = readFileSync("supabase/migrations/20261228184752_coldlion_item_presence_marker.sql", "utf8").replaceAll("\r", "");
const viewStart = migration.indexOf("create or replace view coldlion.complete_load");
const VIEW = migration.slice(viewStart, migration.indexOf(";", viewStart) + 1);

const SCHEMA = `
create schema coldlion; create schema extensions; create extension pgcrypto schema extensions;
create table coldlion.sync_run (id uuid primary key, endpoint text not null, company_code text, request_params jsonb, status text,
  requested_by text, started_at timestamptz, finished_at timestamptz, duration_ms integer, http_status integer, body_status integer,
  rows_fetched integer, rows_inserted integer, rows_updated integer, rows_unchanged integer, notes text);
create table coldlion.change_log (table_name text, natural_key jsonb, change_kind text, previous_source_hash text,
  new_source_hash text, previous_raw jsonb, new_raw jsonb, run_id uuid, changed_at timestamptz default clock_timestamp());
create table coldlion.item_merch_group (id uuid primary key default gen_random_uuid(), company_code text not null,
  division_code text not null, item_no text not null, item_pkey text, slot_no smallint not null, mg_code text not null, mg_desc text,
  run_id uuid not null, fetched_at timestamptz not null, source_hash text not null, first_seen_at timestamptz not null, last_seen_at timestamptz not null,
  constraint item_merch_group_slot_identity unique nulls not distinct (company_code, division_code, item_no, item_pkey, slot_no));
${table("item_header", ITEM_SPECS.item_header, ", absent_since timestamptz")}
${table("item_detail", ITEM_SPECS.item_detail, ", absent_since timestamptz")}
${table("prepack_detail", PREPACK_DETAIL_SPEC)}
${VIEW}`;

const COMPANY = "SYN";
const day = (n) => `2026-12-${String(n).padStart(2, "0")}T06:00:00.000Z`;
const start = (n) => `2026-12-${String(n).padStart(2, "0")}T05:00:00.000Z`;
const uuid = (n, kind) => `${String(n).padStart(8, "0")}-1111-4111-8111-11111111111${kind}`;
const value = (type) => ({ num: "1", int: 1, date: "2026-01-02", ts: "2026-01-02T03:04:05Z" }[type] ?? "SYN");

function source(spec, overrides) {
  const row = {};
  for (const field of spec.fields) row[field.api] = value(field.type);
  for (const ignored of spec.ignored ?? []) row[ignored] = null;
  return { ...row, companyCode: COMPANY, divisionCode: "SD001", ...overrides };
}

// `items` maps item number to its description; each item has one SKU.
function load(n, items, { withheld = [], requestParams = { fullSnapshot: true }, details = items } = {}) {
  const one = (name, kind, rows) => {
    const spec = ITEM_SPECS[name], id = uuid(n, kind);
    return { table: name, spec, rows: projectCurrentRows(spec, rows, { runId: id, fetchedAt: day(n) }).rows,
      run: { id, endpoint: spec.endpoint, companyCode: COMPANY, requestParams, requestedBy: "coldlion-landing sync-masters",
        startedAt: start(n), finishedAt: day(n), durationMs: 1, httpStatus: 200, bodyStatus: null, rowsFetched: rows.length } };
  };
  const headers = Object.entries(items).map(([itemNo, itemDesc]) => source(ITEM_SPECS.item_header, { itemNo, itemDesc }));
  const skus = Object.keys(details).map((itemNo) => source(ITEM_SPECS.item_detail, { itemNo, itemPkey: `${itemNo}-1` }));
  const loads = [one("item_header", 1, headers), { ...one("item_detail", 2, skus), withheld }];
  psql(buildMasterLoadSql({ loads, itemSlots: [], affectedItemGrains: [] }));
}

function rows(name) {
  const out = psql(`select item_no, xmin, left(run_id::text, 8)::int, coalesce(to_char(absent_since at time zone 'utc', 'DD'), '-'),
      to_char(last_seen_at at time zone 'utc', 'DD') from coldlion.${name} order by 1`);
  return Object.fromEntries(out.split("\n").filter(Boolean).map((line) => {
    const [item, xmin, run, absent, seen] = line.split("|");
    return [item, { xmin, run: Number(run), absent, seen }];
  }));
}
const written = (before, after) => Object.keys(after).filter((key) => before[key]?.xmin !== after[key].xmin);
const both = () => ({ item_header: rows("item_header"), item_detail: rows("item_detail") });
const logged = () => Number(psql("select count(*) from coldlion.change_log"));
const counts = (n, kind) => psql(`select rows_inserted, rows_updated, rows_unchanged from coldlion.sync_run where id = '${uuid(n, kind)}'`);

const BASE = { A: "Item A", B: "Item B", C: "Item C" };

test.before(() => {
  if (skip) return;
  psql(`drop database if exists ${DB}`, "postgres");
  psql(`create database ${DB}`, "postgres");
  psql(SCHEMA);
});
test.beforeEach(() => {
  if (skip) return;
  psql("truncate coldlion.sync_run, coldlion.change_log, coldlion.item_header, coldlion.item_detail, coldlion.prepack_detail");
  load(1, BASE);
});

test("identical snapshot writes no item or SKU rows, and the run still counts them", { skip }, () => {
  const before = both(), log = logged();
  load(2, BASE);
  assert.deepEqual(both(), before);
  assert.equal(logged(), log);
  assert.equal(counts(2, 1), "0|0|3");
  assert.equal(counts(2, 2), "0|0|3");
  assert.equal(psql("select to_char(items_at at time zone 'utc','DD') || to_char(item_details_at at time zone 'utc','DD') from coldlion.complete_load"), "0202");
});

test("a changed item updates exactly one row", { skip }, () => {
  const before = both(), log = logged();
  load(2, { ...BASE, B: "Item B2" });
  const after = both();
  assert.deepEqual(written(before.item_header, after.item_header), ["B"]);
  assert.deepEqual(written(before.item_detail, after.item_detail), []);
  assert.equal(after.item_header.B.run, 2);
  assert.equal(logged(), log + 1);
});

test("an absent item is marked once, dated by the load that last had it, and cleared when it returns", { skip }, () => {
  load(2, BASE);
  const before = both(), log = logged();
  load(3, { A: "Item A", B: "Item B" });
  const gone = both();
  for (const name of ["item_header", "item_detail"]) {
    assert.deepEqual(written(before[name], gone[name]), ["C"]);
    assert.deepEqual([gone[name].C.absent, gone[name].C.seen], ["03", "02"]);
  }
  load(4, { A: "Item A", B: "Item B" });
  assert.deepEqual(both(), gone);
  load(5, BASE);
  const back = both();
  for (const name of ["item_header", "item_detail"]) {
    assert.deepEqual(written(gone[name], back[name]), ["C"]);
    assert.deepEqual([back[name].C.absent, back[name].C.seen], ["-", "05"]);
  }
  assert.equal(logged(), log);
});

test("an empty or partial snapshot, or a run without items, marks nothing", { skip }, () => {
  const before = both();
  load(2, {});
  load(3, { A: "Item A" }, { requestParams: {} });
  psql(buildMasterLoadSql({ loads: [], itemSlots: [], affectedItemGrains: [], includeItemSlots: false }));
  assert.deepEqual(both(), before);
  assert.equal(psql("select to_char(items_at at time zone 'utc','DD') from coldlion.complete_load"), "01");
});

test("a withheld SKU and an item swept in during the load are not marked absent", { skip }, () => {
  psql(`update coldlion.item_header set last_seen_at = '2026-12-02T05:30:00Z' where item_no = 'B'`);
  const before = both();
  load(2, { A: "Item A" }, { withheld: [{ divisionCode: "SD001 ", itemNo: "C", itemPkey: "C-1" }] });
  const after = both();
  assert.deepEqual(written(before.item_header, after.item_header), ["C"]);
  assert.deepEqual(written(before.item_detail, after.item_detail), ["B"]);
});

test("only the loaded company is marked", { skip }, () => {
  psql(`insert into coldlion.item_header (company_code, division_code, item_no, run_id, fetched_at, source_hash, first_seen_at, last_seen_at)
        values ('OTHER', 'SD001', 'Z', '${uuid(1, 1)}', '${day(1)}', 'x', '${day(1)}', '${day(1)}')`);
  load(2, BASE);
  assert.equal(rows("item_header").Z.absent, "-");
});

test("unchanged prepack lines are not rewritten, a changed one is, and the report keeps its count", { skip }, () => {
  const line = (sequence, quantity) => {
    const row = {};
    for (const field of PREPACK_DETAIL_SPEC.fields) row[field.api] = value(field.type);
    const key = (column) => PREPACK_DETAIL_SPEC.fields.find((x) => x.column === column).api;
    return { ...row, [key("company_code")]: COMPANY, [key("prepack_code")]: "P1", [key("sequence_no")]: sequence, [key("quantity")]: quantity };
  };
  const prepack = (n, lines) => {
    const id = uuid(n, 3);
    psql(buildPrepackLoadSql({ rows: projectPrepackRows(lines, { runId: id, fetchedAt: day(n) }).rows, fetchedCodes: ["P1"], notes: "test",
      run: { id, endpoint: "/prepackDetail", companyCode: COMPANY, requestedBy: "coldlion-landing sync-prepack-detail", requestParams: { fullSnapshot: true },
        startedAt: start(n), finishedAt: day(n), durationMs: 1, httpStatus: 200, bodyStatus: null, rowsFetched: lines.length } }));
  };
  const state = () => psql("select sequence_no, xmin from coldlion.prepack_detail order by 1").split("\n");
  prepack(1, [line(1, 2), line(2, 3)]);
  const first = state();
  prepack(2, [line(1, 2), line(2, 3)]);
  assert.deepEqual(state(), first);
  assert.match(psql(buildReconcileSql(COMPANY)), /landed_rows_last_success_run\|2/);
  prepack(3, [line(1, 2), line(2, 4)]);
  assert.equal(state()[0], first[0]);
  assert.notEqual(state()[1], first[1]);
  prepack(4, [line(1, 2)]);
  assert.deepEqual(state(), [first[0]]);
});
