#!/usr/bin/env python3
"""Prove that a merged commit is part of exact main, also after main was renumbered.

GitHub keeps recording a pull request's ORIGINAL merge commit id. If the
history of main is ever rewritten, that commit is on main under a new id, and a
plain ancestor test would refuse every production change for good.

The proof stays an ancestor test. The only addition: when the recorded id is not
on main, its new id may be read from RENAMED as committed ON THAT EXACT MAIN
(never from the working tree), and the new id must itself be an ancestor of
main. No file, no entry, a malformed file or an off-main target all refuse.
While RENAMED does not exist, the result is exactly the plain ancestor test.
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

RENAMED = "config/renamed-main-commits.json"
SHA = re.compile(r"[0-9a-f]{40}")


def _git(repo: Path | str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=repo, text=True, encoding="utf-8", capture_output=True)


def renamed_commits(main_sha: str, repo: Path | str) -> dict[str, str]:
    listed = _git(repo, "ls-tree", "--name-only", main_sha, "--", RENAMED)
    listed.check_returncode()
    if not listed.stdout.strip():
        return {}
    shown = _git(repo, "show", f"{main_sha}:{RENAMED}")
    shown.check_returncode()
    pairs = json.loads(shown.stdout, object_pairs_hook=list)
    if not isinstance(pairs, list) or any(
        not isinstance(pair, tuple) or not all(isinstance(v, str) and SHA.fullmatch(v) for v in pair) for pair in pairs
    ):
        raise ValueError(f"{RENAMED} must map exact old commit ids to exact new commit ids")
    if len({old for old, _ in pairs}) != len(pairs) or len({new for _, new in pairs}) != len(pairs):
        raise ValueError(f"{RENAMED} names a commit more than once")
    return dict(pairs)


def require_on_main(sha: str, main_sha: str, repo: Path | str) -> str:
    """Return the id under which `sha` is on main; raise when it is not proved."""
    direct = _git(repo, "merge-base", "--is-ancestor", sha, main_sha)
    if direct.returncode == 0:
        return sha
    renamed = renamed_commits(main_sha, repo).get(sha)
    if renamed is None:
        direct.check_returncode()
    _git(repo, "merge-base", "--is-ancestor", renamed, main_sha).check_returncode()
    return renamed


if __name__ == "__main__":
    if len(sys.argv) != 3 or not all(SHA.fullmatch(value) for value in sys.argv[1:]):
        sys.exit("usage: main_lineage.py MERGE_SHA MAIN_SHA (exact 40-character ids)")
    try:
        print(require_on_main(sys.argv[1], sys.argv[2], Path.cwd()))
    except (subprocess.CalledProcessError, ValueError) as exc:
        sys.exit(f"{sys.argv[1]} is not proved on main {sys.argv[2]}: {exc}")
