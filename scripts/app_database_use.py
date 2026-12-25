#!/usr/bin/env python3
"""What each application asks of the database today, read from its own code (#8184).

The hand-written list in post_batch_app_verification.py was read once, in
August. By December it held 24 of the 102 functions PopDAM calls. This module
reads the current code instead, so the list cannot fall behind.

It finds names written out in `.rpc('x')` and `.from('x')`. A name built at run
time is not visible here; those counts are reported, never hidden.
"""
from __future__ import annotations

import http.client
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, replace
from pathlib import Path

# Public repositories: reading them needs no login.
APP_REPOSITORIES = {"PopPIM": "poppim-web", "PopDAM": "popdam3", "PopCRM": "popcrm-web"}
SUFFIXES = {".ts", ".tsx", ".js", ".mjs"}
# Tests, tools, generated types and the vendored copy of this repository never run in the application.
SKIPPED = re.compile(
    r"(^|/)(node_modules|shared-db|scripts|tools|tests?|__tests__|evals|verification|docs|migration|dist)/"
    r"|\.(test|spec|vitest)\.|(^|/)(database\.)?types\.ts$"
)
CLIENT_SCHEMAS = ("api", "app", "core", "crm", "pim", "public", "dam", "plm")
_CALL = re.compile(
    r"(?:\.schema\(\s*[\"'`](?P<schema>\w+)[\"'`](?:\s+as\s+\w+)?\s*\)|\b(?P<helper>\w+)\(\))?"
    r"\s*\.(?P<verb>rpc|from)\s*(?:<[^;(]{0,200}>)?\(\s*(?:(?P<q>[\"'`])(?P<name>[a-z_][a-z0-9_]*)(?P=q)|(?P<dynamic>[A-Za-z_][\w.]*)\s*[,)])"
)


@dataclass(frozen=True, order=True)
class Use:
    kind: str  # "function" | "table"
    schema: str  # "" when the code leaves the schema to its client
    name: str
    browser: bool = False  # asked by the page itself, so with the employee's own rights

    @property
    def label(self) -> str:
        return (f"{self.schema}.{self.name}" if self.schema else self.name) + (" for employees" if self.browser else "")


def scan_text(text: str, browser: bool = False) -> tuple[set[Use], int]:
    uses: set[Use] = set()
    dynamic = 0
    for found in _CALL.finditer(text):
        before = text[max(0, found.start() - 24):found.start("verb")]
        if found["verb"] == "from" and re.search(r"\b(storage|Array|Buffer|\w+Array)\s*\.$|\bstorage\s*\.", before):
            continue
        if found["dynamic"]:
            dynamic += 1
            continue
        schema = found["schema"] or (found["helper"] if found["helper"] in CLIENT_SCHEMAS else "")
        uses.add(Use("function" if found["verb"] == "rpc" else "table", schema or "", found["name"], browser))
    return uses, dynamic


@dataclass(frozen=True)
class AppUse:
    uses: frozenset[Use]
    dynamic: int
    text: str

    def mentions(self, name: str) -> bool:
        return re.search(rf"[\"'`.]{re.escape(name)}[\"'`(]", self.text) is not None


def scan_app(root: Path) -> AppUse:
    uses: set[Use] = set()
    dynamic = 0
    texts: list[str] = []
    for file in sorted(root.rglob("*")):
        relative = file.relative_to(root).as_posix()
        if file.suffix not in SUFFIXES or SKIPPED.search(relative) or file.is_symlink() or not file.is_file():
            continue
        text = file.read_text(encoding="utf-8", errors="replace")
        # In all three applications src/ is the page; workers and functions live elsewhere.
        found, skipped = scan_text(text, relative.startswith("src/"))
        uses |= found
        dynamic += skipped
        texts.append(text)
    return AppUse(frozenset(uses), dynamic, "\n".join(texts))


# --- the check itself ---------------------------------------------------------

MIGRATIONS = Path(__file__).resolve().parent.parent / "supabase" / "migrations"
CALLERS = ("anon", "authenticated", "service_role")
EMPLOYEE = ("authenticated",)
PAGE, HEALTHY, DATA, VERSION, CATALOG = "page", "server health", "live data", "running version", "database check"

# Already failing before any change this check ever judged. Reported every time,
# never counted. PopDAM falls back to the group's own description.
KNOWN_GAPS = {("PopDAM", "table dam.sku_human_description")}
# Entries of the August list the application stopped using, though the bare word
# still appears in its code.
RETIRED = {"core.product_size", "public.characters"}

