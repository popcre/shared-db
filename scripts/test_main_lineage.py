import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from main_lineage import RENAMED, renamed_commits, require_on_main
from historical_preview_recovery import prove_pr_authored
from production_business_risk_gate import (
    PREVIEW_PRODUCER_PATHS, RiskGateError, authored_merge, prove_activation, prove_preview_producer_matches_main,
)

FORWARD = "docs/verification/issue-1039-production-risk-activation-forward-proof.md"


class MainLineageTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name)
        self.git("init", "-q", "-b", "main")
        for key, value in (("user.email", "t@example.invalid"), ("user.name", "t"), ("core.autocrlf", "false"), ("commit.gpgsign", "false")):
            self.git("config", key, value)
        self.original = self.commit("policy", {FORWARD: "proof\n"})
        self.main = self.commit("later", {"later.txt": "1\n"})
        # A second, unrelated history with the same files: main after renumbering.
        self.git("checkout", "-q", "--orphan", "rewritten")
        self.renamed = self.commit("policy", {FORWARD: "proof\n"})
        self.new_main = self.commit("later", {"later.txt": "1\n"})

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, check=True, text=True, capture_output=True).stdout.strip()

    def commit(self, message, files):
        for name, text in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", message)
        return self.git("rev-parse", "HEAD")

    def with_map(self, text):
        return self.commit("map", {RENAMED: text if isinstance(text, str) else json.dumps(text)})

    def activate(self, main, sha=None, recorded=None):
        data = {"shared_db_pr": 1021, "ai_devops_pr": 24, "shared_db_merge_sha": sha or self.original,
                "ai_devops_merge_sha": "a" * 40, "forward_test_path": FORWARD,
                "forward_test_sha256": hashlib.sha256(b"proof\n").hexdigest()}
        answers = {"1021": recorded or self.original, "24": "a" * 40}
        prove_activation(data, main_sha=main, repo_root=self.repo,
                         api=lambda path: {"merged": True, "merge_commit_sha": answers[path.rsplit("/", 1)[1]]})

    def test_before_renumbering_the_plain_ancestor_test_decides(self):
        self.assertEqual(require_on_main(self.original, self.main, self.repo), self.original)
        self.activate(self.main)
        with self.assertRaises(subprocess.CalledProcessError):
            require_on_main(self.renamed, self.main, self.repo)

    def test_after_renumbering_a_recorded_new_id_on_main_passes(self):
        main = self.with_map({self.original: self.renamed})
        self.assertEqual(require_on_main(self.original, main, self.repo), self.renamed)
        self.activate(main)

    def test_after_renumbering_without_an_entry_it_refuses(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.activate(self.new_main)
        main = self.with_map({"b" * 40: self.renamed})
        with self.assertRaises(subprocess.CalledProcessError):
            require_on_main(self.original, main, self.repo)

    def test_an_entry_that_is_not_on_main_refuses(self):
        main = self.with_map({self.original: self.main})
        with self.assertRaises(subprocess.CalledProcessError):
            require_on_main(self.original, main, self.repo)

    def test_an_uncommitted_map_is_ignored(self):
        path = self.repo / RENAMED
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({self.original: self.renamed}), encoding="utf-8")
        with self.assertRaises(subprocess.CalledProcessError):
            require_on_main(self.original, self.new_main, self.repo)

    def test_the_recorded_pull_request_must_still_match(self):
        main = self.with_map({self.original: self.renamed})
        with self.assertRaises(RiskGateError):
            self.activate(main, recorded="c" * 40)

    def test_a_malformed_map_refuses(self):
        o, n = self.original, self.renamed
        for text in ("[]x", "[1]", json.dumps({o: n[:12]}), json.dumps({o: None}), f'{{"{o}":"{n}","{o}":"{n}"}}', json.dumps({o: n, "b" * 40: n})):
            with self.subTest(text=text[:20]), self.assertRaises(ValueError):
                renamed_commits(self.with_map(text), self.repo)

    def test_recovery_proof_follows_only_a_proved_entry(self):
        version = "20260101000000"
        name = f"supabase/migrations/{version}_a.sql"

        def recover(main):
            return prove_pr_authored(7, main, [version], self.repo, lambda path: (
                [{"filename": name, "status": "added"}] if "/files" in path
                else {"merged": True, "merge_commit_sha": self.original}))

        self.new_main = self.commit("migration", {name: "select 1;\n"})
        with self.assertRaises(subprocess.CalledProcessError):
            recover(self.new_main)
        # The record keeps GitHub's own id, which later steps compare live.
        self.assertEqual(recover(self.with_map({self.original: self.renamed})), self.original)
        with self.assertRaises(subprocess.CalledProcessError):
            recover(self.with_map({self.original: self.main}))

    def test_producer_pin_follows_only_a_proved_entry(self):
        def pin(main, ref):
            def api(path):
                self.assertIn("/compare/", path)
                return {"status": "diverged", "behind_by": 1}
            prove_preview_producer_matches_main(ref, authored_merge(self.original), main, api, repo_root=self.repo)

        main = self.with_map({self.original: self.renamed})
        pin(main, self.renamed)
        for refused in (self.new_main, self.with_map({self.original: self.main})):
            with self.assertRaisesRegex(RiskGateError, "not contained in the history of exact main"):
                pin(refused, self.renamed)
        self.assertIn("scripts/main_lineage.py", PREVIEW_PRODUCER_PATHS)

    def test_command_line_reports_both_outcomes(self):
        main = self.with_map({self.original: self.renamed})
        script = str(Path(__file__).with_name("main_lineage.py"))
        for sha, code in ((self.original, 0), (self.main, 1), ("abc", 1)):
            done = subprocess.run([sys.executable, script, sha, main], cwd=self.repo, capture_output=True, text=True)
            self.assertEqual(done.returncode, code, done.stderr)


if __name__ == "__main__":
    unittest.main()
