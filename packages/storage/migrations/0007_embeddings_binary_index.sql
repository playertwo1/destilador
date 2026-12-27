-- 0007_embeddings_binary_index.sql: armazenamento binário float32 e índice por modelo/dimensão.

ALTER TABLE embeddings ADD COLUMN vector_blob BLOB;
ALTER TABLE embeddings ADD COLUMN vector_norm REAL;

CREATE INDEX IF NOT EXISTS idx_embeddings_model_dim_entity
    ON embeddings (model_id, dimension, entity_type, entity_id);
