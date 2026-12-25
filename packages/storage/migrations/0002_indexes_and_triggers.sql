-- Migração 0002: índices extras e triggers de integridade referencial cruzada (§7)

CREATE INDEX IF NOT EXISTS idx_sources_language_created ON sources(language, created_at);
CREATE INDEX IF NOT EXISTS idx_media_assets_rel_path ON media_assets(safe_relative_path);
CREATE INDEX IF NOT EXISTS idx_runs_status_created ON runs(status, created_at);
CREATE INDEX IF NOT EXISTS idx_insights_created_at ON insights(created_at);
CREATE INDEX IF NOT EXISTS idx_evidence_segment_id ON evidence(segment_id);
CREATE INDEX IF NOT EXISTS idx_embeddings_entity ON embeddings(entity_type, entity_id);
CREATE INDEX IF NOT EXISTS idx_jobs_updated_at ON jobs(updated_at);
CREATE INDEX IF NOT EXISTS idx_exports_exported_at ON exports(exported_at);
CREATE INDEX IF NOT EXISTS idx_integration_events_dest ON integration_events(destination, consent_at);

-- Garante que run.transcript_id pertence ao mesmo run.source_id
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

-- Garante que evidence aponta para um segmento da mesma transcrição e fonte do run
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

-- Garante que chunk_segments associa chunk e segment da mesma transcrição
CREATE TRIGGER IF NOT EXISTS trg_chunk_segments_validate_transcript_insert
BEFORE INSERT ON chunk_segments
WHEN NOT EXISTS (
    SELECT 1
    FROM chunks c
    JOIN segments s ON s.id = NEW.segment_id
    WHERE c.id = NEW.chunk_id
      AND c.transcript_id = s.transcript_id
)
BEGIN
    SELECT RAISE(ABORT, 'chunk_segments transcript mismatch');
END;
