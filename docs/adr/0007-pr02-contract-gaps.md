# ADR 0007 — Fechamento de lacunas de contrato (F1 / PR-02)

- **Status:** Aceita para implementação de PR-02 (requer revisão humana de segurança/auth antes do merge — §16)
- **Data:** 2026-12-24
- **Relacionado a:** `CONTRATOS.md`, `docs/adr/0002-storage-sqlite-blobs.md`, `docs/adr/0004-local-auth-pairing.md`, `docs/adr/0006-migrations-strategy.md`, `fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md` §§7, 8, 10, AC-14, AC-15, AC-16

## Contexto
A especificação técnica (§8) lista as rotas centrais de ingestão, processamento, busca, Q&A e exportação, mas `CONTRATOS.md` registra lacunas que precisam ser congeladas antes que os clientes Windows/Android (F3) e o worker (PR-03/04) consumam a API v1:

1. Emissão, listagem e revogação de sessões locais.
2. Fluxo de pareamento explícito para o cliente Android.
3. Disparo de backup consistente e restauração segura em staging.
4. CRUD mínimo de notas pessoais sem alterar provas/evidências originais.
5. Entrega autenticada de mídia e downloads sem expor caminhos absolutos do servidor.
6. Política estrita de rejeição de tokens em query string e de chaves secretas em `settings`.

## Decisão

### 1. Autenticação Bearer e sessões locais
- Todas as rotas `/v1/*` exigem o header `Authorization: Bearer <token>`, **exceto**:
  - `GET /v1/health` (estado/versão/componentes não sensíveis).
  - `POST /v1/auth/pairing/exchange` (autenticado por código temporário de uso único).
- **Proibido token em query string:** se a requisição contiver parâmetros como `token`, `access_token` ou `api_key` na query string em rota protegida (ou tentar autenticar por query string), a API responde `401 UNAUTHORIZED` com envelope de erro padronizado e sem registrar o valor em log.
- O token completo é retornado **apenas no momento da criação** (`POST /v1/auth/sessions` ou `POST /v1/auth/pairing/exchange`) e nunca é persistido em texto plano no SQLite (apenas hash).
- Um `DESTILADOR_BOOTSTRAP_TOKEN` opcional (ambiente local/testes) pode autorizar a primeira chamada administrativa para emitir uma sessão local sem gravar segredo no banco; nunca é exibido em respostas nem logado.
- Rotas de sessão:
  - `POST /v1/auth/sessions` — cria sessão local (`label`, `ttl_seconds` opcional, padrão 86400s, limite validado). Retorna `201` com `id`, `label`, `token`, `expires_at`, `created_at`.
  - `GET /v1/auth/sessions` — lista sessões sem expor tokens (`id`, `label`, `device_name`, `created_at`, `expires_at`, `revoked_at`).
  - `DELETE /v1/auth/sessions/{session_id}` — revoga a sessão imediatamente (`200` com `revoked: true` ou `404`). Requisições subsequentes com aquele token retornam `401`.

### 2. Pareamento Android (código temporário de uso único)
- `POST /v1/auth/pairing/code` (autenticado) — gera um código de pareamento com TTL curto (padrão 300s). Retorna `201` com `code`, `expires_at`.
- `POST /v1/auth/pairing/exchange` (público controlado por código) — recebe `{"code": "...", "device_name": "..."}`.
  - Código válido, não expirado e não utilizado é consumido atomicamente (uso único) e emite uma sessão revogável vinculada a `device_name` (`201`).
  - Código inválido, expirado ou já utilizado retorna `401 UNAUTHORIZED`.
- Em produção LAN, o uso de pareamento continua sujeito às exigências da ADR 0004 (LAN privada com TLS ou túnel privado autenticado).

### 3. Backup e restauração em staging
- `POST /v1/backups` (autenticado) — gera snapshot consistente do SQLite + checksum SHA-256 no diretório de backups configurado.
  - A resposta retorna **somente identificador opaco** (`backup_name` / `file_name`, sem caminho absoluto do servidor), `sha256`, `size_bytes` e `created_at`.
