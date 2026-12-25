"""The database programs our workflows run are checked by content (#8182)."""
from __future__ import annotations

import contextlib
import hashlib
import io
import os
import re
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import install_database_tools as tools

ROOT = Path(__file__).resolve().parents[1]
REQUIREMENTS = ROOT / "config" / "database-driver-requirements.txt"


def supabase_archive() -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as bundle:
        for name in ("supabase", "supabase-go"):
            info = tarfile.TarInfo(name)
            info.size, info.mode = 4, 0o755
            bundle.addfile(info, io.BytesIO(b"test"))
    return buffer.getvalue()


class InstallTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.temp = Path(folder.name)
        env = {"RUNNER_TEMP": str(self.temp), "GITHUB_PATH": str(self.temp / "path"), "GITHUB_ENV": str(self.temp / "env")}
        self.patch(mock.patch.dict(os.environ, env))
        for name in ("REFUND_FAULT_EVIDENCE", "SUPABASE_INTERNAL_IMAGE_REGISTRY"):
            os.environ.pop(name, None)
        self.patch(mock.patch.object(tools.platform, "system", return_value="Linux"))
        self.machine = self.patch(mock.patch.object(tools.platform, "machine", return_value="x86_64"))
        self.release = self.patch(mock.patch.object(
            tools.platform, "freedesktop_os_release", return_value={"VERSION_ID": "26.04"}))
        self.payload = supabase_archive()
        self.curl_codes = []
        self.installed = {}
        self.modified = ""
        self.versions = {"supabase": tools.SUPABASE_VERSION, "psql": f"psql (PostgreSQL) 18.7 (Ubuntu {tools.PSQL_BUILD})"}
        self.calls = []
        self.patch(mock.patch.object(tools.subprocess, "run", side_effect=self.fake_run))
        self.found = self.patch(mock.patch.object(tools.shutil, "which", return_value="/usr/bin/psql"))

    def patch(self, patcher):
        value = patcher.start()
        self.addCleanup(patcher.stop)
        return value

    def fake_run(self, command, **_options):
        self.calls.append(command)
        program = Path(command[0]).name
        code, out = 0, ""
        if program == "curl":
            code = self.curl_codes.pop(0) if self.curl_codes else 0
            if code == 0:
                Path(command[command.index("-o") + 1]).write_bytes(self.payload)
        elif program == "dpkg-query":
            version = self.installed.get(command[-1])
            code, out = (0, f"install ok installed {version}") if version else (1, "")
        elif program == "dpkg":
            out = self.modified
        elif program in self.versions:
            out = self.versions[program] + "\n"
        return subprocess.CompletedProcess(command, code, out, "")

    def run_tool(self, name):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = tools.main([name])
        return code, output.getvalue()

    def ran(self, program):
        return [call for call in self.calls if Path(call[0]).name == program]

    def accept_payload(self):
        digest = hashlib.sha256(self.payload).hexdigest()
        self.patch(mock.patch.dict(tools.SUPABASE, {key: (url, digest) for key, (url, _) in tools.SUPABASE.items()}))
        self.patch(mock.patch.dict(tools.PSQL, {
            key: {name: (url, digest) for name, (url, _) in value.items()} for key, value in tools.PSQL.items()}))

    def test_refuses_wrong_hash_and_runs_nothing(self):
        for name, program in (("supabase", "supabase"), ("psql", "dpkg-deb")):
            code, output = self.run_tool(name)
            self.assertEqual(code, 1)
            self.assertIn("Untested database tool refused", output)
            self.assertEqual(self.ran(program), [])
        self.assertFalse((self.temp / "path").exists())

    def test_refuses_an_unlisted_platform_before_downloading(self):
        self.machine.return_value = "riscv64"
        self.assertEqual([self.run_tool(name)[0] for name in ("supabase", "psql")], [1, 1])
        self.machine.return_value = "x86_64"
        self.release.return_value = {"VERSION_ID": "24.04"}
        self.assertEqual(self.run_tool("psql")[0], 1)
        self.assertEqual(self.ran("curl"), [])

    def test_installs_supabase_on_each_listed_platform(self):
        self.accept_payload()
        for machine in tools.SUPABASE:
            self.machine.return_value = machine
            self.assertEqual(self.run_tool("supabase")[0], 0)
        self.assertIn(str(self.temp / "database-tools" / "supabase-cli"), (self.temp / "path").read_text())
        self.assertIn("SUPABASE_INTERNAL_IMAGE_REGISTRY=ghcr.io", (self.temp / "env").read_text())

    def test_refuses_a_program_reporting_another_version(self):
        self.accept_payload()
        self.versions = {"supabase": "2.106.0", "psql": "psql (PostgreSQL) 18.8"}
        self.assertEqual([self.run_tool(name)[0] for name in ("supabase", "psql")], [1, 1])
        self.assertFalse((self.temp / "path").exists())

    def test_the_exact_unmodified_image_client_is_used_without_a_download(self):
        self.installed = dict.fromkeys(("postgresql-client-18", "libpq5"), tools.PSQL_BUILD)
        self.assertEqual(self.run_tool("psql")[0], 0)
        self.assertEqual(self.ran("curl"), [])
        self.assertTrue(self.ran("psql"), "a present client must be executed, not assumed")

    def test_a_present_client_that_does_not_run_is_not_accepted(self):
        self.accept_payload()
        self.installed = dict.fromkeys(("postgresql-client-18", "libpq5"), tools.PSQL_BUILD)
        self.versions = {"psql": "broken"}
        self.assertEqual(self.run_tool("psql")[0], 1)
        self.assertFalse((self.temp / "path").exists())

    def test_another_client_earlier_on_the_search_path_is_not_accepted(self):
        self.accept_payload()
        self.installed = dict.fromkeys(("postgresql-client-18", "libpq5"), tools.PSQL_BUILD)
        self.found.return_value = "/usr/local/bin/psql"
        self.assertEqual(self.run_tool("psql")[0], 0)
        self.assertEqual(len(self.ran("curl")), 2)

    def test_a_different_or_modified_image_client_is_replaced(self):
        self.accept_payload()
        exact = dict.fromkeys(("postgresql-client-18", "libpq5"), tools.PSQL_BUILD)
        cases = [({**exact, "libpq5": "18.8-1.pgdg26.04+1"}, ""), ({"postgresql-client-18": "17.1"}, ""), ({}, ""),
                 (exact, "??5?????? /usr/lib/postgresql/18/bin/psql")]
        for self.installed, self.modified in cases:
            self.calls.clear()
            self.assertEqual(self.run_tool("psql")[0], 0)
            self.assertEqual(len(self.ran("curl")), 2)
            self.assertTrue(self.ran("psql"), "the installed client must be executed")
        self.assertIn("psql-bin", (self.temp / "path").read_text())

    def test_a_stalled_mirror_is_retried_then_named_as_infrastructure(self):
        self.accept_payload()
        self.curl_codes = [28, 28]
        self.assertEqual(self.run_tool("supabase")[0], 0)
        self.curl_codes = [28, 28, 28]
        code, output = self.run_tool("supabase")
        self.assertEqual(code, 1)
        self.assertIn("::error::CI INFRASTRUCTURE: Supabase CLI unavailable", output)
        self.curl_codes = [28, 28, 28]
        self.assertIn("::error::CI INFRASTRUCTURE: PostgreSQL client unavailable", self.run_tool("psql")[1])
        self.assertIn("NO MIGRATION WAS APPLIED", (self.temp / "refund-fault-evidence.log").read_text())
        for call in self.ran("curl"):
            self.assertIn("--max-time", call)


