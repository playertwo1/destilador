# ADR 0008 — Unificação `type`/`kind` e precisão temporal de prova (F2 / PR-05)

- **Status:** Aceita para implementação de PR-05
- **Data:** 2026-12-24
- **Relacionado a:** `CONTRATOS.md`, `docs/adr/0005-llm-adapters-privacy.md`, `fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md` §§5.2, 5.3, 7, 8, AC-05, AC-06, AC-07, AC-15, AC-23

## Contexto
`CONTRATOS.md` registra uma lacuna a fechar antes da consolidação do pipeline de extração e dos consumidores de API/UI em PR-05:

1. A especificação usa `type` em §5.3/§8 (`GET /v1/sources/{id}/insights` com filtro `type`) e `kind` em §7/exemplo JSON de §8 (`"kind": "technique"`).
2. A precisão temporal de cada evidência ancorada aparece como `"timestamp_precision": "segment"` no exemplo de §8 e precisa de enum explícito para distinguir alinhamento por palavra, segmento ASR ou legenda fornecida.

## Decisão

### 1. Campo canônico `kind` com alias de entrada `type`
- O nome canônico no domínio, no banco de dados (`insights.kind`) e nas respostas JSON da API é **`kind`**, validado pelo enum `InsightKind`:
  `command`, `tool`, `library`, `concept`, `technique`, `action`, `prerequisite`, `caution`, `explanation`, `application`, `question`, `thesis`, `argument_for`, `argument_against`, `caveat`, `idea`, `gap`, `opportunity`, `custom`.
- Na entrada estruturada do extrator (`ExtractedInsightDraft`) e em filtros de consulta da API, **`type` é aceito como alias/sinônimo de `kind`** (`AliasChoices("kind", "type")`), evitando quebras entre clientes e prompts que utilizem a nomenclatura da §5.3.
- Respostas serializadas e persistência gravam exclusivamente `kind`.

### 2. Contrato de `timestamp_precision`
- Toda evidência resolvida pelo backend declara `timestamp_precision` usando o enum `TimestampPrecision`:
  - `word`: o segmento possui `word_times_json` válido alinhado no nível de palavra.
  - `segment`: o segmento veio de ASR sem alinhamento por palavra.
  - `subtitle_segment`: o segmento veio de legenda fornecida/importada (`human_caption` ou `auto_caption`) sem alinhamento por palavra.
- O LLM **nunca** fornece `timestamp_precision`, `start_ms` ou `end_ms`; todos os metadados temporais são derivados exclusivamente pelo backend a partir do segmento canônico persistido.

### 3. Fronteira de segurança e orçamento nos adaptadores LLM
- O extrator encapsula trechos dentro de `<untrusted_transcript>...</untrusted_transcript>` com `[segment_id=<id>] <text>` e zero tool calling.
- Instruções de lente personalizada passam por `validate_custom_lens_instructions` (limite de 1.000 caracteres e bloqueio de tool calling, shell, acesso a arquivos e rede).
- `RemoteLlmAdapter` exige consentimento explícito (`remote_consent_granted=True`) e credencial não vazia antes de qualquer egress (AC-15: `403 FORBIDDEN` sem tráfego de rede), além de verificação prévia de `BudgetGuard` (AC-23: `429 RATE_LIMITED`).

## Consequências
- **Positivas:**
  - Elimina divergência entre `kind` (§7/§8) e `type` (§5.3/filtro de §8).
  - Clientes Windows/Android podem exibir exatamente a confiança temporal (`word`/`segment`/`subtitle_segment`) sem fingir precisão inexistente.
  - Mantém o contrato do extrator testável offline via `MockLlmAdapter` e `httpx.MockTransport`.
- **Negativas / Riscos:**
  - O módulo de prova (`packages/domain/proof.py`) deve consumir exatamente `InsightKind`, `SupportKind`, `TimestampPrecision` e `LensExtractionOutput` definidos em `packages/domain/lenses.py`.
