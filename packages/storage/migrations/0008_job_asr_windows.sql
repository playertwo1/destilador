-- 0008_job_asr_windows.sql: tabela dedicada para checkpoints incrementais de janelas ASR.

CREATE TABLE IF NOT EXISTS job_asr_windows (
    job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
    window_index INTEGER NOT NULL CHECK (window_index >= 0),
    offset_ms INTEGER NOT NULL CHECK (offset_ms >= 0),
    segments_json TEXT NOT NULL,
    created_at TEXT NOT NULL,
    PRIMARY KEY (job_id, window_index)
);
