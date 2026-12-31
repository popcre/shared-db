#!/usr/bin/env python3
"""Run `supabase db push` so that a change waiting for a busy table gives way (#8186).

While a statement waits for a strong lock, every later query on that table waits
behind it, so a one-second change can freeze an application for as long as one
long report runs. The Supabase CLI runs `RESET ALL` before each migration and the
session pooler ignores connection options, so no session setting can carry a
default limit. This wrapper watches from a second connection instead: a statement
of this push that has waited past its limit is cancelled, PostgreSQL rolls the
whole migration back, and the push is tried again.

It retries only after a lock wait, only when no named version reached the ledger,
and only when no statement commits by itself. Anything else stops without a replay.

Limit: 5 seconds, or the larger `lock_timeout` a migration states (60 s at most).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from atomic_migration_apply import (  # noqa: E402
    LOCK_RETRY_DELAYS, LOCK_WAIT_MS, Refusal, linked_connection, psql, split_sql, stated_lock_wait_ms,
    validate_version,
)

LOCK_WAIT_MAX_MS = 60_000
POLL_SECONDS = 1.0
SPACE = re.compile(r"[ \t\r\n\f\v]+")
COMMITS_BY_ITSELF = re.compile(
    r"(?is)^\s*(?:begin|start\s+transaction|commit|end|rollback|abort|prepare\s+transaction|vacuum|call)\b|\bconcurrently\b")


def fingerprint(statement: str) -> str:
    """Matches `fingerprint` in WATCH_SQL. The server keeps 1024 bytes of a query."""
    return hashlib.md5(SPACE.sub("", statement).rstrip(";")[:200].encode("utf-8")).hexdigest()


# Nothing names the push's own connection, so its statement text is the evidence. When a
# second session runs matching text the evidence is worthless, even after one session
# finishes. Remember each ambiguous statement by backend and start time for this attempt.
# An administrator running matching text alone before the push reaches it can still be
# mistaken for the push.
WATCH_SQL = r"""
with own as (
  select a.pid, known.limit_ms, (extract(epoch from a.query_start) * 1000000)::bigint as started
  from pg_catalog.pg_stat_activity a
  join (values %s) as known(mark, limit_ms) on known.mark
    = pg_catalog.md5(left(rtrim(regexp_replace(a.query, E'[ \\t\\r\\n\\f\\v]+', '', 'g'), ';'), 200))
  where a.pid <> pg_catalog.pg_backend_pid() and a.usename = current_user and a.state = 'active'
    and a.backend_type = 'client backend' and a.query_start >= '%s'::timestamptz
    and a.query !~* '\mconcurrently\M'
), waiting as (
  select own.pid, own.started, max(l.relation::pg_catalog.regclass::text) as relation,
         max(extract(epoch from pg_catalog.clock_timestamp() - l.waitstart) * 1000)::bigint as ms
  from own join pg_catalog.pg_locks l on l.pid = own.pid and not l.granted
  group by own.pid, own.started, own.limit_ms
  having max(extract(epoch from pg_catalog.clock_timestamp() - l.waitstart) * 1000) > own.limit_ms
)
select jsonb_build_object(
  'ambiguous', case when (select count(*) from own) > 1
    then (select jsonb_agg(jsonb_build_array(pid, started)) from own) else '[]'::jsonb end,
  'waiting', (select coalesce(jsonb_agg(jsonb_build_object('table', relation, 'ms', ms, 'cancelled',
    case when (select count(*) from own) = 1 and (pid, started) not in (values %s)
      then pg_catalog.pg_cancel_backend(pid) else false end)), '[]'::jsonb) from waiting)
)::text;
"""


def watch_sql(limits: dict[str, int], since: str, ambiguous: set[tuple[int, int]] | None = None) -> str:
    # The server's own clock, hex digests and integers: nothing from a migration reaches this text.
    if not re.fullmatch(r"infinity|[0-9][0-9 :.+-]+", since):
        raise Refusal("the database clock is unreadable")
    known = ", ".join(f"('{mark}', {int(limit)})" for mark, limit in sorted(limits.items()))
    protected = ", ".join(f"({int(pid)}, {int(started)})" for pid, started in sorted(ambiguous or {(0, 0)}))
    return WATCH_SQL % (known, since, protected)


def observe_lock_waits(url: str, env: dict[str, str], limits: dict[str, int],
                       since: str, ambiguous: set[tuple[int, int]]) -> list[dict]:
    observation = json.loads(psql(url, env, watch_sql(limits, since, ambiguous)))
    ambiguous.update(tuple(statement) for statement in observation["ambiguous"])
    return observation["waiting"]


def applied(url: str, env: dict[str, str], versions: list[str]) -> set[str]:
    names = ",".join(f"'{validate_version(version)}'" for version in versions)
    reply = psql(url, env, "select coalesce(jsonb_agg(version),'[]'::jsonb)::text "
                 f"from supabase_migrations.schema_migrations where version in ({names});\n")
    return set(json.loads(reply))


def run_push(command: list[str], directory: Path) -> tuple[subprocess.Popen, list[str], threading.Thread]:
    process = subprocess.Popen(command, cwd=directory, text=True, encoding="utf-8", errors="replace",
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    lines: list[str] = []

    def relay() -> None:
        for line in process.stdout:
            lines.append(line)
            print(line, end="", flush=True)

    reader = threading.Thread(target=relay, daemon=True)
    reader.start()
    return process, lines, reader


def guarded_push(directory: Path, versions: list[str], url: str, env: dict[str, str],
                 command: list[str], *, sleep=time.sleep) -> int:
    pending = [version for version in versions if version not in applied(url, env, versions)]
    statements: list[str] = []
    limits: dict[str, int] = {}
    for version in pending:
        files = sorted((directory / "supabase" / "migrations").glob(f"{version}_*.sql"))
        if len(files) != 1:
            raise Refusal(f"expected exactly one migration file for version {version}, found {len(files)}")
        raw = files[0].read_text(encoding="utf-8")
        own = split_sql(raw)
        statements += own
        # One migration's longer allowance never covers another migration's statement.
        limit = max(LOCK_WAIT_MS, min(stated_lock_wait_ms(raw) or 0, LOCK_WAIT_MAX_MS))
        for statement in own:
            mark = fingerprint(statement)
            limits[mark] = min(limits.get(mark, limit), limit)
    replay_is_safe = not any(COMMITS_BY_ITSELF.search(strip_comments(statement)) for statement in statements)
    if statements:
        # Prove the watcher works before anything is written. No statement began at infinity, so it cancels none.
        psql(url, env, watch_sql(limits, "infinity"))
        print(f"LOCK GUARD: a change that waits over its limit ({max(limits.values()) / 1000:g}s at most) for a busy table gives way and is retried.", flush=True)
    for attempt, delay in enumerate((*LOCK_RETRY_DELAYS, None), start=1):
        # A statement that began before this attempt belongs to another session.
        since = psql(url, env, "select pg_catalog.clock_timestamp()::text;").strip() if statements else None
        ambiguous: set[tuple[int, int]] = set()
        process, lines, reader = run_push(command, directory)
        gave_way = False
        while process.poll() is None:
            sleep(POLL_SECONDS)
            if since is None or process.poll() is not None:
                continue
            try:
                for row in observe_lock_waits(url, env, limits, since, ambiguous):
                    gave_way = gave_way or row["cancelled"]
                    did = "gave way" if row["cancelled"] else "::warning::matching sessions made ownership unclear, so nothing was cancelled"
                    print(f"LOCK GUARD: {did} after {row['ms']} ms waiting for {row['table'] or 'a row'}.", flush=True)
            except (Refusal, ValueError) as problem:
                print(f"::warning::LOCK GUARD: one look failed and will be repeated: {str(problem)[:300]}", flush=True)
        reader.join(timeout=30)
        process.stdout.close()
        if process.returncode == 0:
            return 0
        lock_wait = gave_way or "canceling statement due to lock timeout" in "".join(lines)
        if not lock_wait:
            return process.returncode
        landed = applied(url, env, versions) & set(pending)
        if landed or not replay_is_safe:
            raise Refusal("the change gave way to a busy table, but part of it may be committed "
                          f"(recorded: {', '.join(sorted(landed)) or 'none'}); not replayed")
        if delay is None:
            break
        print(f"LOCK GUARD: rolled back completely. Attempt {attempt + 1} starts in {delay} seconds.", flush=True)
        sleep(delay)
    raise Refusal(f"the table stayed busy through {len(LOCK_RETRY_DELAYS) + 1} attempts; nothing was applied")


def strip_comments(raw: str) -> str:
    return re.sub(r"/\*[\s\S]*?\*/", " ", re.sub(r"--[^\n]*", " ", raw))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dir", required=True, type=Path, help="bounded, linked migrations checkout")
    parser.add_argument("--allowlist", required=True)
    parser.add_argument("--expected-project-ref", required=True)
    args = parser.parse_args()
    try:
        versions = [validate_version(item.strip()) for item in args.allowlist.split(",") if item.strip()]
        if not versions:
            raise Refusal("allowlist is empty")
        os.environ["EXPECTED_PROJECT_REF"] = os.environ.get("EXPECTED_PROJECT_REF") or args.expected_project_ref
        url, env = linked_connection(args.dir, args.expected_project_ref)
        return guarded_push(args.dir, versions, url, env, ["supabase", "db", "push", "--include-all"])
    except Refusal as problem:
        print(f"REFUSED: {problem}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
