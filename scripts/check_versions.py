"""Verify version consistency across Python and Flutter manifests.

Usage:
    python scripts/check_versions.py
    python scripts/check_versions.py --expected 0.1.0-alpha.1
"""

from __future__ import annotations

import argparse
import re
import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

_SEMVER_RE = re.compile(
    r"^(?P<major>\d+)\.(?P<minor>\d+)\.(?P<patch>\d+)"
    r"(?:-(?P<pre_tag>alpha|beta|rc)\.(?P<pre_num>\d+))?"
    r"(?:\+(?P<build>\d+))?$"
)
_PEP440_RE = re.compile(
    r"^(?P<major>\d+)\.(?P<minor>\d+)\.(?P<patch>\d+)"
    r"(?:(?P<pre_tag>a|b|rc)(?P<pre_num>\d+))?$"
)
_PEP440_TAG_MAP = {"a": "alpha", "b": "beta", "rc": "rc"}

CanonicalVersion = tuple[int, int, int, str | None, int | None]


def parse_semver(raw: str) -> CanonicalVersion:
    match = _SEMVER_RE.match(raw.strip())
    if not match:
        raise ValueError(f"Invalid SemVer string: {raw!r}")
    pre_tag = match.group("pre_tag")
    pre_num = int(match.group("pre_num")) if match.group("pre_num") else None
    return (
        int(match.group("major")),
        int(match.group("minor")),
        int(match.group("patch")),
        pre_tag,
        pre_num,
    )


def parse_pep440(raw: str) -> CanonicalVersion:
    match = _PEP440_RE.match(raw.strip())
    if not match:
        raise ValueError(f"Invalid PEP 440 version string: {raw!r}")
    raw_tag = match.group("pre_tag")
    pre_tag = _PEP440_TAG_MAP[raw_tag] if raw_tag else None
    pre_num = int(match.group("pre_num")) if match.group("pre_num") else None
    return (
        int(match.group("major")),
        int(match.group("minor")),
        int(match.group("patch")),
        pre_tag,
        pre_num,
    )


def read_domain_version(repo_root: Path = REPO_ROOT) -> str:
    content = (repo_root / "packages" / "domain" / "version.py").read_text(encoding="utf-8")
    match = re.search(r'^APP_VERSION\s*=\s*"([^"]+)"', content, re.MULTILINE)
    if not match:
        raise ValueError("APP_VERSION not found in packages/domain/version.py")
    return match.group(1)


def read_pyproject_version(repo_root: Path = REPO_ROOT) -> str:
    data = tomllib.loads((repo_root / "pyproject.toml").read_text(encoding="utf-8"))
    version = data.get("project", {}).get("version")
    if not isinstance(version, str) or not version.strip():
        raise ValueError("[project].version not found in pyproject.toml")
    return version.strip()


def read_pubspec_version(repo_root: Path = REPO_ROOT) -> str:
    content = (repo_root / "apps" / "client" / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^\s*version:\s*([^\s#]+)", content, re.MULTILINE)
    if not match:
        raise ValueError("version not found in apps/client/pubspec.yaml")
    return match.group(1)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check version alignment across manifests.")
    parser.add_argument(
        "--expected",
        default="",
        help="Optional expected canonical SemVer string (e.g. 0.1.0-alpha.1).",
    )
    args = parser.parse_args(argv)

    domain_raw = read_domain_version()
    pyproject_raw = read_pyproject_version()
    pubspec_raw = read_pubspec_version()

    domain_ver = parse_semver(domain_raw)
    pyproject_ver = parse_pep440(pyproject_raw)
    pubspec_ver = parse_semver(pubspec_raw)

    errors: list[str] = []
    if domain_ver != pyproject_ver:
        errors.append(
            f"packages/domain/version.py ({domain_raw}) != pyproject.toml ({pyproject_raw})"
        )
    if domain_ver != pubspec_ver:
        errors.append(
            f"packages/domain/version.py ({domain_raw}) != apps/client/pubspec.yaml ({pubspec_raw})"
        )
    if args.expected.strip():
        expected_ver = parse_semver(args.expected.strip())
        if domain_ver != expected_ver:
            errors.append(
                f"Expected version {args.expected.strip()} != "
                f"packages/domain/version.py ({domain_raw})"
            )

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(
        f"OK: versions aligned — domain={domain_raw}, "
        f"pyproject={pyproject_raw}, pubspec={pubspec_raw}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