PAGES = {
    "PopPIM": ("https://pm.designflow.app/", 'id="root"'),
    "PopDAM": ("https://dam.designflow.app/", 'id="root"'),
    "PopCRM": ("https://crm.designflow.app/", 'id="root"'),
    "DesignFlow": ("https://designflow.app/", "<title>DesignFlow</title>"),
}
HEALTH = {"DesignFlow": ("https://api.designflow.app/health", '"status":"UP"')}
# One table each application reads through the live data service. Asked without a
# login and for zero rows, so no data can come back.
LIVE_TABLES = {
    "PopPIM": ("api", "pim_item_picker"),
    "PopDAM": ("public", "assets"),
    "PopCRM": ("api", "crm_opportunity_list"),
}
MAX_REPLY = 16_000_000


class Refused(Exception):
    """Nothing was judged. The message is ours and safe to publish."""


def parse_versions(raw: str, migrations: Path = MIGRATIONS) -> list[str]:
    versions = sorted({v for v in re.split(r"[,\s]+", raw or "") if v})
    if not versions:
        raise Refused("no migration version was named")
    known = {f.name[:14] for f in migrations.glob("*.sql")}
    if any(not re.fullmatch(r"[0-9]{14}", v) or v not in known for v in versions):
        raise Refused("a named version is not a migration of this repository")
    return versions


def ledger_sql(versions: list[str]) -> str:
    wanted = ", ".join(f"'{v}'" for v in versions)
    return (
        "select jsonb_build_object('total', (select count(*) from supabase_migrations.schema_migrations), "
        "'applied', (select coalesce(jsonb_agg(version order by version), '[]'::jsonb) "
        f"from supabase_migrations.schema_migrations where version in ({wanted}))) as report"
    )


def uses_sql(uses: list[Use]) -> str:
    """One row per use: can its caller reach it where the application looks?

    A page reads as the signed-in employee, so the server's wider rights prove nothing
    for it, and a leftover right to write proves nothing for anyone. No application
    sets its own default schema, so an unnamed one is `public` whenever `public` has
    that name; a namesake elsewhere cannot stand in for it (#8345).
    """
    from post_batch_app_verification import build_pgrst_schemas_expr

    rows = ", ".join(f"('{u.kind}', '{u.schema}', '{u.name}', {str(u.browser).lower()})" for u in uses)

    def reachable(right: str) -> str:
        return " or ".join(
            f"({'' if role in EMPLOYEE else 'not w.browser and '}"
            f"has_schema_privilege('{role}', n.oid, 'USAGE') and {right.format(role=role)})" for role in CALLERS
        )

    where = "n.nspname = any(e.names) and case when w.schema <> '' then n.nspname = w.schema else n.nspname = 'public' or not w.in_public end"
    return f"""with wanted(kind, schema, name, browser) as (values {rows}),
placed as (select w.*, case w.kind
  when 'function' then exists (select 1 from pg_proc p where p.proname = w.name and p.pronamespace = 'public'::regnamespace)
  else exists (select 1 from pg_class c where c.relname = w.name and c.relkind in ('r', 'v', 'm', 'p', 'f') and c.relnamespace = 'public'::regnamespace)
  end as in_public from wanted w),
exposed as (select string_to_array(replace(({build_pgrst_schemas_expr()}), ' ', ''), ',') as names)
select jsonb_agg(jsonb_build_object('kind', w.kind, 'schema', w.schema, 'name', w.name, 'browser', w.browser, 'usable', case w.kind
  when 'function' then exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where p.proname = w.name and {where}
      and ({reachable("has_function_privilege('{role}', p.oid, 'EXECUTE')")}))
  else exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where c.relname = w.name and c.relkind in ('r', 'v', 'm', 'p', 'f') and {where}
      and ({reachable("has_table_privilege('{role}', c.oid, 'SELECT')")}))
  end)) as report from placed w cross join exposed e"""


def judge_uses(uses: list[Use], rows: object) -> list[str]:
    """The checks that failed. A use the database said nothing about has failed."""
    usable = {
        (r.get("kind"), r.get("schema"), r.get("name"), r.get("browser"))
        for r in (rows if isinstance(rows, list) else [])
        if isinstance(r, dict) and r.get("usable") is True
    }
    return [f"{u.kind} {u.label}" for u in uses if (u.kind, u.schema, u.name, u.browser) not in usable]


