-- 0012_sources_unique_active_indexes.sql
-- Resolve any legacy duplicate active sources (keeping the oldest active row)
-- and enforce uniqueness with partial unique indexes on canonical_url and external_id.

UPDATE sources
SET deleted_at = COALESCE(deleted_at, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
WHERE deleted_at IS NULL
  AND canonical_url IS NOT NULL
  AND id IN (
      SELECT id FROM (
          SELECT id,
                 ROW_NUMBER() OVER (
                     PARTITION BY canonical_url
                     ORDER BY created_at ASC, id ASC
                 ) AS rn
          FROM sources
          WHERE deleted_at IS NULL AND canonical_url IS NOT NULL
      )
      WHERE rn > 1
  );

UPDATE sources
SET deleted_at = COALESCE(deleted_at, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
WHERE deleted_at IS NULL
  AND external_id IS NOT NULL
  AND id IN (
      SELECT id FROM (
          SELECT id,
                 ROW_NUMBER() OVER (
                     PARTITION BY external_id
                     ORDER BY created_at ASC, id ASC
                 ) AS rn
          FROM sources
          WHERE deleted_at IS NULL AND external_id IS NOT NULL
      )
      WHERE rn > 1
  );

DROP INDEX IF EXISTS idx_sources_active_canonical_url;
DROP INDEX IF EXISTS idx_sources_active_external_id;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sources_active_canonical_url
    ON sources (canonical_url)
    WHERE deleted_at IS NULL AND canonical_url IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sources_active_external_id
    ON sources (external_id)
    WHERE deleted_at IS NULL AND external_id IS NOT NULL;
