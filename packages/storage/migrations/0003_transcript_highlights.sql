-- Migração 0003: tabela de destaques manuais ancorados em segmentos de transcrição

CREATE TABLE IF NOT EXISTS transcript_highlights (
    id TEXT PRIMARY KEY,
    source_id TEXT NOT NULL,
    transcript_id TEXT NOT NULL,
    segment_id TEXT NOT NULL,
    start_ms INTEGER NOT NULL CHECK (start_ms >= 0),
    end_ms INTEGER NOT NULL CHECK (end_ms > start_ms),
    quote TEXT NOT NULL,
    note TEXT,
    created_at TEXT NOT NULL,
    FOREIGN KEY (source_id) REFERENCES sources(id) ON DELETE CASCADE,
    FOREIGN KEY (transcript_id) REFERENCES transcripts(id) ON DELETE CASCADE,
    FOREIGN KEY (segment_id) REFERENCES segments(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_transcript_highlights_source_id
    ON transcript_highlights(source_id);
CREATE INDEX IF NOT EXISTS idx_transcript_highlights_segment_id
    ON transcript_highlights(segment_id);
CREATE INDEX IF NOT EXISTS idx_transcript_highlights_source_start
    ON transcript_highlights(source_id, start_ms, created_at);

-- Garante que segment_id pertence ao transcript_id e ao source_id informados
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
