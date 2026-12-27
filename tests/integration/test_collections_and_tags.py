"""Testes de integração para coleções salvas, tags leves e filtros de escopo."""

from __future__ import annotations

import json
from pathlib import Path

from fastapi.testclient import TestClient

from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database
from packages.storage.repositories import (
    CollectionRepository,
    SourceRepository,
    TagRepository,
)
from services.api.app import create_app


def _make_client(tmp_path: Path) -> tuple[TestClient, dict[str, str], Database]:
    application = create_app(data_dir=tmp_path / "data")
    client = TestClient(application)
    runtime = application.state.runtime
    token_data = runtime.sessions.create_session("test-collections")
    headers = {"Authorization": f"Bearer {token_data['token']}"}
    return client, headers, runtime.db


def _seed_source_with_segment(
    db: Database,
    *,
    title: str,
    text: str,
    language: str = "pt-BR",
) -> tuple[str, str]:
    sources = SourceRepository(db)
    src = sources.create_source(
        kind="audio",
        title=title,
        permission_basis="own_content",
        language=language,
    )
    sid = src["id"]
    tid = new_uuid()
    seg_id = new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version, language, content_hash, created_at
            )
            VALUES (?, ?, 'human_caption', 'test', '1.0', ?, ?, ?)
            """,
            (tid, sid, language, f"hash-{tid}", now),
        )
        conn.execute(
            """
            INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
            VALUES (?, ?, 0, 1000, 5000, ?)
            """,
            (seg_id, tid, text),
        )
        conn.execute(
            """
            INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
            VALUES ('segment', ?, ?, ?, ?)
            """,
            (seg_id, sid, title, text),
        )
    return sid, seg_id


def test_collections_and_tags_crud_uniqueness_and_bulk_links(tmp_path: Path) -> None:
    client, headers, db = _make_client(tmp_path)
    s1, _ = _seed_source_with_segment(db, title="Aula Rust", text="Borrow checker e ownership.")
    s2, _ = _seed_source_with_segment(db, title="Aula Python", text="Asyncio e pytest.")

    # Auth required
    assert client.get("/v1/collections").status_code == 401
    assert client.get("/v1/tags").status_code == 401

    # Create collections & case-insensitive uniqueness
    r_col1 = client.post(
        "/v1/collections",
        headers=headers,
        json={"name": "Projeto Sistemas", "description": "Pesquisa de linguagens"},
    )
    assert r_col1.status_code == 201
    col1 = r_col1.json()
    assert col1["name"] == "Projeto Sistemas"
    assert col1["source_count"] == 0

    r_col_dup = client.post(
        "/v1/collections",
        headers=headers,
        json={"name": "projeto sistemas"},
    )
    assert r_col_dup.status_code == 409

    r_col2 = client.post(
        "/v1/collections",
        headers=headers,
        json={"name": "Estudos Backend"},
    )
    assert r_col2.status_code == 201
    col2 = r_col2.json()

    # Create tags & case-insensitive uniqueness
    r_tag1 = client.post("/v1/tags", headers=headers, json={"name": "Compiladores"})
    assert r_tag1.status_code == 201
    tag1 = r_tag1.json()

    r_tag_dup = client.post("/v1/tags", headers=headers, json={"name": "compiladores"})
    assert r_tag_dup.status_code == 409

    r_tag2 = client.post("/v1/tags", headers=headers, json={"name": "Testes"})
    assert r_tag2.status_code == 201
    tag2 = r_tag2.json()

    # Bulk attach: link s1 to multiple collections and tags without duplicating source
    r_attach_c1 = client.post(
        f"/v1/collections/{col1['id']}/sources",
        headers=headers,
        json={"source_ids": [s1, s2]},
    )
    assert r_attach_c1.status_code == 200
    assert r_attach_c1.json()["added"] == 2
    assert r_attach_c1.json()["source_count"] == 2

    r_attach_c2 = client.post(
        f"/v1/collections/{col2['id']}/sources",
        headers=headers,
        json={"source_ids": [s1]},
    )
    assert r_attach_c2.status_code == 200
    assert r_attach_c2.json()["source_count"] == 1

    r_attach_t1 = client.post(
        f"/v1/tags/{tag1['id']}/sources",
        headers=headers,
        json={"source_ids": [s1]},
    )
    assert r_attach_t1.status_code == 200
    assert r_attach_t1.json()["source_count"] == 1

    r_attach_t2 = client.post(
        f"/v1/tags/{tag2['id']}/sources",
        headers=headers,
        json={"source_ids": [s1, s2]},
    )
    assert r_attach_t2.status_code == 200
    assert r_attach_t2.json()["source_count"] == 2

    # Rename collection & tag
    r_ren_col = client.patch(
        f"/v1/collections/{col1['id']}",
        headers=headers,
        json={"name": "Sistemas Core", "description": "Atualizada"},
    )
    assert r_ren_col.status_code == 200
    assert r_ren_col.json()["name"] == "Sistemas Core"
    assert r_ren_col.json()["source_count"] == 2

    r_ren_tag = client.patch(
        f"/v1/tags/{tag1['id']}",
        headers=headers,
        json={"name": "RustLang"},
    )
    assert r_ren_tag.status_code == 200
    assert r_ren_tag.json()["name"] == "RustLang"

    # Verify source summaries include multiple collections and tags
    r_src = client.get(f"/v1/sources/{s1}", headers=headers)
    assert r_src.status_code == 200
    s1_payload = r_src.json()
    assert {c["name"] for c in s1_payload["collections"]} == {
        "Sistemas Core",
        "Estudos Backend",
    }
    assert {t["name"] for t in s1_payload["tags"]} == {"RustLang", "Testes"}

    # Bulk detach & single detach
    r_detach_c1 = client.post(
        f"/v1/collections/{col1['id']}/sources/detach",
        headers=headers,
        json={"source_ids": [s2]},
    )
    assert r_detach_c1.status_code == 200
    assert r_detach_c1.json()["removed"] == 1
    assert r_detach_c1.json()["source_count"] == 1

    r_detach_t2 = client.delete(
        f"/v1/tags/{tag2['id']}/sources/{s2}",
        headers=headers,
    )
    assert r_detach_t2.status_code == 200
    assert r_detach_t2.json()["removed"] == 1
    assert r_detach_t2.json()["source_count"] == 1

    # Delete collection & tag
    assert client.delete(f"/v1/collections/{col2['id']}", headers=headers).status_code == 200
    assert client.delete(f"/v1/tags/{tag2['id']}", headers=headers).status_code == 200


def test_list_sources_filters_by_collection_and_tag_with_cursor_pagination(
    tmp_path: Path,
) -> None:
    client, headers, db = _make_client(tmp_path)
    cols = CollectionRepository(db)
    tags = TagRepository(db)

    c_ai = cols.create_collection("Pesquisa IA")
    c_other = cols.create_collection("Outros")
    t_llm = tags.create_tag("LLM")
    t_extra = tags.create_tag("Extra")

    s_ids = []
    for i in range(3):
        sid, _ = _seed_source_with_segment(
            db,
            title=f"Palestra IA {i}",
            text=f"Conteúdo de IA número {i}.",
        )
        s_ids.append(sid)
    s_other, _ = _seed_source_with_segment(db, title="Podcast Finanças", text="Juros e caixa.")

    cols.attach_sources(c_ai["id"], s_ids)
    cols.attach_sources(c_other["id"], [s_other])
    tags.attach_sources(t_llm["id"], s_ids)
    tags.attach_sources(t_extra["id"], [s_other])

    # Filter by collection_id + tag (case-insensitive name) with limit=2 and cursor pagination
    page1 = client.get(
        "/v1/sources",
        headers=headers,
        params={"collection_id": c_ai["id"], "tag": "llm", "limit": 2},
    )
    assert page1.status_code == 200
    data1 = page1.json()
    assert len(data1["items"]) == 2
    assert data1["next_cursor"] is not None

    page2 = client.get(
        "/v1/sources",
        headers=headers,
        params={
            "collection_id": c_ai["id"],
            "tag": "llm",
            "limit": 2,
            "cursor": data1["next_cursor"],
        },
    )
    assert page2.status_code == 200
    data2 = page2.json()
    assert len(data2["items"]) == 1
    assert data2["next_cursor"] is None

    returned_ids = {item["id"] for item in data1["items"] + data2["items"]}
    assert returned_ids == set(s_ids)
    assert s_other not in returned_ids


def test_search_and_qa_scoped_by_collection_and_tags_exclude_soft_deleted(
    tmp_path: Path,
) -> None:
    client, headers, db = _make_client(tmp_path)
    cols = CollectionRepository(db)
    tags = TagRepository(db)

    s_alpha, _ = _seed_source_with_segment(
        db,
        title="Relatório Alfa",
        text="A métrica quântica de latência ficou em 12ms no experimento Alfa.",
    )
    s_beta, _ = _seed_source_with_segment(
        db,
        title="Relatório Beta",
        text="A métrica quântica de latência ficou em 99ms no experimento Beta.",
    )
    s_deleted, _ = _seed_source_with_segment(
        db,
        title="Relatório Excluído",
        text="A métrica quântica de latência ficou em 5ms no experimento excluído.",
    )

    col_alpha = cols.create_collection("Projeto Alfa")
    col_empty = cols.create_collection("Projeto Vazio")
    tag_beta = tags.create_tag("BetaTag")

    cols.attach_sources(col_alpha["id"], [s_alpha, s_deleted])
    tags.attach_sources(tag_beta["id"], [s_beta])

    # Soft-delete s_deleted directly in SQL to verify resolution excludes deleted_at IS NOT NULL
    with db.connect() as conn:
        conn.execute(
            "UPDATE sources SET deleted_at = ? WHERE id = ?",
            (utc_now_iso(), s_deleted),
        )

    # 1) Search scoped by collection_id returns strictly s_alpha
    r_search_col = client.post(
        "/v1/search",
        headers=headers,
        json={"query": "latência", "collection_id": col_alpha["id"]},
    )
    assert r_search_col.status_code == 200
    col_hits = r_search_col.json()["hits"]
    assert len(col_hits) >= 1
    assert {h["source_id"] for h in col_hits} == {s_alpha}

    # 2) Search scoped by tag_ids returns strictly s_beta
    r_search_tag = client.post(
        "/v1/search",
        headers=headers,
        json={"query": "latência", "tag_ids": [tag_beta["id"]]},
    )
    assert r_search_tag.status_code == 200
    tag_hits = r_search_tag.json()["hits"]
    assert len(tag_hits) >= 1
    assert {h["source_id"] for h in tag_hits} == {s_beta}

    # 3) Search scoped by empty collection returns 0 hits
    r_search_empty = client.post(
        "/v1/search",
        headers=headers,
        json={"query": "latência", "collection_id": col_empty["id"]},
    )
    assert r_search_empty.status_code == 200
    assert r_search_empty.json()["total"] == 0
    assert r_search_empty.json()["hits"] == []

    # 4) Backward compatibility: search with scope_source_ids only
    r_search_legacy = client.post(
        "/v1/search",
        headers=headers,
        json={"query": "latência", "scope_source_ids": [s_beta]},
    )
    assert r_search_legacy.status_code == 200
    assert {h["source_id"] for h in r_search_legacy.json()["hits"]} == {s_beta}

    # 5) Q&A scoped by collection_id returns citations strictly from s_alpha & persists scope_json
    r_qa_col = client.post(
        "/v1/qa",
        headers=headers,
        json={
            "question": "Qual foi a latência da métrica quântica?",
            "collection_id": col_alpha["id"],
        },
    )
    assert r_qa_col.status_code == 200
    qa_col = r_qa_col.json()
    assert qa_col["status"] == "answered"
    assert qa_col["scope_source_ids"] == [s_alpha]
    assert {ref["source_id"] for ref in qa_col["references"]} == {s_alpha}

    with db.connect() as conn:
        row = conn.execute(
            "SELECT scope_json FROM qna_sessions WHERE id = ?",
            (qa_col["session_id"],),
        ).fetchone()
    assert row is not None
    saved_scope = json.loads(row["scope_json"])
    assert saved_scope["source_ids"] == [s_alpha]
    assert saved_scope["collection_id"] == col_alpha["id"]
    assert saved_scope["collection_name"] == "Projeto Alfa"

    # 6) Q&A scoped by tag_ids returns citations strictly from s_beta & persists tag metadata
    r_qa_tag = client.post(
        "/v1/qa",
        headers=headers,
        json={
            "question": "Qual foi a latência da métrica quântica?",
            "tag_ids": [tag_beta["id"]],
        },
    )
    assert r_qa_tag.status_code == 200
    qa_tag = r_qa_tag.json()
    assert qa_tag["status"] == "answered"
    assert qa_tag["scope_source_ids"] == [s_beta]
    assert {ref["source_id"] for ref in qa_tag["references"]} == {s_beta}

    with db.connect() as conn:
        row_tag = conn.execute(
            "SELECT scope_json FROM qna_sessions WHERE id = ?",
            (qa_tag["session_id"],),
        ).fetchone()
    saved_tag_scope = json.loads(row_tag["scope_json"])
    assert saved_tag_scope["tag_ids"] == [tag_beta["id"]]
    assert saved_tag_scope["tag_names"] == ["BetaTag"]

    # 7) Q&A scoped by empty collection returns insufficient_evidence with empty references
    r_qa_empty = client.post(
        "/v1/qa",
        headers=headers,
        json={
            "question": "Qual foi a latência da métrica quântica?",
            "collection_id": col_empty["id"],
        },
    )
    assert r_qa_empty.status_code == 200
    qa_empty = r_qa_empty.json()
    assert qa_empty["status"] == "insufficient_evidence"
    assert qa_empty["references"] == []
    assert qa_empty["scope_source_ids"] == []


def test_delete_and_purge_source_remove_collection_and_tag_links(tmp_path: Path) -> None:
    client, headers, db = _make_client(tmp_path)
    cols = CollectionRepository(db)
    tags = TagRepository(db)

    s1, _ = _seed_source_with_segment(db, title="Fonte 1", text="Texto 1")
    s2, _ = _seed_source_with_segment(db, title="Fonte 2", text="Texto 2")

    col = cols.create_collection("Coleção Cleanup")
    tag = tags.create_tag("TagCleanup")
    cols.attach_sources(col["id"], [s1, s2])
    tags.attach_sources(tag["id"], [s1, s2])

    # Delete s1 via API (calls purge_deleted_source)
    r_del = client.delete(f"/v1/sources/{s1}", headers=headers)
    assert r_del.status_code == 202

    with db.connect() as conn:
        cs_count_s1 = conn.execute(
            "SELECT COUNT(*) AS cnt FROM collection_sources WHERE source_id = ?",
            (s1,),
        ).fetchone()["cnt"]
        st_count_s1 = conn.execute(
            "SELECT COUNT(*) AS cnt FROM source_tags WHERE source_id = ?",
            (s1,),
        ).fetchone()["cnt"]
    assert cs_count_s1 == 0
    assert st_count_s1 == 0

    # Hard-delete s2 directly in SQL -> ON DELETE CASCADE removes links
    with db.connect() as conn:
        conn.execute("DELETE FROM sources WHERE id = ?", (s2,))
        cs_count_s2 = conn.execute(
            "SELECT COUNT(*) AS cnt FROM collection_sources WHERE source_id = ?",
            (s2,),
        ).fetchone()["cnt"]
        st_count_s2 = conn.execute(
            "SELECT COUNT(*) AS cnt FROM source_tags WHERE source_id = ?",
            (s2,),
        ).fetchone()["cnt"]
    assert cs_count_s2 == 0
    assert st_count_s2 == 0