class WorkflowTests(unittest.TestCase):
    def test_requires_hashes_for_every_driver_install(self):
        found = 0
        for path in (ROOT / ".github" / "workflows").glob("*.yml"):
            for line in path.read_text(encoding="utf-8").splitlines():
                if re.search(r"\bpip3? install\b", line):
                    found += 1
                    self.assertIn("--require-hashes -r", line, path.name)
        self.assertEqual(found, 4)

    def test_no_floating_versions(self):
        for path in (ROOT / ".github" / "workflows").glob("*.yml"):
            text = path.read_text(encoding="utf-8")
            self.assertNotRegex(text, r"(?m)^\s+version:\s*['\"]?latest\b", path.name)
            self.assertNotIn("supabase/setup-cli", text, path.name)

    def test_every_driver_requirement_is_exact_and_hashed(self):
        entries = re.sub(r"\\\r?\n", " ", REQUIREMENTS.read_text(encoding="utf-8")).splitlines()
        entries = [entry for entry in entries if entry.strip() and not entry.startswith("#")]
        self.assertEqual(len(entries), 3)
        for entry in entries:
            self.assertRegex(entry, r"^[a-z-]+==[\d.]+(\s+--hash=sha256:[0-9a-f]{64})+$")


if __name__ == "__main__":
    unittest.main()
