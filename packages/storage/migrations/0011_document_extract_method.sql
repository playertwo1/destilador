-- 0011_document_extract_method.sql: estende transcripts.method para permitir 'document_extract'.

PRAGMA foreign_keys = OFF;

DROP TRIGGER IF EXISTS trg_runs_validate_source_transcript_insert;
DROP TRIGGER IF EXISTS trg_runs_validate_source_transcript_update;
DROP TRIGGER IF EXISTS trg_evidence_validate_transcript_insert;
DROP TRIGGER IF EXISTS trg_evidence_validate_transcript_update;
DROP TRIGGER IF EXISTS trg_transcript_highlights_validate_segment_insert;
DROP TRIGGER IF EXISTS trg_transcript_highlights_validate_segment_update;

CREATE TABLE transcripts_new (
    id TEXT PRIMARY KEY,
    source_id TEXT NOT NULL,
    method TEXT NOT NULL CHECK (method IN ('human_caption', 'auto_caption', 'asr', 'document_extract')),
    model_name TEXT,
    model_version TEXT,
    language TEXT NOT NULL,
    content_hash TEXT NOT NULL,
    duration_ms INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
    quality_flags_json TEXT NOT NULL DEFAULT '{}',
    created_at TEXT NOT NULL,
    FOREIGN KEY (source_id) REFERENCES sources(id) ON DELETE CASCADE
);

INSERT INTO transcripts_new (
    id, source_id, method, model_name, model_version,
    language, content_hash, duration_ms, quality_flags_json, created_at
)
SELECT
    id, source_id, method, model_name, model_version,
    language, content_hash, duration_ms, quality_flags_json, created_at
FROM transcripts;

DROP TABLE transcripts;

ALTER TABLE transcripts_new RENAME TO transcripts;

CREATE INDEX IF NOT EXISTS idx_transcripts_source_id ON transcripts(source_id);
CREATE INDEX IF NOT EXISTS idx_transcripts_content_hash ON transcripts(content_hash);

CREATE TRIGGER IF NOT EXISTS trg_runs_validate_source_transcript_insert
BEFORE INSERT ON runs
WHEN NOT EXISTS (
    SELECT 1
    FROM transcripts t
    WHERE t.id = NEW.transcript_id
      AND t.source_id = NEW.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'run transcript does not belong to run source');
END;

CREATE TRIGGER IF NOT EXISTS trg_runs_validate_source_transcript_update
BEFORE UPDATE OF source_id, transcript_id ON runs
WHEN NOT EXISTS (
    SELECT 1
    FROM transcripts t
    WHERE t.id = NEW.transcript_id
      AND t.source_id = NEW.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'run transcript does not belong to run source');
END;

CREATE TRIGGER IF NOT EXISTS trg_evidence_validate_transcript_insert
BEFORE INSERT ON evidence
WHEN NOT EXISTS (
    SELECT 1
    FROM insights i
    JOIN runs r ON r.id = i.run_id
    JOIN transcripts t ON t.id = r.transcript_id
    JOIN segments s ON s.id = NEW.segment_id
    WHERE i.id = NEW.insight_id
      AND s.transcript_id = r.transcript_id
      AND t.source_id = r.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'evidence segment transcript mismatch');
END;

CREATE TRIGGER IF NOT EXISTS trg_evidence_validate_transcript_update
BEFORE UPDATE OF insight_id, segment_id ON evidence
WHEN NOT EXISTS (
    SELECT 1
    FROM insights i
    JOIN runs r ON r.id = i.run_id
    JOIN transcripts t ON t.id = r.transcript_id
    JOIN segments s ON s.id = NEW.segment_id
    WHERE i.id = NEW.insight_id
      AND s.transcript_id = r.transcript_id
      AND t.source_id = r.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'evidence segment transcript mismatch');
END;

CREATE TRIGGER IF NOT EXISTS trg_transcript_highlights_validate_segment_insert
BEFORE INSERT ON transcript_highlights
WHEN NOT EXISTS (
    SELECT 1
    FROM segments s
    JOIN transcripts t ON t.id = s.transcript_id
    WHERE s.id = NEW.segment_id
      AND s.transcript_id = NEW.transcript_id
      AND t.source_id = NEW.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'highlight segment does not belong to transcript and source');
END;

CREATE TRIGGER IF NOT EXISTS trg_transcript_highlights_validate_segment_update
BEFORE UPDATE OF source_id, transcript_id, segment_id ON transcript_highlights
WHEN NOT EXISTS (
    SELECT 1
    FROM segments s
    JOIN transcripts t ON t.id = s.transcript_id
    WHERE s.id = NEW.segment_id
      AND s.transcript_id = NEW.transcript_id
      AND t.source_id = NEW.source_id
)
BEGIN
    SELECT RAISE(ABORT, 'highlight segment does not belong to transcript and source');
END;

PRAGMA foreign_keys = ON;
