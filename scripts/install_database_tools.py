#!/usr/bin/env python3
"""Install the exact database programs our workflows run, checked by content (#8182).

    python scripts/install_database_tools.py supabase
    python scripts/install_database_tools.py psql

These programs run beside production database credentials. A version *name* does
not prove which program runs (#688), so every download
is compared with the SHA-256 below BEFORE anything in it is executed. A
different file, or a platform that is not listed, stops the job.

This table is the only place these versions are written. The Python driver is
pinned the same way in config/database-driver-requirements.txt.

Supabase hashes: the digests GitHub publishes for release v2.105.0.
PostgreSQL hashes: the signed index of the PGDG archive, suite
resolute-pgdg-archive, which keeps every build it has published.
"""
from __future__ import annotations

import hashlib
import os
import platform
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

SUPABASE_VERSION = "2.105.0"
_SUPABASE = f"https://github.com/supabase/cli/releases/download/v{SUPABASE_VERSION}/supabase_{SUPABASE_VERSION}_linux_"
SUPABASE = {
    "x86_64": (_SUPABASE + "amd64.tar.gz", "11ac4410c11e8b03f0cc7fd9316d68146695b0e06115a0663364b07e7feb6db8"),
    "aarch64": (_SUPABASE + "arm64.tar.gz", "7e090059cdd28e2a6233298f2ff7b7c819e0fac040b975561c80ca5b8a583b56"),
}

PSQL_BUILD = "18.7-1.pgdg26.04+5"
_PGDG = "https://apt-archive.postgresql.org/pub/repos/apt/pool/"
PSQL = {
    ("x86_64", "26.04"): {
        "postgresql-client-18": (
            _PGDG + "main/p/postgresql-18/postgresql-client-18_18.7-1.pgdg26.04%2B5_amd64.deb",
            "7f87faf871f9f0beb6035af03d0a3680d9eb2677370de8035012aa4b016f9877",
        ),
        "libpq5": (
            _PGDG + "18/p/postgresql-18/libpq5_18.7-1.pgdg26.04%2B5_amd64.deb",
            "532223c1c952183b9de0435a2923853d5ef5d8c405a253bc6b36bd7adfec25c8",
        ),
    },
}


class ToolRefused(RuntimeError):
    """The tool is not the one we tested. Never retried."""


class DownloadUnavailable(RuntimeError):
    """The network or mirror failed; says nothing about the change under review."""


def fetch(url: str, sha256: str, target: Path) -> Path:
    """Download within a bounded budget (at most 3 minutes) and prove the bytes."""
    target.parent.mkdir(parents=True, exist_ok=True)
    for _attempt in range(3):
        done = subprocess.run(["curl", "-fsSL", "--connect-timeout", "15", "--max-time", "60", "-o", str(target), url])
        if done.returncode == 0:
            break
    else:
        raise DownloadUnavailable(f"could not download {url} after 3 attempts")
    actual = hashlib.sha256(target.read_bytes()).hexdigest()
    if actual != sha256:
        target.unlink()
        raise ToolRefused(f"{url} has SHA-256 {actual}, expected {sha256}; nothing from it was run")
    return target


def publish(variable: str, value: str) -> None:
    """Append to GITHUB_PATH / GITHUB_ENV so later steps of the job see it."""
    with open(os.environ[variable], "a", encoding="utf-8") as handle:
        handle.write(value + "\n")


def version_of(program: Path, cwd: Path) -> str:
    # Never from a directory holding a file named `supabase`: the CLI crashes there.
    done = subprocess.run([str(program), "--version"], cwd=cwd, check=True, capture_output=True, text=True)
    return done.stdout.strip()


