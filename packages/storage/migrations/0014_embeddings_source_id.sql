-- 0014_embeddings_source_id.sql
-- Denormalize owning source_id onto embeddings, backfill existing rows,
-- and add composite indexes for single-pass vector retrieval and fast purge.

ALTER TABLE embeddings ADD COLUMN source_id TEXT;

UPDATE embeddings
SET source_id = (
    SELECT tr.source_id
    FROM segments seg
    JOIN transcripts tr ON tr.id = seg.transcript_id
    WHERE seg.id = embeddings.entity_id
)
WHERE entity_type = 'segment' AND source_id IS NULL;

UPDATE embeddings
SET source_id = (
    SELECT r.source_id
    FROM insights ins
    JOIN runs r ON r.id = ins.run_id
    WHERE ins.id = embeddings.entity_id
)
WHERE entity_type = 'insight' AND source_id IS NULL;

UPDATE embeddings
SET source_id = (
    SELECT hl.source_id
    FROM transcript_highlights hl
    WHERE hl.id = embeddings.entity_id
)
WHERE entity_type = 'highlight' AND source_id IS NULL;

UPDATE embeddings
SET source_id = entity_id
WHERE entity_type = 'source' AND source_id IS NULL;

CREATE INDEX IF NOT EXISTS idx_embeddings_model_dim_source_entity
    ON embeddings (model_id, dimension, source_id, entity_type, entity_id);

CREATE INDEX IF NOT EXISTS idx_embeddings_source_id
    ON embeddings (source_id);
