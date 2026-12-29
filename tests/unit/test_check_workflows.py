"""Unit tests for scripts/check_workflows.py."""

from __future__ import annotations

from pathlib import Path

from scripts.check_workflows import check_workflow_text, check_workflows_dir

VALID_WORKFLOW = """\
name: Sample
on: [push]
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Checkout
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - name: Setup Python
        uses: actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0
  reusable:
    uses: ./.github/workflows/ci.yml
"""


def test_valid_workflow_passes() -> None:
    assert check_workflow_text(VALID_WORKFLOW, "sample.yml") == []


def test_missing_persist_credentials_fails() -> None:
    wf = VALID_WORKFLOW.replace("        with:\n          persist-credentials: false\n", "")
    errors = check_workflow_text(wf, "sample.yml")
    assert len(errors) == 1
    assert "persist-credentials: false" in errors[0]


def test_allow_persist_credentials_opt_out_passes() -> None:
    wf = VALID_WORKFLOW.replace(
        "        with:\n          persist-credentials: false\n",
        "        # allow-persist-credentials: pushes tags during release\n",
    )
    assert check_workflow_text(wf, "sample.yml") == []


def test_missing_timeout_minutes_fails() -> None:
    wf = VALID_WORKFLOW.replace("    timeout-minutes: 10\n", "")
    errors = check_workflow_text(wf, "sample.yml")
    assert len(errors) == 1
    assert "timeout-minutes" in errors[0]


def test_unpinned_action_tag_fails() -> None:
    wf = VALID_WORKFLOW.replace(
        "actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0",
        "actions/setup-python@v7",
    )
    errors = check_workflow_text(wf, "sample.yml")
    assert len(errors) == 1
    assert "40-char commit SHA" in errors[0]


def test_repo_workflows_pass() -> None:
    repo_root = Path(__file__).resolve().parents[2]
    errors = check_workflows_dir(repo_root / ".github" / "workflows")
    assert errors == []
