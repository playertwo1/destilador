-- 0013_highlight_query_indexes.sql
-- Composite indexes on transcript_highlights for SQL-level scoped listing,
-- review_status filtering, and daily review queue ordering.

CREATE INDEX IF NOT EXISTS idx_highlights_created_id
    ON transcript_highlights(created_at DESC, id ASC);

CREATE INDEX IF NOT EXISTS idx_highlights_source_created_id
    ON transcript_highlights(source_id, created_at DESC, id ASC);

CREATE INDEX IF NOT EXISTS idx_highlights_status_created_id
    ON transcript_highlights(review_status, created_at DESC, id ASC);

CREATE INDEX IF NOT EXISTS idx_highlights_status_source_created_id
    ON transcript_highlights(review_status, source_id, created_at DESC, id ASC);

CREATE INDEX IF NOT EXISTS idx_highlights_review_queue
    ON transcript_highlights(review_status, next_review_at, last_reviewed_at, created_at, id);