- `POST /v1/backups/restore` (autenticado) — recebe `{"backup_name": "...", "expected_sha256": "..."}`.
  - `backup_name` é validado estritamente (somente nome simples de arquivo, sem `/`, `\`, `..`, drive letter ou path absoluto). Violação retorna `400 VALIDATION_ERROR`/`INVALID_INPUT`.
  - O restore é executado em staging pela camada de storage, validando `sha256` (quando informado) e `PRAGMA integrity_check;`. Em caso de sucesso, retorna resumo sem expor caminho absoluto do servidor.

### 4. Notas pessoais
- Notas pessoais são separadas de `insights` e `evidence` (nunca alteram a prova original).
- Rotas autenticadas:
  - `GET /v1/sources/{source_id}/notes` — lista notas da fonte (`404` se a fonte não existir ou estiver excluída).
  - `POST /v1/sources/{source_id}/notes` — cria nota (`note`, `insight_id` opcional). Retorna `201`.
  - `DELETE /v1/notes/{note_id}` — remove a nota (`200` ou `404`).

### 5. Entrega autenticada de mídia (seek) e downloads sem caminho absoluto
- Nenhum endpoint retorna caminhos absolutos do sistema de arquivos do servidor (`C:\...`, `/home/...`, etc.).
- Todos os downloads e streams usam identificadores opacos (UUID ou nome de arquivo validado) e exigem `Authorization: Bearer <token>`:
  - **Downloads de exportação** (contrato para PR-06): `GET /v1/exports/{export_id}/download` faz streaming autenticado com `Content-Disposition: attachment; filename="<nome-sanitizado>"`, `X-Content-Type-Options: nosniff` e `Cache-Control: no-store`.
  - **Mídia local para player/seek** (contrato para PR-03/PR-08): `GET /v1/media/{asset_id}/stream` (e `HEAD`) resolve `asset_id` → `safe_relative_path` dentro do `BlobStore`, responde `Accept-Ranges: bytes`, suporta `Range` (`206 Partial Content`) para seek local e envia `Content-Disposition: inline; filename="<nome-sanitizado>"` com `X-Content-Type-Options: nosniff`.
- Nomes de arquivo em `Content-Disposition` são sanitizados (ASCII seguro, sem CR/LF, aspas ou separadores de diretório).

### 6. Configurações não secretas (`settings`)
- `GET /v1/settings` retorna apenas configurações não secretas.
- `PATCH /v1/settings` aceita apenas atualização de chaves permitidas/não secretas. Qualquer chave com padrão de segredo (`api_key`, `token`, `secret`, `password`, `credential`, `private_key`, `authorization`, `bearer`) é **rejeitada com `422`** e nunca gravada no SQLite.

### 7. Envelope de erro e `request_id`
- Toda resposta recebe header `X-Request-Id` (reaproveitado se válido na requisição ou gerado como `req_<hex>`).
- Todo erro (`DestiladorError`, validação FastAPI `422`, `HTTPException` e exceções inesperadas `500`) retorna:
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
- Erros `500` nunca expõem stack trace, caminhos absolutos ou mensagens brutas de fornecedor.

## Consequências
- **Positivas:**
  - Fecha as lacunas de PR-02 apontadas em `CONTRATOS.md` antes do início dos clientes F3 e do worker PR-03.
  - Mantém o contrato OpenAPI congelável em `docs/api/openapi.json`.
  - Impede vazamento de segredos em URLs, SQLite, respostas e logs.
- **Negativas / Riscos:**
  - `GET /v1/media/{asset_id}/stream` e `GET /v1/exports/{export_id}/download` ficam contratados aqui, mas sua implementação completa depende de `media_assets` (PR-03) e `exports` (PR-06).
  - Requer revisão humana obrigatória antes do merge (§16) por envolver autenticação, pareamento e restore.