def fetch(url: str, headers: dict[str, str] | None = None, timeout: float = 20) -> tuple[int, str]:
    """Status and body; status 0 when nothing answered in time."""
    request = urllib.request.Request(url, headers={"User-Agent": "shared-db-application-check/1.0", **(headers or {})})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as reply:
            return reply.status, reply.read(MAX_REPLY).decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        try:
            return error.code, error.read(MAX_REPLY).decode("utf-8", "replace")
        except OSError:
            return error.code, ""
    except (OSError, ValueError, http.client.HTTPException):
        return 0, ""


def page_failures(app: str, get) -> list[str]:
    failures = []
    for label, probe in ((PAGE, PAGES[app]), (HEALTHY, HEALTH.get(app))):
        if probe:
            status, body = get(probe[0])
            if status != 200 or probe[1] not in body:
                failures.append(label)
    return failures


def public_addresses(get) -> dict[str, tuple[str, str]]:
    """The data service address and public key every browser receives, per application.

    An application whose page does not show its own is asked through another one's:
    how a page is built is not a fault.
    """
    found = {}
    for app in LIVE_TABLES:
        url = PAGES[app][0]
        for asset in re.findall(r'(?:src|href)="(/assets/[\w.-]+\.js)"', get(url)[1]):
            code = get(url.rstrip("/") + asset)[1]
            address = re.search(r"https://([a-z]{20})\.supabase\.co", code)
            if not address and (name := re.search(r"https://\$\{([\w$]+)\}\.supabase\.co", code)):
                address = re.search(rf'(?<![\w$]){re.escape(name[1])}="([a-z]{{20}})"', code)
            key = re.search(r"sb_publishable_[\w-]+|eyJ[\w-]+\.eyJ[\w-]+\.[\w-]+", code)
            if address and key:
                found[app] = (f"https://{address[1]}.supabase.co", key[0])
                break
    return {app: found.get(app, next(iter(found.values()))) for app in LIVE_TABLES} if found else {}


def data_failures(app: str, address: tuple[str, str] | None, get) -> list[str]:
    """Is the application's table known to the running data service?

    `42501` (permission denied) or an empty list means the table is there. The
    service answers `PGRST205` when it is not, which is what a stale or broken
    service says while the database itself looks right.
    """
    if app not in LIVE_TABLES:
        return []
    if address is None:
        return [DATA]
    schema, name = LIVE_TABLES[app]
    status, body = get(f"{address[0]}/rest/v1/{name}?limit=0", {"apikey": address[1], "Accept-Profile": schema})
    try:
        reply = json.loads(body)
    except ValueError:
        return [DATA]
    refused = status in (401, 403) and isinstance(reply, dict) and reply.get("code") == "42501"
    return [] if refused or (status == 200 and reply == []) else [DATA]


def running_commit(app: str, get, sleep=time.sleep, tries: int = 4, pause: float = 15) -> str | None:
    """The commit the application says it runs. One missed reply is not a failure (#8366)."""
    for turn in range(tries):
        if turn:
            sleep(pause)
        status, body = get(PAGES[app][0] + "version.json")
        try:
            commit = json.loads(body).get("git_sha") if status == 200 else None
        except (ValueError, AttributeError):
            commit = None
        if isinstance(commit, str) and re.fullmatch(r"[0-9a-f]{40}", commit):
            return commit
    return None


def running_code(app: str, into: Path, get) -> tuple[Path, str | None]:
    """The code the application runs now; the newest code when it does not say."""
    commit = running_commit(app, get)
    root = into / APP_REPOSITORIES[app]
    root.mkdir(parents=True)
    env = {k: v for k, v in os.environ.items() if not re.search(r"TOKEN|PASSWORD|SECRET|_KEY$|DB_URL", k, re.I)}
    env["GIT_TERMINAL_PROMPT"] = "0"
    source = f"https://github.com/u2giants/{APP_REPOSITORIES[app]}.git"
    for args in (
        ["init", "-q"],
        ["fetch", "-q", "--depth", "1", source, commit or "HEAD"],
        ["-c", "core.symlinks=false", "checkout", "-q", "FETCH_HEAD"],
    ):
        subprocess.run(["git", *args], cwd=root, env=env, check=True, timeout=120, capture_output=True)
    return root, commit


