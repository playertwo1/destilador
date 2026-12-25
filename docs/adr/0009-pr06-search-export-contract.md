# ADR 0009 — Contrato de busca, fallback lexical, exclusão e exportação (F2 / PR-06)

- **Status:** Aceita para implementação de PR-06
- **Data:** 2026-12-25
- **Relacionado a:** `CONTRATOS.md`, `docs/adr/0008-pr05-lens-proof-contract.md`, `fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md` §§5.1, 7, 8, 9, AC-10, AC-12, AC-13

## Contexto
`CONTRATOS.md` registra duas lacunas a fechar antes dos consumidores de busca, Q&A e exportação em PR-06:

1. Como representar referências exportáveis (ou históricas em sessões/exports) após uma fonte ser excluída logicamente e purgada.
2. Como distinguir explicitamente legendas/SRT fornecidas pelo usuário (`human_caption`/`auto_caption`) de legendas/SRT geradas por ASR (`asr`).

Além disso, o ensaio vetorial opcional da §9 exige um contrato claro de modo de busca (`search_mode`) e isolamento de espaços vetoriais por `model_id`.

## Decisão

### 1. Referências exportáveis após exclusão de fonte (AC-13)
- Ao excluir uma fonte (`purge_deleted_source`):
  - `sources.deleted_at` é preenchido imediatamente em transação atômica.
  - Todos os registros da fonte em `search_fts` e `embeddings` (fonte, segmentos e insights derivados) são removidos.
  - Arquivos físicos em `BlobStore` são removidos apenas quando `active_refs == 0` considerando exclusivamente fontes ativas (`sources.deleted_at IS NULL AND sources.id != source_id`). Mídia deduplicada compartilhada com outra fonte ativa é preservada.
- Quando uma exportação ou referência histórica aponta para uma fonte já excluída:
  - A referência é serializada com estado explícito (`"status": "unavailable"`, `"source_status": "deleted"`), mantendo apenas metadados mínimos de identificação (`source_id`, `segment_id`/`insight_id` se aplicável).
  - Nenhum texto removido (título sensível, corpo do segmento ou citação purgada) é reexposto em novas exportações ou resultados de busca.
  - Fontes ativas permanecem 100% resolvíveis e exportáveis normalmente.

### 2. Distinção explícita entre SRT fornecido e gerado por ASR
- Toda exportação e resposta de transcrição/SRT distingue explicitamente a origem usando `transcript_method`:
  - `human_caption`: legenda fornecida/curada por humano (`origin: "provided"`).
  - `auto_caption`: legenda automática importada da fonte/plataforma (`origin: "provided"`).
  - `asr`: transcrição gerada localmente pelo motor ASR (`origin: "generated"`).
- Metadados de cabeçalho em exportações (JSON/MD) e nomes/metadados de artefatos SRT preservam `transcript_method` e não equiparam qualidade de legenda automática ou ASR à legenda humana.
- Transcrição integral permanece desabilitada por padrão (`include_transcript=false`, AC-12).

### 3. Modo de busca e fallback lexical transparente (AC-10)
- `POST /v1/search` aplica escopo (`scope_source_ids`, `sources.deleted_at IS NULL`, exclusão de `insights.status = 'rejected'`) e filtros (`lens_id`, `language`, `kind`/`type`, `entity_type`) **antes** do retrieval.
- Consultas com símbolos de código/CLI não tokenizados adequadamente por FTS5 `unicode61` (ex.: `C++`, `C#`, `pytest -q`, `>= 3.12`) usam fallback `LIKE` controlado com `ESCAPE '\'` para preservar correspondência literal de símbolos.
- `search_mode` retorna explicitamente:
  - `lexical`: busca vetorial desativada (`vector_enabled=false`).
  - `hybrid`: top 30 lexical + top 30 vetorial (filtrados estritamente pelo mesmo `embedding_model_id` e dimensão) combinados via **Reciprocal Rank Fusion (`k=60`)**, deduplicados por `(entity_type, entity_id)`.
  - `lexical_fallback`: `vector_enabled=true`, porém sem `embedding_model_id`/`query_vector` ou sem embeddings no escopo para o modelo solicitado; retorna resultados FTS5 acompanhados de aviso em `warnings`.
- Modelos de embedding distintos **nunca** compartilham espaço vetorial (§7).

## Consequências
- **Positivas:**
  - Evita vazamento de conteúdo excluído em buscas e exportações, mantendo integridade referencial para auditoria histórica.
  - Garante transparência para o usuário sobre a origem da legenda/SRT e quando o motor recorreu a fallback lexical.
  - Preserva blobs deduplicados compartilhados entre fontes ativas até a exclusão da última referência.
- **Negativas / Riscos:**
  - O fallback `LIKE` para consultas com símbolos pode ter latência maior que FTS5 em bibliotecas muito grandes; manter limite `TOP_K_PER_CHANNEL = 30` e filtros aplicados previamente mitiga o custo.
