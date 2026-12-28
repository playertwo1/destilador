-- 0010_highlight_review_state.sql
-- Adds local daily review scheduling columns to transcript_highlights.

ALTER TABLE transcript_highlights
    ADD COLUMN review_status TEXT NOT NULL DEFAULT 'active'
    CHECK (review_status IN ('active', 'mastered', 'archived'));

ALTER TABLE transcript_highlights
    ADD COLUMN review_count INTEGER NOT NULL DEFAULT 0
    CHECK (review_count >= 0);

ALTER TABLE transcript_highlights
    ADD COLUMN last_reviewed_at TEXT;

ALTER TABLE transcript_highlights
    ADD COLUMN next_review_at TEXT;

CREATE INDEX IF NOT EXISTS idx_transcript_highlights_review
    ON transcript_highlights(review_status, next_review_at, created_at);