def listed_failures(app: str, use: AppUse, ask) -> list[str]:
    """The August list's columns, rights and links, for what the application still uses."""
    import post_batch_app_verification as p

    spec = p.APP_MANIFEST[app]
    kept = replace(
        spec,
        relations=tuple(r for r in spec.relations if r.qualified not in RETIRED and use.mentions(r.name)),
        routines=tuple(r for r in spec.routines if use.mentions(r.name)),
        foreign_keys=tuple(f for f in spec.foreign_keys if use.mentions(f.table)),
    )
    if not kept.relations and not kept.routines:
        return []
    statements = (
        p.build_relation_sql(list(kept.relations)) if kept.relations else "",
        p.build_routine_sql(list(kept.routines)) if kept.routines else "",
        p.build_column_sql(list(kept.relations)),
        p.build_foreign_key_sql(list(kept.foreign_keys)),
    )
    failures = p.judge_app(app, kept, *(ask(sql) if sql else None for sql in statements))
    names = [r.qualified for r in (*kept.relations, *kept.routines)] + [f"{f.schema}.{f.table}" for f in kept.foreign_keys]
    longest_first = sorted(names, key=len, reverse=True)
    # Only our own object names leave this function, never what the database replied.
    return sorted({f"access to {next((n for n in longest_first if n in text), 'a listed object')}" for text in failures})


def check_applications(
    versions: list[str], ask, *, get=fetch, code=running_code, sleep=time.sleep, rounds: int = 5, pause: float = 30
) -> dict:
    """Judge every application. `ask(sql)` returns the `report` value, read-only.

    Two clean rounds in a row pass: one lucky reply between failures is not health.
    """
    ledger = ask(ledger_sql(versions))
    if not isinstance(ledger, dict) or not isinstance(ledger.get("applied"), list) or not ledger.get("total"):
        raise Refused("the list of applied migrations could not be read")
    applied = [v for v in versions if v in ledger["applied"]]
    rows: dict[str, dict] = {}
    apps: dict[str, tuple[AppUse | None, list[str]]] = {app: (None, []) for app in PAGES}
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        for app in APP_REPOSITORIES:
            try:
                root, commit = code(app, Path(folder), get)
                use = scan_app(root)
                apps[app] = (use, ([] if commit else [VERSION]) + ([] if use.uses else [CATALOG]))
            except (OSError, ValueError, subprocess.SubprocessError):
                apps[app] = (None, [CATALOG])  # unread code is unchecked code
    clean = 0
    for turn in range(rounds):
        if turn:
            sleep(pause)
        addresses = public_addresses(get)
        for app, (use, fixed) in apps.items():
            failures = [*fixed, *page_failures(app, get), *data_failures(app, addresses.get(app), get)]
            if use and use.uses:
                wanted = sorted(use.uses)
                try:
                    failures += judge_uses(wanted, ask(uses_sql(wanted))) + listed_failures(app, use, ask)
                except Exception:  # noqa: BLE001 - whatever stopped the answer, there is none
                    failures.append(CATALOG)
            known = sorted({f for f in failures if (app, f) in KNOWN_GAPS})
            rows[app] = {
                "failures": sorted(set(failures) - set(known)),
                "known": known,
                "checked": len(use.uses) if use else 0,
                "unseen": use.dynamic if use else 0,
            }
        clean = 0 if any(row["failures"] for row in rows.values()) else clean + 1
        if clean == 2:
            break
    return {
        "applied": applied,
        "not_applied": [v for v in versions if v not in applied],
        "applications": rows,
        "passed": clean >= 2,
        "unsteady": clean == 1,
    }


def render(report: dict) -> str:
    lines = [
        "# Applications after a database change",
        "",
        f"Applied: {', '.join(report['applied']) or 'none'}",
        "",
        f"Named but not applied: {', '.join(report['not_applied']) or 'none'}",
        "",
        "| Application | Result | Database calls checked |",
        "|---|---|---|",
    ]
    for app, row in report["applications"].items():
        lines.append(f"| {app} | {'FAIL: ' + ', '.join(row['failures']) if row['failures'] else 'pass'} | {row['checked'] or 'see below'} |")
    lines.append("")
    for app, row in report["applications"].items():
        lines += [f"- {app}: {gap} failed before this check existed; the application works without it." for gap in row["known"]]
        if row["unseen"]:
            lines.append(f"- {app}: {row['unseen']} calls build their name while running, so its code does not show them.")
    if report["unsteady"]:
        lines.append("- An application answered only now and then, so this is a failure.")
    lines.append("- DesignFlow: its tables and rights are proved by its release check, which reruns when production's migrations change.")
    return "\n".join(lines) + "\n"
