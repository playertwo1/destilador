# Destilador API v1 (F1 / PR-02)

Documentação da API local v1 do Destilador. O schema OpenAPI congelado está em [`openapi.json`](openapi.json) e as decisões de fechamento de contrato estão em [`docs/adr/0007-pr02-contract-gaps.md`](../adr/0007-pr02-contract-gaps.md).

## Base URL padrão

`http://127.0.0.1:8765`

## Autenticação

- Todas as rotas `/v1/*` exigem `Authorization: Bearer <token>`, **exceto**:
  - `GET /v1/health` (público local, sem segredos)
  - `POST /v1/auth/pairing/exchange` (autenticado por código temporário de uso único)
- Tokens em query string (ex.: `?token=...`) são **rejeitados com `401 UNAUTHORIZED`**.
- Toda resposta inclui o header `X-Request-Id`.
- Todos os erros seguem o envelope:
  ```json
  {
    "error": {
      "code": "UNAUTHORIZED",
      "message": "Autenticação obrigatória.",
      "retryable": false,
      "request_id": "req_..."
    }
  }
  ```

## Rotas disponíveis em PR-02

### Saúde e schema
- `GET /v1/health` — estado da API, versão e componentes locais (sem segredos).
- `GET /v1/openapi.json` e `GET /openapi.json` — schema OpenAPI JSON.
- `GET /v1/docs` — Swagger UI.

### Sessões locais e pareamento Android
- `POST /v1/auth/sessions` — cria sessão local (`201`, retorna `token` apenas na criação).
- `GET /v1/auth/sessions` — lista sessões sem expor tokens.
- `DELETE /v1/auth/sessions/{session_id}` — revoga sessão imediatamente.
- `POST /v1/auth/pairing/code` — gera código temporário de uso único (`201`).
- `POST /v1/auth/pairing/exchange` — troca código por sessão revogável vinculada a `device_name` (`201`).

### Configurações e lentes
- `GET /v1/settings` — retorna configurações não secretas.
- `PATCH /v1/settings` — atualiza apenas chaves permitidas não secretas (rejeita chaves extras/secretas com `422`).
- `GET /v1/lenses` — lista lentes e versões.
- `POST /v1/lenses` — cria lente personalizada validada (`201`).

### Fontes e notas pessoais
- `GET /v1/sources` — lista fontes paginada (`limit`, `cursor`, `status`, `q`, `language`).
- `GET /v1/sources/{source_id}` — detalhes da fonte (`404` se ausente ou excluída).
- `DELETE /v1/sources/{source_id}` — exclusão lógica assíncrona (`202`).
- `GET /v1/sources/{source_id}/notes` — lista notas da fonte.
- `POST /v1/sources/{source_id}/notes` — cria nota pessoal (`201`).
- `DELETE /v1/notes/{note_id}` — remove nota pessoal.

### Backups e restauração em staging
- `POST /v1/backups` — gera snapshot consistente + SHA-256 sem expor caminho absoluto (`201`).
- `POST /v1/backups/restore` — valida `filename` seguro (sem path traversal) e restaura em staging verificando hash e `integrity_check`.

## Variáveis de ambiente

| Variável | Padrão | Descrição |
|---|---|---|
| `DESTILADOR_DATA_DIR` | `%LOCALAPPDATA%\Destilador\data` | Diretório de dados local (`destilador.db`, `blobs/`, `backups/`). |
| `DESTILADOR_HOST` | `127.0.0.1` | Host de bind (loopback por padrão). |
| `DESTILADOR_PORT` | `8765` | Porta HTTP local. |
| `DESTILADOR_BOOTSTRAP_TOKEN` | unset | Token opcional para inicialização/testes locais; nunca é logado. |
