"""A change that waits for a busy table gives way, rolls back and is retried (#8186)."""
import contextlib
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import atomic_migration_apply as atomic  # noqa: E402
import large_table_preflight as preflight  # noqa: E402
import lock_guarded_push as guard  # noqa: E402

WORKFLOW = (Path(__file__).resolve().parents[1] / ".github/workflows/shared-supabase-migrations.yml").read_text(encoding="utf-8")


class ParsingTests(unittest.TestCase):
    def test_stated_lock_wait(self):
        for sql, expected in (("select 1", None), ("-- set lock_timeout = 0\nselect 1", None),
                              ("set local lock_timeout='5s'", 5000), ("SET lock_timeout TO 0", 0),
                              ("select set_config('lock_timeout','500ms',true)", 500), ("set lock_timeout = default", 0),
                              ("set lock_timeout='1s'; set lock_timeout='2min'", 120_000)):
            self.assertEqual(atomic.stated_lock_wait_ms(sql), expected, sql)

    def test_refuses_unlimited_lock_wait(self):
        with self.assertRaisesRegex(atomic.Refusal, "without limit"):
            atomic.build_wrapper("29990101000000", "x", "set lock_timeout=0;", ["set lock_timeout=0"])

    def test_no_migration_text_reaches_the_watcher(self):
        self.assertNotIn("evil", guard.watch_sql({guard.fingerprint("select 'evil'; drop table evil"): 5000}, "infinity"))
        with self.assertRaises(atomic.Refusal):
            guard.watch_sql({guard.fingerprint("select 1"): 5000}, "now'); drop table evil --")

    def test_a_longer_allowance_covers_only_its_own_migration(self):
        with tempfile.TemporaryDirectory() as folder:
            files = Path(folder) / "supabase/migrations"
            files.mkdir(parents=True)
            (files / "29990301000001_a.sql").write_text("alter table a add x int; select 1;", encoding="utf-8")
            (files / "29990301000002_b.sql").write_text("set local lock_timeout='60s'; alter table b add x int; select 1;", encoding="utf-8")
            seen = []
            with mock.patch.object(guard, "applied", return_value=set()), mock.patch.object(guard, "psql", side_effect=RuntimeError), \
                    mock.patch.object(guard, "watch_sql", side_effect=lambda limits, since: seen.append(limits)):
                with self.assertRaises(RuntimeError):
                    guard.guarded_push(Path(folder), ["29990301000001", "29990301000002"], "x", {}, [])
        limit = lambda sql: seen[0][guard.fingerprint(sql)]
        self.assertEqual((limit("alter table a add x int"), limit("alter table b add x int"), limit("select 1")), (5000, 60_000, 5000))

    def test_statements_that_commit_by_themselves(self):
        for sql in ("BEGIN", " commit", "create index concurrently i on t(a)", "vacuum t", "call p()"):
            self.assertTrue(guard.COMMITS_BY_ITSELF.search(sql), sql)
        for sql in ("create function f() returns int language plpgsql as $$ begin return 1; end $$", "select 1"):
            self.assertFalse(guard.COMMITS_BY_ITSELF.search(sql), sql)

    def test_both_applies_use_the_guard_and_swallow_nothing(self):
        self.assertEqual(WORKFLOW.count("scripts/lock_guarded_push.py"), 2)
        self.assertNotRegex(WORKFLOW, r"(?m)^\s*supabase db push --include-all(?! --dry-run)")
        self.assertNotIn("PREFLIGHT-UNAVAILABLE", WORKFLOW)
        for target in ("PREVIEW", "PRODUCTION"):
            self.assertIn(f'EXPECTED_PROJECT_REF="${target}_PROJECT_REF" python "$GITHUB_WORKSPACE/scripts/large_table_preflight.py"', WORKFLOW)
        self.assertNotRegex(WORKFLOW, r"--print-budget[^\n]*\|\|")


