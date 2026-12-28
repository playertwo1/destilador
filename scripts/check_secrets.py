"""Scan tracked repository files for sensitive files and secret token patterns.

Cross-platform Python equivalent of the secret-scan job in .github/workflows/ci.yml.

Usage:
    python scripts/check_secrets.py
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

SENSITIVE_FILE_RE = re.compile(
    r"(\.keystore$|\.jks$|(^|/)key\.properties$|(^|/)\.env(\..+)?$|\.pem$|\.p12$|\.pfx$|\.key$)"
)
ALLOWLISTED_FILE_RE = re.compile(r"(^|/)\.env\.example$")

# Build token patterns without embedding literal matches that could trip scanners.
_TOKEN_PATTERNS = (
    "AKIA[0-9A-Z]{16}",
    "ghp_[A-Za-z0-9]{36}",
    "gho_[A-Za-z0-9]{36}",
    "github_pat_[A-Za-z0-9_]{20,}",
    "sk-(ant-|proj-)[A-Za-z0-9_-]{20,}",
    "sk-[A-Za-z0-9]{20,}",
    "xox[baprs]-[A-Za-z0-9-]{10,}",
    "AIza[0-9A-Za-z_-]{35}",
    "-----BEGIN (RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----",
)
TOKEN_PATTERN = "(" + "|".join(_TOKEN_PATTERNS) + ")"
TOKEN_RE = re.compile(TOKEN_PATTERN)


def find_sensitive_files(tracked_files: list[str]) -> list[str]:
    bad: list[str] = []
    for path in tracked_files:
        normalized = path.replace("\\", "/").strip()
        if not normalized:
            continue
        if SENSITIVE_FILE_RE.search(normalized) and not ALLOWLISTED_FILE_RE.search(normalized):
            bad.append(normalized)
    return bad


def scan_text_for_secrets(content: str) -> list[tuple[int, str]]:
    matches: list[tuple[int, str]] = []
    for lineno, line in enumerate(content.splitlines(), start=1):
        if TOKEN_RE.search(line):
            matches.append((lineno, line))
    return matches


def run_secret_scan(repo_root: Path = REPO_ROOT) -> tuple[bool, list[str]]:
    errors: list[str] = []

    ls_proc = subprocess.run(
        ["git", "ls-files"],
        cwd=repo_root,
        capture_output=True,
        text=True,
        check=False,
    )
    if ls_proc.returncode != 0:
        return False, [f"ERROR: git ls-files failed (exit {ls_proc.returncode}): {ls_proc.stderr}"]

    bad_files = find_sensitive_files(ls_proc.stdout.splitlines())
    if bad_files:
        errors.append("ERROR: tracked sensitive files detected:\n" + "\n".join(bad_files))

    grep_proc = subprocess.run(
        [
            "git",
            "grep",
            "-nE",
            TOKEN_PATTERN,
            "--",
            ".",
            ":!.t3-swarm/",
        ],
        cwd=repo_root,
        capture_output=True,
        text=True,
        check=False,
    )
    if grep_proc.returncode >= 2:
        return False, [f"ERROR: git grep failed (exit {grep_proc.returncode}): {grep_proc.stderr}"]
    if grep_proc.returncode == 0 and grep_proc.stdout.strip():
        errors.append("ERROR: possible secret patterns detected:\n" + grep_proc.stdout.strip())

    return len(errors) == 0, errors


def main() -> int:
    ok, errors = run_secret_scan()
    if not ok:
        for err in errors:
            print(err, file=sys.stderr)
        return 1
    print("OK: no sensitive files or secret patterns detected.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
