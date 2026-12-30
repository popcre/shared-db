#!/usr/bin/env python3
"""Read-only structure drift check: DesignFlow sandbox vs production (#6356).

Compares relations, columns, functions, constraints, indexes, policies, triggers and
RLS flags. Both sides are read through the Supabase Management API read-only query
endpoint; nothing is written anywhere. Differences matching the reviewed allowlist
(ALLOWLIST below) are ignored; anything else is reported.

Exit codes: 0 no drift outside the allowlist, 1 drift found, 2 the check could not run.
"""
from __future__ import annotations
import argparse, fnmatch, io, json, os, re, subprocess, sys, urllib.request, zipfile
from pathlib import Path

from check_ci_baseline_overrides import NAME, changes, object_name, qualified_name
from contract_db_copy import github, made_by_main, sha

BASELINE = Path("supabase/ci-bootstrap/010_pre_adoption_baseline.sql")
CLEANUP = Path("supabase/tests/fixtures/ci-post-replay-cleanup.sql")
CI_SNAPSHOT = "ci-contract-structure"

PROD = "qsllyeztdwjgirsysgai"
SANDBOX = "xupnyeifmpsacrqahwwm"
SYSTEM = "('pg_catalog','information_schema','pg_toast')"
# Reviewed exceptions (#6356). Sandbox-only objects are never drift. A schema listed in ignore_schemas is not
# compared at all; ignore_patterns are kind:schema.name globs. Every entry needs an owner decision on #6356.
ALLOWLIST = {
    "ignore_schemas": ["dflow_prod", "dflow_archive", "cron", "repack", "realtime", "auth", "storage", "extensions", "vault", "graphql", "graphql_public", "net", "pgsodium", "pgsodium_masks", "supabase_functions", "supabase_migrations", "_realtime", "pgbouncer"],
    # Production-only items excluded by the coordinator on #6356 (2026-11-16): service logins' access rules,
    # retired/frozen backup tables, and the packaging rule that names a person by
    # email. The two Coldlion sync functions are copied with dflow in place of production's dflow_prod.
    "ignore_patterns": [
        "*:core.merchGroup_retired_20261115*", "*:core.merchGroupHeaders_retired_20261115*",
        "*:plm.creative_submission_property_resolution_archive*", "*:plm.creative_submission_property_resolution_member_archive*",
        "policy:coldlion.item_detail.hts_evaluation_read", "policy:plm.customs_benchmark_*.hts_evaluation_read",
        "policy:coldlion.merch_group_event_log.merch_group_event_log_runtime_*",
        "policy:coldlion.*_history_line.coldlion_history_tracking_read",
        "policy:pim.ai_activity_triage*.pm_ai_activity_triage*_worker_all",
        "policy:plm.*.*_dflow_prod_tracking", "function:api.oracle_user_directory()",
        "policy:core.packaging_type.admin_or_packaging_manager_write", "policy:core.packaging_type.shared_read",
        "function:plm.sync_core_licensor_from_coldlion(*", "function:plm.sync_core_property_from_coldlion(*",
        # Same SQL as production in a dollar-quoted body; the sandbox route's CLI cannot apply BEGIN ATOMIC (#6356).
        "function:dam.orderlist_product_facts(*",
    ],
}

QUERIES = {
    "relation": f"select n.nspname||'.'||c.relname k, c.relkind::text v from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname not in {SYSTEM} and n.nspname not like 'pg_temp%' and n.nspname not like 'pg_toast%' and c.relkind in ('r','p','v','m','S','f') and not c.relispartition",
    "rls": f"select n.nspname||'.'||c.relname k, c.relrowsecurity::text||'/'||c.relforcerowsecurity::text v from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname not in {SYSTEM} and c.relkind in ('r','p') and not c.relispartition",
    "column": f"select table_schema||'.'||table_name||'.'||column_name k, data_type||'/'||is_nullable||'/'||coalesce(column_default,'') v from information_schema.columns where table_schema not in {SYSTEM}",
    "function": f"select n.nspname||'.'||p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' k, md5(replace(pg_get_functiondef(p.oid), 'dflow_prod.', 'dflow.')) v from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname not in {SYSTEM} and p.prokind in ('f','p') and not exists (select 1 from pg_depend d where d.classid='pg_catalog.pg_proc'::regclass and d.objid=p.oid and d.objsubid=0 and d.deptype='e')",
    "constraint": f"select n.nspname||'.'||c.relname||'.'||k.conname k, pg_get_constraintdef(k.oid) v from pg_constraint k join pg_class c on c.oid=k.conrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname not in {SYSTEM} and not c.relispartition",
    "index": f"select schemaname||'.'||tablename||'.'||indexname k, indexdef v from pg_indexes where schemaname not in {SYSTEM}",
    "policy": f"select schemaname||'.'||tablename||'.'||policyname k, cmd||'/'||roles::text||'/'||coalesce(qual,'')||'/'||coalesce(with_check,'') v from pg_policies",
    "trigger": f"select n.nspname||'.'||c.relname||'.'||g.tgname k, pg_get_triggerdef(g.oid) v from pg_trigger g join pg_class c on c.oid=g.tgrelid join pg_namespace n on n.oid=c.relnamespace where not g.tgisinternal and n.nspname not in {SYSTEM}",
}


