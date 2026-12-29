#!/usr/bin/env python3
"""Static guardrail for GitHub Actions workflow hardening."""

from __future__ import annotations

import re
import sys
from pathlib import Path

SHA_PIN_RE = re.compile(r"^[0-9a-f]{40}$")
ALLOW_PERSIST_RE = re.compile(r"#\s*allow-persist-credentials:\s*\S+")
USES_RE = re.compile(r"^\s*(?:-\s*)?uses:\s*([^\s#]+)(.*)$")
JOB_KEY_RE = re.compile(r"^  ([A-Za-z0-9_-]+):\s*(?:#.*)?$")
STEP_START_RE = re.compile(r"^(\s*)-\s+")


def _strip_quotes(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in {"'", '"'}:
        return value[1:-1]
    return value


def check_workflow_text(text: str, filename: str) -> list[str]:
    """Validate workflow YAML text using stdlib-only line analysis."""
    errors: list[str] = []
    lines = text.splitlines()

    # 1. Check external `uses:` references for 40-char commit SHA pinning.
    for idx, line in enumerate(lines, start=1):
        match = USES_RE.match(line)
        if not match:
            continue
        raw_ref = _strip_quotes(match.group(1))
        if raw_ref.startswith("./") or raw_ref.startswith("docker://"):
            continue
        if "@" not in raw_ref:
            errors.append(
                f"{filename}:{idx}: action '{raw_ref}' must be pinned to a 40-char commit SHA"
            )
            continue
        action_name, ref = raw_ref.rsplit("@", 1)
        if not SHA_PIN_RE.match(ref):
            errors.append(
                f"{filename}:{idx}: action '{action_name}@{ref}' "
                "must be pinned to a 40-char commit SHA"
            )

    # 2. Check jobs for `timeout-minutes` on every runner job (jobs with `runs-on:`).
    in_jobs = False
    current_job: str | None = None
    job_has_runs_on = False
    job_has_timeout = False
    job_start_line = 0

    def _finalize_job() -> None:
        if current_job is not None and job_has_runs_on and not job_has_timeout:
            errors.append(
                f"{filename}:{job_start_line}: job '{current_job}' must declare 'timeout-minutes'"
            )

    for idx, line in enumerate(lines, start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if not line.startswith(" "):
            if in_jobs:
                _finalize_job()
                current_job = None
            in_jobs = line.startswith("jobs:")
            continue
        if not in_jobs:
            continue
        job_match = JOB_KEY_RE.match(line)
        if job_match:
            _finalize_job()
            current_job = job_match.group(1)
            job_has_runs_on = False
            job_has_timeout = False
            job_start_line = idx
            continue
        if current_job is not None:
            if re.match(r"^    runs-on:\s*", line):
                job_has_runs_on = True
            elif re.match(r"^    timeout-minutes:\s*", line):
                job_has_timeout = True

    if in_jobs:
        _finalize_job()

    # 3. Check every `actions/checkout` step for `persist-credentials: false`
    #    unless explicitly exempted with `# allow-persist-credentials: <reason>`.
    i = 0
    while i < len(lines):
        line = lines[i]
        step_match = STEP_START_RE.match(line)
        if step_match and len(step_match.group(1)) >= 4:
            step_indent = len(step_match.group(1))
            step_start = i + 1
            step_lines = [line]
            j = i + 1
            while j < len(lines):
                nxt = lines[j]
                if nxt.strip() == "":
                    step_lines.append(nxt)
                    j += 1
                    continue
                nxt_indent = len(nxt) - len(nxt.lstrip(" "))
                if nxt_indent < step_indent or (
                    nxt_indent == step_indent and nxt.lstrip(" ").startswith("-")
                ):
                    break
                step_lines.append(nxt)
                j += 1

            step_block = "\n".join(step_lines)
            if re.search(r"(?:^|\n)\s*(?:-\s*)?uses:\s*['\"]?actions/checkout@", step_block):
                has_opt_out = bool(ALLOW_PERSIST_RE.search(step_block))
                has_persist_false = bool(
                    re.search(
                        r"(?:^|\n)\s+persist-credentials:\s*(?:false|False|['\"]false['\"])\s*(?:#.*)?$",
                        step_block,
                    )
                )
                if not has_persist_false and not has_opt_out:
                    errors.append(
                        f"{filename}:{step_start}: actions/checkout step must set "
                        "'persist-credentials: false' "
                        "(or document '# allow-persist-credentials: <reason>')"
                    )
            i = j
            continue
        i += 1

    return errors


def check_workflows_dir(workflows_dir: Path) -> list[str]:
    """Validate all YAML workflow files under workflows_dir."""
    if not workflows_dir.exists():
        return [f"Workflows directory not found: {workflows_dir}"]
    workflow_files = sorted(
        p for p in workflows_dir.iterdir() if p.is_file() and p.suffix in {".yml", ".yaml"}
    )
    if not workflow_files:
        return [f"No workflow YAML files found in {workflows_dir}"]
    errors: list[str] = []
    for wf in workflow_files:
        text = wf.read_text(encoding="utf-8")
        errors.extend(check_workflow_text(text, wf.name))
    return errors


def main(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parents[1]
    workflows_dir = Path(argv[0]) if argv else repo_root / ".github" / "workflows"
    errors = check_workflows_dir(workflows_dir)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    print(f"OK: all GitHub Actions workflows in {workflows_dir} passed hardening checks.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
