-- 0009_export_sources.sql: vínculo N:N entre exportações e fontes constituintes.

CREATE TABLE IF NOT EXISTS export_sources (
    export_id TEXT NOT NULL REFERENCES exports(id) ON DELETE CASCADE,
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    PRIMARY KEY (export_id, source_id)
);

CREATE INDEX IF NOT EXISTS idx_export_sources_source_id
    ON export_sources (source_id);

INSERT OR IGNORE INTO export_sources (export_id, source_id)
SELECT id, source_id
FROM exports
WHERE source_id IS NOT NULL;