def read_only_query(ref: str, token: str, sql: str) -> list[dict]:
    req = urllib.request.Request(
        f"https://api.supabase.com/v1/projects/{ref}/database/query/read-only",
        data=json.dumps({"query": "set timezone = 'UTC'; " + sql}).encode(),  # same rendering of timestamp defaults on both sides
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json", "User-Agent": "sandbox-drift-check/1"},
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        rows = json.load(resp)
    if not isinstance(rows, list):
        raise RuntimeError("unexpected query response")
    return rows


def snapshot(ref: str, token: str, query=read_only_query) -> dict[str, dict[str, str]]:
    return {kind: {r["k"]: r["v"] for r in query(ref, token, sql)} for kind, sql in QUERIES.items()}


def allowed(kind: str, key: str, allowlist: dict) -> bool:
    schema = key.split(".", 1)[0]
    # A session's temporary schema (pg_temp_N, pg_toast_temp_N) is transient, never structure (#6472).
    if schema.startswith(("pg_temp", "pg_toast_temp")):
        return True
    if schema in allowlist.get("ignore_schemas", []):
        return True
    full = f"{kind}:{key}"
    return any(fnmatch.fnmatchcase(full, pat) for pat in allowlist.get("ignore_patterns", []))


# Production's DesignFlow schema is dflow_prod; the sandbox's is dflow (#6356). A definition that differs
# only by that schema name is the same object, not drift.
def same_definition(prod_value: str, sandbox_value: str) -> bool:
    return prod_value == sandbox_value or prod_value.replace("dflow_prod.", "dflow.") == sandbox_value


# Production service logins excluded from the sandbox (#6356, 2026-11-16). A policy that applies only to these
# roles is production-only by that decision and is not drift.
EXCLUDED_ROLES = {
    "dam_image_embed_login", "dam_image_embed_worker", "designflow_hts_alsand_runtime", "designflow_hts_alsand_worker",
    "designflow_hts_evaluation_read", "designflow_hts_evaluation_reader", "designflow_hts_prod_runtime",
    "designflow_hts_prod_worker", "designflow_prod_backend_grants", "designflow_prod_backend_runtime",
    "designflow_prod_data_sync_grants", "designflow_prod_data_sync_runtime", "designflow_prod_item_master_grants",
    "designflow_prod_item_master_runtime", "designflow_prod_tracking_grants", "designflow_prod_tracking_runtime",
    "oracle_directory_reader", "pm_jev_triage_worker", "poppim_readonly_jcortazar",
}


def excluded_role_policy(kind: str, value: str) -> bool:
    if kind != "policy":
        return False
    parts = value.split("/", 2)
    if len(parts) < 2 or not parts[1].startswith("{"):
        return False
    roles = {r.strip('"') for r in parts[1].strip("{}").split(",") if r}
    return bool(roles) and roles <= EXCLUDED_ROLES


def compare(prod: dict, sandbox: dict, allowlist: dict) -> dict[str, list[str]]:
    """Return {category: [message]} for drift outside the allowlist. Sandbox-only objects are not drift."""
    out: dict[str, list[str]] = {}
    for kind in QUERIES:
        p, s = prod[kind], sandbox[kind]
        for key in sorted(p):
            if allowed(kind, key, allowlist):
                continue
            if excluded_role_policy(kind, p[key]):
                continue
            if key not in s:
                out.setdefault(f"missing {kind}", []).append(key)
            elif not same_definition(p[key], s[key]):
                out.setdefault(f"changed {kind}", []).append(key)
    return out


def render(drift: dict[str, list[str]], limit: int = 25) -> str:
    if not drift:
        return "No drift outside the allowlist: sandbox structure matches production."
    lines = ["Sandbox structure differs from production outside the reviewed allowlist:"]
    for cat in sorted(drift):
        items = drift[cat]
        lines.append(f"- {cat}: {len(items)}" + (" (first %d: %s)" % (limit, ", ".join(items[:limit])) if items else ""))
    return "\n".join(lines)


def baseline_scope(sql):
    relations = {event.name for event in changes(sql, baseline=True)
                 if event.kind == 'table' and event.action == 'create' and not event.detail}
    relations.update(qualified_name(match) for match in re.findall(
        rf'^[ \t]*create\s+(?:or\s+replace\s+)?view\s+({NAME})', sql, re.I | re.M))
    functions = {event.name for event in changes(sql, baseline=True)
                 if event.kind in {'function', 'procedure'} and event.action == 'create'}
    return relations, functions


def ci_fingerprint(catalog, scope):
    """Keep only in-scope catalog names and hashes of their definitions."""
    relations, functions = scope
    return {
        kind: {
            key: sha(value.replace('dflow_prod.', 'dflow.').encode())
            for key, value in catalog[kind].items()
            if (object_name(key, 'function') in functions if kind == 'function' else
                (key if kind in {'relation', 'rls'} else key.rsplit('.', 1)[0]) in relations)
            and not allowed(kind, key, ALLOWLIST)
            and not excluded_role_policy(kind, value)
        }
        for kind in QUERIES
    }


def ci_comparison(production, ci):
    result = compare(production, ci, {})
    for kind in QUERIES:
        extra = sorted(ci[kind].keys() - production[kind].keys())
        if extra:
            result[f'extra {kind}'] = extra
    return result


def local_catalog():
    result = {}
    for kind, sql in QUERIES.items():
        raw = subprocess.check_output(
            ['psql', '--no-psqlrc', '-qAt', '-v', 'ON_ERROR_STOP=1', '-c',
             "set timezone = 'UTC'; select coalesce(json_object_agg(k,v), '{}'::json) from (" + sql + ') s'],
            text=True, encoding='utf-8', timeout=20,
        )
        result[kind] = json.loads(raw)
    return result


def snapshot_name():
    return f'{CI_SNAPSHOT}-{sha(BASELINE.read_bytes() + CLEANUP.read_bytes())[:20]}'


def fetch_ci_snapshot(repository, api=github):
    name = snapshot_name()
    listing = json.loads(api(f'repos/{repository}/actions/artifacts?name={name}&per_page=20'))
    for artifact in sorted(listing['artifacts'], key=lambda item: item['created_at'], reverse=True):
        if artifact.get('name') != name or not made_by_main(artifact, repository, api):
            continue
        data = api(f"repos/{repository}/actions/artifacts/{int(artifact['id'])}/zip")
        if artifact.get('digest') != 'sha256:' + sha(data):
            raise RuntimeError('CI structure snapshot digest mismatch')
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            snapshot_data = json.loads(archive.read('ci-contract-structure.json'))
        return snapshot_data, artifact['workflow_run']['id']
    raise RuntimeError('No trusted main-run structure snapshot for this baseline')


def render_ci_comparison(drift, run_id, cover_seen, repository):
    lines = [
        'CI baseline vs production structure',
        f'CI rebuild: https://github.com/{repository}/actions/runs/{run_id}',
        f'public.set_style_group_cover in production snapshot: {"yes" if cover_seen else "no"}.',
    ]
    if drift:
        lines.extend(render(drift).splitlines()[1:])
    else:
        lines.append('No differences in baseline-scoped structure.')
    return '\n'.join(lines)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--output", type=Path)
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--capture-ci", type=Path)
    mode.add_argument("--compare-ci", metavar="REPOSITORY")
    args = ap.parse_args()
    if args.capture_ci:
        captured = ci_fingerprint(local_catalog(), baseline_scope(BASELINE.read_text(encoding='utf-8')))
        args.capture_ci.write_text(json.dumps(captured, sort_keys=True), encoding='utf-8')
        print(f"artifact_name={snapshot_name()}")
        return 0
    token = os.environ.get("SUPABASE_ACCESS_TOKEN", "")
    if not token:
        print("UNVERIFIABLE: SUPABASE_ACCESS_TOKEN is not set", file=sys.stderr)
        return 2
    try:
        if args.compare_ci:
            ci, source = fetch_ci_snapshot(args.compare_ci)
            production = snapshot(PROD, token)
            scoped = ci_fingerprint(production, baseline_scope(BASELINE.read_text(encoding='utf-8')))
            drift = ci_comparison(scoped, ci)
            cover_seen = any(key.startswith('public.set_style_group_cover(') for key in production['function'])
            text = render_ci_comparison(drift, source, cover_seen, args.compare_ci)
        else:
            drift = compare(snapshot(PROD, token), snapshot(SANDBOX, token), ALLOWLIST)
            text = render(drift)
    except Exception as exc:  # noqa: BLE001 - any failure means the check did not run
        print(f"UNVERIFIABLE: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2
    print(text)
    if args.output:
        args.output.write_text(text + "\n")
    return 1 if drift else 0


if __name__ == "__main__":
    raise SystemExit(main())
