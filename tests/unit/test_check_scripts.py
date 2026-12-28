from __future__ import annotations

import json
from pathlib import Path

from scripts.check_openapi import check_openapi_contract
from scripts.check_secrets import find_sensitive_files, scan_text_for_secrets


def test_check_openapi_contract_matches_and_mismatches(tmp_path: Path) -> None:
    schema = {"openapi": "3.1.0", "info": {"title": "Destilador", "version": "0.1.0"}, "paths": {}}
    schema_file = tmp_path / "openapi.json"
    schema_file.write_text(json.dumps(schema), encoding="utf-8")

    ok, msg = check_openapi_contract(openapi_path=schema_file, live_schema=schema)
    assert ok is True
    assert "OK:" in msg

    diverged = {**schema, "paths": {"/v1/new": {}}}
    ok_bad, msg_bad = check_openapi_contract(openapi_path=schema_file, live_schema=diverged)
    assert ok_bad is False
    assert "diverges" in msg_bad
    assert "/v1/new" in msg_bad


def test_find_sensitive_files_blocks_secrets_and_allows_env_example() -> None:
    tracked = [
        "README.md",
        ".env.example",
        "apps/client/.env.example",
        ".env",
        ".env.local",
        "apps/client/android/key.properties",
        "release/signing.keystore",
        "certs/prod.jks",
        "certs/server.pem",
        "certs/bundle.p12",
        "certs/windows.pfx",
        "certs/private.key",
    ]
    flagged = find_sensitive_files(tracked)
    assert flagged == [
        ".env",
        ".env.local",
        "apps/client/android/key.properties",
        "release/signing.keystore",
        "certs/prod.jks",
        "certs/server.pem",
        "certs/bundle.p12",
        "certs/windows.pfx",
        "certs/private.key",
    ]


def test_scan_text_for_secrets_detects_tokens_and_private_keys() -> None:
    aws_key = "AKIA" + "0123456789ABCDEF"
    gh_token = "ghp_" + "a" * 36
    openai_key = "sk-proj-" + "b" * 24
    pem_header = "-----BEGIN " + "RSA PRIVATE KEY-----"

    sample = "\n".join(
        [
            "normal_config = True",
            f"aws = '{aws_key}'",
            f"gh = '{gh_token}'",
            f"oa = '{openai_key}'",
            pem_header,
        ]
    )
    hits = scan_text_for_secrets(sample)
    assert [lineno for lineno, _ in hits] == [2, 3, 4, 5]
    assert scan_text_for_secrets("safe_line = 'hello world'\n") == []
