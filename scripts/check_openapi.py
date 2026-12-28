"""Verify that docs/api/openapi.json matches the live FastAPI OpenAPI schema.

Usage:
    python scripts/check_openapi.py
"""

from __future__ import annotations

import difflib
import json
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))


def check_openapi_contract(
    openapi_path: Path | None = None,
    live_schema: dict[str, Any] | None = None,
) -> tuple[bool, str]:
    target = openapi_path or (REPO_ROOT / "docs" / "api" / "openapi.json")
    if not target.exists():
        return False, f"ERROR: OpenAPI schema file not found: {target}"

    frozen = json.loads(target.read_text(encoding="utf-8"))
    if live_schema is None:
        from services.api.app import app

        live_schema = app.openapi()

    if live_schema == frozen:
        display = target.relative_to(REPO_ROOT) if target.is_relative_to(REPO_ROOT) else target
        return True, f"OK: {display} matches app.openapi()."

    frozen_lines = json.dumps(frozen, indent=2, sort_keys=True, ensure_ascii=False).splitlines()
    live_lines = json.dumps(live_schema, indent=2, sort_keys=True, ensure_ascii=False).splitlines()
    diff = list(
        difflib.unified_diff(
            frozen_lines,
            live_lines,
            fromfile="docs/api/openapi.json",
            tofile="app.openapi()",
            lineterm="",
        )
    )
    preview = "\n".join(diff[:80])
    if len(diff) > 80:
        preview += f"\n... ({len(diff) - 80} more diff lines omitted)"
    return (
        False,
        "ERROR: docs/api/openapi.json diverges from app.openapi().\n" + preview,
    )


def main() -> int:
    ok, message = check_openapi_contract()
    stream = sys.stdout if ok else sys.stderr
    print(message, file=stream)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
