-- 0006_sources_lookup_indexes.sql: índices parciais para verificação de duplicidade em fontes ativas.

CREATE INDEX IF NOT EXISTS idx_sources_active_canonical_url
    ON sources (canonical_url)
    WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_sources_active_external_id
    ON sources (external_id)
    WHERE deleted_at IS NULL AND external_id IS NOT NULL;