def install_supabase(work: Path) -> None:
    machine = platform.machine()
    if platform.system() != "Linux" or machine not in SUPABASE:
        raise ToolRefused(f"no tested Supabase CLI is recorded for {platform.system()} {machine}")
    archive = fetch(*SUPABASE[machine], work / "supabase.tar.gz")
    target = work / "supabase-cli"
    with tarfile.open(archive) as bundle:
        bundle.extractall(target, filter="data")
    program = target / "supabase"
    found = version_of(program, work)
    if found != SUPABASE_VERSION:
        raise ToolRefused(f"the Supabase CLI reports {found!r}, expected {SUPABASE_VERSION}")
    publish("GITHUB_PATH", str(target))
    # supabase/setup-cli set this for versions before 2.108.0; local stacks need it.
    if not os.environ.get("SUPABASE_INTERNAL_IMAGE_REGISTRY"):
        publish("GITHUB_ENV", "SUPABASE_INTERNAL_IMAGE_REGISTRY=ghcr.io")
    print(f"Supabase CLI {found}, program SHA-256 {hashlib.sha256(program.read_bytes()).hexdigest()}")


def installed_psql_is_exact(packages: list[str]) -> bool:
    """True when the runner image already carries this very build, unmodified."""
    for package in packages:
        query = subprocess.run(
            ["dpkg-query", "-W", "-f", "${Status} ${Version}", package], capture_output=True, text=True)
        if query.returncode != 0 or query.stdout != f"install ok installed {PSQL_BUILD}":
            print(f"runner image has {package}: {query.stdout or 'not installed'}")
            return False
    verified = subprocess.run(["dpkg", "--verify", *packages], capture_output=True, text=True)
    if verified.returncode != 0 or verified.stdout.strip():
        print(f"runner image client was modified: {verified.stdout.strip()[:300]}")
        return False
    # Another psql earlier on the search path would bypass the package just verified.
    if shutil.which("psql") != "/usr/bin/psql":
        print(f"runner image runs {shutil.which('psql')}, not the verified package")
        return False
    found = subprocess.run(["psql", "--version"], capture_output=True, text=True)
    return found.returncode == 0 and PSQL_BUILD in found.stdout


def install_psql(work: Path) -> None:
    release = platform.freedesktop_os_release().get("VERSION_ID") if platform.system() == "Linux" else None
    packages = PSQL.get((platform.machine(), release))
    if packages is None:
        raise ToolRefused(
            f"no tested PostgreSQL client is recorded for {platform.system()} {release} {platform.machine()}")
    if installed_psql_is_exact(list(packages)):
        print(f"psql {PSQL_BUILD} is already on the runner image and unmodified")
        return
    root = work / "psql"
    for name, (url, sha256) in packages.items():
        package = fetch(url, sha256, work / f"{name}.deb")
        subprocess.run(["dpkg-deb", "-x", str(package), str(root)], check=True)
    wrapper = work / "psql-bin" / "psql"
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    libraries = f"{root}/usr/lib/{platform.machine()}-linux-gnu"
    wrapper.write_text(
        f'#!/bin/sh\nLD_LIBRARY_PATH="{libraries}" exec "{root}/usr/lib/postgresql/18/bin/psql" "$@"\n',
        encoding="utf-8")
    wrapper.chmod(0o755)
    found = version_of(wrapper, work)
    if PSQL_BUILD not in found:
        raise ToolRefused(f"psql reports {found!r}, expected build {PSQL_BUILD}")
    publish("GITHUB_PATH", str(wrapper.parent))
    print(f"installed {found}")


INSTALLERS = {"supabase": install_supabase, "psql": install_psql}
NAMES = {"supabase": "Supabase CLI", "psql": "PostgreSQL client"}


def main(argv: list[str]) -> int:
    if len(argv) != 1 or argv[0] not in INSTALLERS:
        print(f"usage: install_database_tools.py {{{'|'.join(INSTALLERS)}}}", file=sys.stderr)
        return 2
    temp = Path(os.environ["RUNNER_TEMP"])
    try:
        INSTALLERS[argv[0]](temp / "database-tools")
        return 0
    except DownloadUnavailable as error:
        # Named, so nobody mistakes a stalled mirror for a fault in the change (#1261).
        message = (f"CI INFRASTRUCTURE: {NAMES[argv[0]]} unavailable: {error} "
                   "(NOT a fault in the change under review); NO MIGRATION WAS APPLIED")
        evidence = os.environ.get("REFUND_FAULT_EVIDENCE") or str(temp / "refund-fault-evidence.log")
        with open(evidence, "a", encoding="utf-8") as handle:
            handle.write(message + "\n")
        print(f"::error::{message}")
    except ToolRefused as error:
        print(f"::error::Untested database tool refused: {error}")
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
