-- 0005_job_indexes.sql: índices compostos para consultas e fila de jobs.

CREATE INDEX IF NOT EXISTS idx_jobs_source_created
    ON jobs (source_id, created_at);

CREATE INDEX IF NOT EXISTS idx_jobs_state_created
    ON jobs (state, created_at, lease_until, attempts);
