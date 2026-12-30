#!/usr/bin/env python3
"""Offline tests for the check that runs after every production apply (#8184)."""
from __future__ import annotations

import contextlib
import http.server
import io
import json
import sys
import tempfile
import threading
import time
import unittest
import unittest.mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import app_database_use as use  # noqa: E402
import post_batch_app_verification as tool  # noqa: E402

APPLIED, LATER = sorted(f.name[:14] for f in use.MIGRATIONS.glob("*.sql"))[-2:]
REF = "a" * 20
SECRET_ROW = "Jane Customer 555-0100"


class Scan(unittest.TestCase):
    def test_reads_every_way_the_applications_name_an_object(self):
        found, dynamic = use.scan_text(
            """
            supabase.rpc("plain_call", {}); client.schema('api').rpc('with_schema');
            db.schema("dam")
              .from("other_schema").select(); core().from(`helper`); x.from("bare");
            supabase.rpc<Row[]>("typed"); supabase.storage.from("bucket"); Array.from(items);
            q.from(table); q.rpc(name, {});
            """
        )
        self.assertEqual(
            {(u.kind, u.label) for u in found},
            {("function", "plain_call"), ("function", "api.with_schema"), ("table", "dam.other_schema"),
             ("table", "core.helper"), ("table", "bare"), ("function", "typed")},
        )
        self.assertEqual(dynamic, 2)

    def test_leaves_out_code_that_never_runs_in_the_application(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ("src/a.ts", "src/a.test.ts", "shared-db/b.ts", "node_modules/c.js", "tests/d.ts", "src/types.ts"):
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(f'x.rpc("{Path(name).stem.split(".")[0]}_{len(name)}")')
            self.assertEqual([u.name for u in use.scan_app(root).uses], ["a_8"])


class Harness:
    """A healthy production, one part of which each test breaks."""

    def __init__(self, folder: Path):
        self.folder, self.ledger, self.unusable, self.silent = folder, [APPLIED, LATER], set(), set()
        self.replies: dict[str, tuple[int, str]] = {}
        self.fail_rounds = 99
        self.rounds = 0

    def ask(self, sql: str):
        if "schema_migrations" in sql:
            return {"total": 3000, "applied": self.ledger}
        if "wanted(kind" in sql:
            rows = [{"kind": k, "schema": s, "name": n, "browser": b == "true", "usable": n not in self.unusable or self.rounds > self.fail_rounds, "row": SECRET_ROW}
                    for k, s, n, b in __import__("re").findall(r"\('(\w+)', '(\w*)', '(\w+)', (\w+)\)", sql)]
            return [r for r in rows if r["name"] not in self.silent]
        raise AssertionError(sql)

    def get(self, url: str, headers=None):
        if url == use.PAGES["PopPIM"][0]:
            self.rounds += 1
        for part, reply in self.replies.items():
            if part in url:
                return reply
        if url.endswith(".js"):
            return 200, f'"https://{REF}.supabase.co","sb_publishable_abc"'
        if "/rest/v1/" in url:
            return 401, '{"code":"42501"}'
        for address, text in [*use.PAGES.values(), *use.HEALTH.values()]:
            if url == address:
                return 200, text + '<script src="/assets/index.js"></script>'
        return 404, ""

    def code(self, app, into, get):
        root = into / app
        root.mkdir(parents=True)
        (root / "a.ts").write_text(f'x.rpc("fn_{app.lower()}"); y.from("table_{app.lower()}")')
        return root, "c" * 40

    def check(self, versions=(APPLIED,), **options):
        options = {"get": self.get, "code": self.code, "sleep": lambda _: None, "ask": self.ask, **options}
        return use.check_applications(list(versions), options.pop("ask"), **options)


class Check(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.world = Harness(Path(folder.name))

    def failures(self, **options):
        return {app: row["failures"] for app, row in self.world.check(**options)["applications"].items() if row["failures"]}

    def test_each_application_is_asked_with_its_own_address_and_key(self):
        dam, crm = use.PAGES["PopDAM"][0], use.PAGES["PopCRM"][0]
        self.world.replies = {
            f"{dam}assets/": (200, f'const Us="{"d" * 20}",Vs=`https://${{Us}}.supabase.co`,k="sb_publishable_dam"'),
            f"{crm}assets/": (200, "no address here"),
        }
        self.assertEqual(
            use.public_addresses(self.world.get),
            {"PopPIM": (f"https://{REF}.supabase.co", "sb_publishable_abc"), "PopDAM": (f"https://{'d' * 20}.supabase.co", "sb_publishable_dam")},
        )
        self.assertEqual(self.failures(), {"PopCRM": [use.DATA]})  # it shows none, and gets nobody else's
        del self.world.replies[f"{crm}assets/"]
        # A key the service refuses for one application is that application's failure only.
        answer = self.world.get
        refuse = lambda url, headers=None: (
            (401, '{"message":"Invalid API key"}') if (headers or {}).get("apikey") == "sb_publishable_dam" else answer(url, headers)
        )
        self.assertEqual(self.failures(get=refuse), {"PopDAM": [use.DATA]})

    def test_a_healthy_production_passes_and_names_every_application(self):
        report = self.world.check()
        self.assertTrue(report["passed"], report)
        self.assertEqual(list(report["applications"]), ["PopPIM", "PopDAM", "PopCRM", "DesignFlow"])
        self.assertEqual(self.world.rounds, 2 + 2)  # two clean rounds, each also reads the page for its key

    def test_a_page_needs_the_employees_own_access(self):
        def code(app, into, get):
            root = into / app
            for name in ("src/page.tsx", "workers/job.ts"):
                (root / name).parent.mkdir(parents=True)
                (root / name).write_text('x.from("shared_table")')
            return root, "c" * 40

        def ask(sql):
            report = self.world.ask(sql)
            for row in report if isinstance(report, list) else []:
                row["usable"] = not row["browser"]  # only the server key still has access
            return report
        self.assertEqual(self.failures(code=code, ask=ask), {app: ["table shared_table for employees"] for app in use.APP_REPOSITORIES})
        sql = use.uses_sql([use.Use("table", "", "t", True)])
        self.assertIn("('table', '', 't', true)", sql)
        for role, guarded in (("anon", True), ("authenticated", False), ("service_role", True)):
            self.assertEqual(f"(not w.browser and has_schema_privilege('{role}'" in sql, guarded, role)

    def test_only_read_access_in_the_right_schema_counts(self):
        sql = use.uses_sql([use.Use("table", "", "t")])
        self.assertNotRegex(sql, "INSERT|UPDATE|DELETE")
        # `public` decides an unnamed schema whenever it has the name (#8345).
        self.assertEqual(sql.count("else n.nspname = 'public' or not w.in_public end"), 2)

    def test_refuses_unknown_versions(self):
        for raw in ("", " , ", "20991231235959", "x", f"{APPLIED};drop table x", APPLIED + "\n١٢٣٤٥٦٧٨٩٠١٢٣٤"):
            with self.assertRaises(use.Refused):
                use.parse_versions(raw)
        self.assertEqual(use.parse_versions(f"{LATER}, {APPLIED} {LATER}"), [APPLIED, LATER])

    def test_a_partly_and_a_wholly_failed_apply_get_the_right_list(self):
        for ledger in ([APPLIED, LATER], [APPLIED], []):
            self.world.ledger = ledger
            report = self.world.check((APPLIED, LATER))
            self.assertEqual(report["applied"], ledger)
            self.assertEqual(report["not_applied"], [v for v in (APPLIED, LATER) if v not in ledger])
            self.assertTrue(report["passed"])

    def test_an_unreadable_ledger_judges_nothing(self):
        for reply in (None, [], {}, {"applied": [], "total": 0}, {"total": 5}):
            with self.assertRaises(use.Refused):
                self.world.check(ask=lambda _sql, reply=reply: reply)

    def test_a_lost_object_fails_only_its_application(self):
        self.world.unusable = {"table_popdam"}
        self.assertEqual(self.failures(), {"PopDAM": ["table table_popdam"]})

    def test_partial_result_is_failure(self):
        self.world.silent = {"fn_popcrm"}
        self.assertEqual(self.failures(), {"PopCRM": ["function fn_popcrm"]})

    def test_an_unanswered_question_is_a_failure(self):
        def ask(sql):
            if "wanted(kind" in sql:
                raise tool.VerificationError(SECRET_ROW)
            return self.world.ask(sql)

        self.assertEqual(set(self.failures(ask=ask)), {"PopPIM", "PopDAM", "PopCRM"})

    def test_code_that_cannot_be_read_is_a_failure(self):
        def code(app, into, get):
            raise OSError("no network")

        self.assertEqual(self.failures(code=code), {app: ["database check"] for app in use.APP_REPOSITORIES})

    def test_a_running_version_nobody_states_is_a_failure(self):
        self.assertEqual(self.failures(code=lambda *a: (self.world.code(*a)[0], None)), {app: ["running version"] for app in use.APP_REPOSITORIES})

    def test_one_missed_version_reply_is_not_a_failure(self):
        good, waits = (200, json.dumps({"git_sha": "a" * 40})), []
        replies = iter([(0, ""), (200, "<html>"), good])
        self.assertEqual(use.running_commit("PopDAM", lambda url: next(replies), waits.append), "a" * 40)
        self.assertEqual(len(waits), 2)
        self.assertIsNone(use.running_commit("PopDAM", lambda url: (502, ""), waits.append))
        self.assertEqual(len(waits), 5)

    def test_requires_expected_body(self):
        self.world.replies = {"dam.designflow.app": (200, "<h1>Something went wrong</h1>")}
        self.assertEqual(self.failures(), {"PopDAM": [use.DATA, "page"]})  # no page, so no address either
        self.world.replies = {"api.designflow.app": (200, '{"status":"DOWN"}')}
        self.assertEqual(self.failures(), {"DesignFlow": ["server health"]})

    def test_a_data_service_that_lost_the_table_fails(self):
        for reply in ((404, '{"code":"PGRST205"}'), (200, "<html>"), (0, ""), (503, '{"code":"PGRST002"}'), (401, '{"message":"no key"}')):
            self.world.replies = {"/rest/v1/assets": reply}
            self.assertEqual(self.failures(), {"PopDAM": ["live data"]}, reply)

    def test_one_lucky_round_is_not_health(self):
        self.world.unusable, self.world.fail_rounds = {"fn_poppim"}, 9  # clean only in the fifth and last round
        report = self.world.check(rounds=5)
        self.assertFalse(report["passed"])
        self.assertTrue(report["unsteady"])
        self.assertIn("only now and then", use.render(report))

    def test_a_short_interruption_recovers(self):
        self.world.unusable, self.world.fail_rounds = {"fn_poppim"}, 3
        self.assertTrue(self.world.check()["passed"])

    def test_a_known_gap_is_reported_and_never_counted(self):
        def code(app, into, get):
            root, commit = self.world.code(app, into, get)
            (root / "b.ts").write_text('x.schema("dam").from("sku_human_description")')
            return root, commit

        self.world.unusable = {"sku_human_description"}
        gap = {("PopDAM", "table dam.sku_human_description")}
        with unittest.mock.patch.object(use, "listed_failures", return_value=[]), unittest.mock.patch.object(use, "KNOWN_GAPS", gap):
            report = self.world.check(code=code)
        self.assertEqual(report["applications"]["PopDAM"]["known"], ["table dam.sku_human_description"])
        self.assertEqual(report["applications"]["PopCRM"]["failures"], ["table dam.sku_human_description"])


class AugustList(unittest.TestCase):
    def app(self, text):
        return use.AppUse(frozenset(), 0, text)

    def test_only_what_the_application_still_names_is_asked_for(self):
        asked = []
        self.assertEqual(use.listed_failures("PopCRM", self.app("nothing listed here"), asked.append), [])
        self.assertEqual(asked, [])

    def test_a_silent_database_fails_and_only_our_own_name_is_reported(self):
        self.assertEqual(
            use.listed_failures("PopPIM", self.app('from("product_sample")'), lambda _sql: None),
            ["access to pim.product_sample"],
        )

    def test_retired_entries_are_still_real_entries(self):
        listed = {r.qualified for spec in tool.APP_MANIFEST.values() for r in spec.relations}
        self.assertLessEqual(use.RETIRED, listed)


class Published(unittest.TestCase):
    def run_tool(self, query, **options):
        with tempfile.TemporaryDirectory() as folder:
            world, out, err = Harness(Path(folder)), io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = tool.check_promotion(APPLIED, Path(folder) / "out", REF, "token-value", query=query(world),
                                            get=world.get, code=world.code, sleep=lambda _: None, **options)
            files = "".join(f.read_text(encoding="utf-8") for f in (Path(folder) / "out").glob("*"))
            return code, out.getvalue() + err.getvalue() + files

    def test_report_has_no_row_data(self):
        def broken(world):
            world.unusable = {"table_popdam"}
            world.replies = {"crm.designflow.app": (500, SECRET_ROW)}
            return lambda ref, token, sql: [{"report": world.ask(sql)}]

        code, text = self.run_tool(broken)
        self.assertEqual(code, 1)
        self.assertIn("table table_popdam", text)
        for private in (SECRET_ROW, "Jane", REF, "token-value", "sb_publishable"):
            self.assertNotIn(private, text)

    def test_an_error_text_is_never_published(self):
        def refused(_world):
            def query(*_):
                raise OSError(f"{REF} {SECRET_ROW}")
            return query

        code, text = self.run_tool(refused)
        self.assertEqual(code, 2)
        self.assertNotIn(REF, text)
        self.assertNotIn("Jane", text)


class RealReplies(unittest.TestCase):
    def test_times_out_as_failure(self):
        class Slow(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                if self.path == "/slow":
                    time.sleep(1.5)
                self.send_response(500 if self.path == "/error" else 200)
                self.end_headers()
                with contextlib.suppress(OSError):
                    self.wfile.write(json.dumps({"ok": True}).encode())

            def log_message(self, *_):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{server.server_port}"
        self.assertEqual(use.fetch(base + "/slow", timeout=0.3), (0, ""))
        self.assertEqual(use.fetch(base + "/error"), (500, '{"ok": true}'))
        self.assertEqual(use.fetch(base + "/fine"), (200, '{"ok": true}'))
        self.assertEqual(use.fetch("http://127.0.0.1:1/none", timeout=0.5), (0, ""))


if __name__ == "__main__":
    unittest.main()