@unittest.skipUnless(os.environ.get("ATOMIC_MIGRATION_POSTGRES_TEST") == "1", "disposable PostgreSQL only")
class PostgresTests(unittest.TestCase):
    VERSION = "29990301000001"

    def sql(self, text):
        done = subprocess.run(["psql", "-X", "-v", "ON_ERROR_STOP=1", "-At"], input=text, text=True, capture_output=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout.strip()

    def setUp(self):
        self.sql("drop schema if exists lock_test cascade; create schema lock_test; create table lock_test.busy(id int); "
                 "create schema if not exists supabase_migrations; create table if not exists "
                 "supabase_migrations.schema_migrations(version varchar primary key, statements text[], name text); "
                 "delete from supabase_migrations.schema_migrations where version like '299903%';")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / "supabase/migrations").mkdir(parents=True)

    def hold(self, seconds):
        """A long report reading the table from another session."""
        holder = subprocess.Popen(["psql", "-X", "-At"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        holder.stdin.write("begin; select 'held' from (select count(*) from lock_test.busy) x;\n")
        holder.stdin.flush()
        for line in holder.stdout:
            if line.strip() == "held":
                break
        def release():
            with contextlib.suppress(OSError, ValueError):
                holder.communicate("rollback;\n", timeout=20)
        timer = threading.Timer(seconds, release)
        timer.start()
        self.addCleanup(lambda: (timer.cancel(), release()))

    def push(self, body, *, delays=(1, 1, 1), limit=1500):
        path = self.root / f"supabase/migrations/{self.VERSION}_x.sql"
        path.write_text(body, encoding="utf-8")
        script = self.root / "run.sql"
        script.write_text(body + f"\ninsert into supabase_migrations.schema_migrations values ('{self.VERSION}');\n", encoding="utf-8")
        command = ["psql", "-X", "-v", "ON_ERROR_STOP=1", "-1", "-f", str(script)]
        out = io.StringIO()
        with mock.patch.object(guard, "LOCK_RETRY_DELAYS", delays), mock.patch.object(guard, "LOCK_WAIT_MS", limit), \
                mock.patch.object(guard, "POLL_SECONDS", 0.2), contextlib.redirect_stdout(out):
            try:
                code = guard.guarded_push(self.root, [self.VERSION], "x", os.environ.copy(), command)
            except atomic.Refusal as problem:
                code = str(problem)
        return code, out.getvalue()

    def landed(self):
        return self.sql(f"select count(*) from supabase_migrations.schema_migrations where version='{self.VERSION}'")

    CHANGE = "create table lock_test.first(id int);\nalter table lock_test.busy add column extra int;"

    def test_lock_wait_rolls_back_and_retries_until_the_table_is_free(self):
        self.hold(4)
        code, out = self.push(self.CHANGE, delays=(1, 1, 1, 1, 1))
        self.assertEqual(code, 0, out)
        self.assertIn("gave way after", out)
        self.assertIn("lock_test.busy", out)
        self.assertEqual(self.landed(), "1")

    def test_other_users_are_not_kept_waiting(self):
        self.hold(8)
        worker = threading.Thread(target=self.push, args=(self.CHANGE,), kwargs={"delays": (3,)})
        worker.start()
        time.sleep(0.8)
        started = time.monotonic()
        self.sql("select count(*) from lock_test.busy")
        waited = time.monotonic() - started
        worker.join()
        self.assertLess(waited, 4, "a reader must wait only until the change gives way")

    def test_a_table_that_stays_busy_ends_with_nothing_applied(self):
        self.hold(30)
        code, out = self.push(self.CHANGE, delays=(1,))
        self.assertIn("stayed busy through 2 attempts", code)
        self.assertEqual(self.sql("select to_regclass('lock_test.first') is null"), "t")
        self.assertEqual(self.landed(), "0")

    def test_uncertain_or_partly_committed_work_is_never_replayed(self):
        self.hold(30)
        code, _ = self.push("create table lock_test.first(id int);\ncommit;\nalter table lock_test.busy add column extra int;")
        self.assertIn("not replayed", code)

    def test_another_sessions_wait_is_left_alone(self):
        self.hold(4)
        other = subprocess.Popen(["psql", "-X", "-v", "ON_ERROR_STOP=1", "-c", "alter table lock_test.busy add column theirs int"],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(0.5)
        code, out = self.push("select pg_sleep(3);")
        self.assertEqual(code, 0, out)
        self.assertNotIn("gave way", out)
        self.assertEqual(other.wait(timeout=20), 0)
        other.communicate()

    def test_the_same_statement_from_an_earlier_session_is_left_alone(self):
        self.hold(4)
        same = "alter table lock_test.busy add column if not exists extra int"
        other = subprocess.Popen(["psql", "-X", "-v", "ON_ERROR_STOP=1", "-c", same], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(2)
        code, out = self.push(f"select pg_sleep(2.5);\n{same};")
        self.assertEqual(code, 0, out)
        self.assertEqual(other.wait(timeout=20), 0, "the watcher cancelled a session that is not this push")
        other.communicate()

    def test_the_same_statement_in_two_sessions_cancels_neither(self):
        def session(name):
            process = subprocess.Popen(
                ["psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1"],
                env={**os.environ, "PGAPPNAME": name},
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )

            def cleanup():
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=20)

            self.addCleanup(cleanup)
            return process

        def send(process, sql):
            process.stdin.write(sql + "\n")
            process.stdin.flush()

        def await_lock(name, granted, min_wait_ms=0):
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if self.sql(
                    "select count(*) from pg_locks l join pg_stat_activity a using (pid) "
                    f"where a.application_name = '{name}' and l.relation = 'lock_test.busy'::regclass "
                    f"and l.granted is {str(granted).lower()} "
                    f"and coalesce(extract(epoch from clock_timestamp() - l.waitstart) * 1000, 0) >= {min_wait_ms}"
                ) == "1":
                    return
                time.sleep(0.05)
            self.fail(f"{name} did not reach the expected lock state")

        same = "alter table lock_test.busy add column if not exists extra int"
        holder = session("guard_test_holder")
        push = session("guard_test_push")
        reader = session("guard_test_reader")
        other = session("guard_test_other")

        hold = "begin; lock table lock_test.busy in access share mode;"
        send(holder, hold)
        await_lock("guard_test_holder", granted=True)
        since = self.sql("select clock_timestamp()::text")
        send(push, same + ";")
        await_lock("guard_test_push", granted=False)
        # This reader stands between the two changes. After the first change
        # commits, the reader keeps the second change waiting across another poll.
        send(reader, hold)
        await_lock("guard_test_reader", granted=False)
        send(other, same + ";")
        await_lock("guard_test_other", granted=False, min_wait_ms=2501)

        limits = {guard.fingerprint(same): 2500}
        ambiguous = set()
        first = guard.observe_lock_waits("x", os.environ.copy(), limits, since, ambiguous)
        self.assertEqual([row["cancelled"] for row in first], [False, False])

        send(holder, "rollback;")
        await_lock("guard_test_reader", granted=True)
        _, push_error = push.communicate(timeout=20)
        self.assertEqual(push.returncode, 0, push_error)
        second = guard.observe_lock_waits("x", os.environ.copy(), limits, since, ambiguous)

        send(reader, "rollback;")
        _, other_error = other.communicate(timeout=20)
        self.assertEqual(other.returncode, 0, other_error)
        self.assertEqual([row["cancelled"] for row in second], [False])

    def test_an_ordinary_failure_is_returned_at_once(self):
        code, out = self.push("select 1/0;")
        self.assertNotEqual(code, 0)
        self.assertNotIn("Attempt", out)

    def test_atomic_path_lock_timeout_rolls_back_and_retries(self):
        raw = self.CHANGE
        path = self.root / f"{self.VERSION}_x.sql"
        path.write_bytes(raw.encode("utf-8"))
        policy = self.root / "policy.json"
        policy.write_text(json.dumps({"schema_version": 1, "migrations": {self.VERSION: {
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(), "targets": ["preview", "production"]}}}), encoding="utf-8")
        argv = ["atomic", "--migrations-dir", str(self.root), "--linked-dir", str(self.root), "--version", self.VERSION,
                "--target", "preview", "--expected-project-ref", "local", "--mode", "apply"]
        self.hold(4)
        out = io.StringIO()
        with mock.patch.object(atomic, "POLICY", policy), mock.patch.object(atomic, "LOCK_WAIT_MS", 800), \
                mock.patch.object(atomic, "LOCK_RETRY_DELAYS", (1, 1, 1, 1, 1)), \
                mock.patch.object(atomic, "linked_connection", return_value=("x", os.environ.copy())), \
                mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(out):
            self.assertEqual(atomic.main(), 0)
        self.assertIn("LOCK WAIT: gave way", out.getvalue())
        self.assertEqual(self.landed(), "1")

    def test_sizes_are_read_and_absent_is_not_unreadable(self):
        self.sql('create table lock_test."mixedCase"(id int); insert into lock_test."mixedCase" select generate_series(1,9000)')
        env = os.environ.copy()
        self.assertGreater(preflight.read_table_size("x", env, "lock_test.mixedCase")["bytes"], 100_000)
        self.assertFalse(preflight.read_table_size("x", env, "lock_test.nowhere")["present"])
        self.assertGreater(preflight.read_table_size("x", env, "mixedCase")["bytes"], 100_000)
        self.assertFalse(preflight.read_table_size("x", env, "nowhere")["present"])
        with self.assertRaisesRegex(atomic.Refusal, "size read failed"):
            preflight.read_table_size("x", {**env, "PGPORT": "1"}, "lock_test.busy")


if __name__ == "__main__":
    unittest.main()
