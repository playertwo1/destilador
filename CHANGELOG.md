# Changelog

Todas as mudanças notáveis do projeto Destilador serão documentadas neste arquivo.
O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e
[Semantic Versioning](https://semver.org/lang/pt-BR/).

## [Unreleased]

### Alterado
- Ajustes: confirmação antes de desconectar, validação do endereço do motor, avisos sempre visíveis, cópia do código de pareamento e lista de backups (#18).
- Ajustes no Android: o topo mostra o computador pareado e o estado real da conexão; endereço, provedor, provedores remotos e backup passam a ser alterados só no computador (#18).

## [0.1.0-alpha.4] - 2026-12-30 (pré-lançamento)

Inclui também tudo o que está listado na 0.1.0-alpha.3, que não foi publicada.

### Adicionado
- Importação de vídeos do YouTube pelas legendas públicas, sem baixar mídia (#17).
- Exportação em massa em ZIP por coleção, tag, filtro ou seleção múltipla na Biblioteca, com uma nota Markdown por fonte (#21).

## [0.1.0-alpha.3] - 2026-12-30 (não publicada, incluída na 0.1.0-alpha.4)

### Adicionado
- Ação "Salvar como nota" nos cartões de resposta da Consulta Citada (#16).
- Modo de leitura de texto para documentos e artigos, sem marcas de tempo, com selo de tipo de fonte na Biblioteca (#20).
- Persistência do tema escolhido (claro, escuro ou sistema) entre execuções (#22).

### Alterado
- Rótulos em português simples e importação de documentos e artigos mais visível; o campo manual de tamanho em bytes foi removido (#19).
- Telas usam os tokens semânticos de tema nos modos claro, escuro e alto contraste (#22).

### Corrigido
- Artigos web passam a ser gravados como `document_extract` e textos deixam de registrar duração (#20).

## [0.1.0-alpha.2] - 2026-12-28 (pré-lançamento)

- Consolida guardrails de CI/OpenAPI/secrets, hardening SQLite (BEGIN IMMEDIATE e chunked IN), APIs de artigos/highlights e melhorias de UX/polling no Flutter (#10).

## [0.1.0-alpha.1] - 2026-12-27 (pré-lançamento)

> Publicação autorizada pelo responsável em 2026-12-27. Seguem em aberto o piloto fechado (§17) e as decisões de marca e licença (`DECISOES.md` F4).

### Added (consolidado após o PR-10)

- Presets de exportação PKM, destaques na transcrição, tags, coleções e importação em lote (#6, #4).
- Sessões de perguntas e respostas, exportação de destaques e notas, consentimento por provedor e restauração segura do SQLite (#9).
- Migrações `0005` a `0009`: índices, embeddings binários, checkpoints de ASR e vínculo de exportações (#7).
- Confirmação antes de ações destrutivas e estados de erro com nova tentativa no cliente (#8).

### Added

- **F0 / PR-01 (`feat/pr-01-viabilidade`, `3dfeb60`) — Viabilidade e scaffold:**
  - Inventário das 13 referências da §12 + SQLite FTS5 (`docs/research/referencias-s12.md`).
  - ADRs iniciais `0001` a `0006` (`docs/adr/`).
  - Scaffold do monorepo (`packages/domain`, `packages/providers`, `packages/storage`, `services/api`, `services/worker`), scripts Windows (`bootstrap.ps1`, `doctor.ps1`, `run.ps1`) e CI mínima (`.github/workflows/ci.yml`).
  - Corpus sintético local SAPI PT/EN (`tests/fixtures/f0/`), benchmark ASR CPU INT8 real com `faster-whisper 1.2.1` (`tiny` e `base`), parser SRT/VTT inicial e protótipo da lente técnica (`docs/reports/f0-viabilidade.md`).
- **F1 / PR-02 (`feat/pr-02-fundacao`, `885e2a2`) — Fundação de storage e API v1:**
  - SQLite em modo WAL com `foreign_keys=ON` e FTS5; armazenamento de blobs deduplicado por SHA-256 (`packages/storage/blobs.py`); repositórios e backup/restore em staging com `integrity_check` e revogação de sessões pós-restore.
  - API FastAPI `/v1` autenticada por Bearer token em loopback (`127.0.0.1:8765`), pareamento privado revogável, settings, notes, backups, logs redigidos, contrato congelado em `docs/api/openapi.json` e `docs/adr/0007-pr02-contract-gaps.md`.
- **F1 / PR-03 (`feat/pr-03-entrada`, `669ab80`) — Ingestão, legendas e fila persistente:**
  - Preflight, validação por magic bytes, upload em streaming limitado, deduplicação (`409 existing_source_id`) e parser SRT/VTT preservando offsets sem acionar ASR.
  - Fila SQLite com lease/heartbeat, checkpoint, cancelamento limpo, chave de idempotência, `WorkerEngine` e endpoints de jobs + SSE.
- **F1 / PR-04 (`feat/pr-04-tempo`, `167524c`) — Tempo, ASR janelado e URL/RSS:**
  - Normalização FFmpeg (16 kHz mono sem remover silêncio), ASR janelado com ancoragem de fronteiras/reconciliação, chunking de 800–1200 tokens.
  - Adaptadores URL/RSS autorizados com defesa anti-SSRF (revalidação DNS e redirects), proteção XXE e limite de download.
- **F2 / PR-05 (`feat/pr-05-extracao`, `476034e`) — Lentes, LLM e prova canônica:**
  - Schemas das seis lentes (técnica, prática, conhecimento, crítica, oportunidades e personalizada restrita), `docs/adr/0008-pr05-lens-proof-contract.md`.
  - Adaptadores Mock, Ollama local (`trust_env=False`) e remoto opt-in com consentimento explícito e `BudgetGuard` (`AC-15`, `AC-23`).
  - Validador de prova canônica (`run → transcript → segment` na mesma fonte), retry estrutural limitado, estados `partial`/`failed` preservando transcrição e auditoria integral PR-01..PR-05 aprovada (Opus 5.6 High).
- **F2 / PR-06 (`feat/pr-06-recuperacao`, `d02a0f9`) — Busca, Q&A citado e exportação:**
  - Busca lexical FTS5 com preservação de símbolos de código, busca vetorial RRF opcional com fallback lexical automático (`AC-10`), purge completo com proteção de blobs compartilhados (`AC-13`) e `docs/adr/0009-pr06-search-export-contract.md`.
  - Q&A citado com recusa explícita `insufficient_evidence` (`AC-11`, `AC-22`), exportação UTF-8 em MD/TXT/JSON/SRT sem transcrição integral por padrão e sem vazamento de paths/links maliciosos (`AC-12`), integrações externas desligadas por padrão (`AC-19`).
- **F3 / PR-07 (`feat/pr-07-flutter-entrada`, `d4542bd`) — Cliente Flutter (Telas 01–04):**
  - Core Flutter, tema editorial escuro verde discreto, cliente HTTP autenticado v1, shell responsivo e telas `01 Biblioteca`, `02 Importar`, `03 Lentes` e `04 Processamento` com paginação, filtros reais e recuperação de job após reinício.
- **F3 / PR-08 (`feat/pr-08-flutter-leitura`, `d7808a7`) — Cliente Flutter (Telas 05–10):**
  - Telas `05 Resultado`, `06 Transcrição`, `07 Busca`, `08 Consulta`, `09 Exportar` e `10 Configurações` (incluindo backup/restore, pareamento e revogação de sessões).
  - Preservação de contexto de navegação, `ValueKey` por fonte no desktop, rolagem exata até segmento alvo (validada em auditoria com fonte Roboto real em 40/40 combinações), invalidação de estado de exportação e acessibilidade.
- **F4 / PR-09 (`feat/pr-09-distribuicao`, `42ec282`) — Distribuição Windows/Android e E2E:**
  - Empacotamento Windows portável determinístico sem admin (`scripts/package_windows.ps1`), `scripts/doctor.ps1 -Json`, `scripts/upgrade_rollback.ps1` e `docs/DEPLOY_WINDOWS.md`.
  - Empacotamento Android com política estrita de assinatura em `build.gradle.kts` (sem fallback silencioso para debug em `release`), validação `keytool`/`apksigner` (`scripts/package_android.ps1`), `docs/DEPLOY_ANDROID.md`, `docs/adr/0010-pr09-packaging-and-signing.md`.
  - Suíte E2E `tests/integration/test_e2e_full_journey.py` cobrindo a jornada `AC-01..AC-19` com mocks determinísticos na CI.
- **F4 / PR-10 (`feat/pr-10-decisao`, este candidato) — Decisão, licenças, CI e relatório final:**
  - Inventário consolidado de licenças e obrigações de redistribuição em [`docs/LICENSES.md`](docs/LICENSES.md).
  - Workflow `.github/workflows/ci.yml` expandido com job `flutter-client` (`flutter pub get`, `flutter analyze --no-pub`, `flutter test --no-pub` com Flutter `3.47.9`) e job `secret-scan`.
  - Relatório final de decisão com matriz `AC-01..AC-23`, histórico das auditorias independentes Opus 5.6 High e checklist de revisão humana/piloto em [`docs/reports/f4-pr10-decisao-final.md`](docs/reports/f4-pr10-decisao-final.md).

### Changed

- Corrigida em [`docs/DEPLOY_ANDROID.md`](docs/DEPLOY_ANDROID.md) a sintaxe do comando Tailscale Serve para `tailscale serve --bg 8765` (compatível com Tailscale `1.102.4` instalado; achado L3 da auditoria PR-09).

### Database Migrations

- `packages/storage/migrations/0001_initial.sql` — schema inicial (`schema_migrations`, `sources`, `media_assets`, `transcripts`, `segments`, `chunks`, `chunk_segments`, `lenses`, `runs`, `insights`, `evidence`, `notes`, `jobs`, `exports`, `embeddings`, `integration_events`, sessões/pareamento, settings e tabelas FTS5).
- `packages/storage/migrations/0002_indexes_and_triggers.sql` — índices secundários e triggers de integridade referencial cruzada (`trg_runs_validate_source_transcript_*`, `trg_evidence_validate_transcript_*`, `trg_chunk_segments_validate_transcript_insert`).

### Rollback

Procedimento seguro suportado via [`scripts/upgrade_rollback.ps1`](scripts/upgrade_rollback.ps1) (alvo padrão `destilador.db` em `%LOCALAPPDATA%\Destilador\data`):

1. **Antes do upgrade:** `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action upgrade` cria backup consistente (`Database.backup()`) antes de aplicar migrações pendentes, grava ponteiro `last_pre_upgrade_backup.json` e executa `PRAGMA integrity_check`.
2. **Rollback:** `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action rollback` restaura o backup apontado via `Database.restore_from_staging()` exigindo validação de SHA-256 (`ExpectedSha256` ou manifest irmão), executando `integrity_check` + `foreign_key_check` e revogando todas as sessões antigas (dispositivos Android devem re-parear após restore).
3. **Atenção (achado residual não bloqueante da auditoria PR-09):** quando `upgrade` é executado sem migrações pendentes e já existe ponteiro válido, ele preserva o ponteiro antigo; portanto, um rollback posterior restaura aquele backup anterior sem criar cópia automática do estado intermediário. Faça backup manual (`POST /v1/backups`) antes de qualquer rollback intencional.

### Known Limitations

- **Ollama não instalado localmente:** execução real de LLM local via Ollama permanece `NOT_RUN`; a suíte automatizada e E2E exercitam `MockLlmAdapter`.
- **`faster-whisper` não instalado no `.venv` padrão:** foi validado em ambiente isolado no benchmark F0 (`1.2.1`, CPU INT8, RTF `0.0318–0.0521` com `base`); no `.venv` padrão, `doctor.ps1` reporta `WARN (opcional)`.
- **Assinatura de produção pendente:** não há certificado Authenticode (Windows) nem keystore de produção (Android) configurados. O empacotamento Windows gera bundle ZIP portável (ADR 0010), e o APK gerado em `dist/android/` é exclusivamente `debug-smoke` (`signed=false`).
- **Piloto humano não executado (§17):** corpus autorizado de 10 conteúdos de tecnologia e gestão, 30 perguntas rotuladas e amostra humana independente de 100 conclusões permanecem `PENDENTE AVALIAÇÃO HUMANA`.
- **Licença, marca e distribuição FFmpeg pendentes:** não existe arquivo `LICENSE` na raiz (`DECISOES.md` F4). O `ffmpeg` local (`gyan.dev full_build`) é compilado com `--enable-gpl --enable-version3` (GPLv3); decidir estratégia antes de redistribuição externa (`docs/LICENSES.md`).
- **Achados não bloqueantes registrados nas auditorias anteriores:**
  - PR-05 (LOW): em segmento de até 800 ms, sobreposição de 200 ms atinge 25% na guarda de reconciliação ASR.
  - PR-08 (MEDIUM/LOW): em `transcript_screen.dart`, lista sem destaque já rolada + "Ir para tempo" no 1º segmento pode não voltar ao topo; possível overflow no cabeçalho em altura útil muito reduzida (360×640 com teclado ou 320×568 escala 1.5); "Limpar busca" sem destaque válido volta para `transcripts.first`; teste H6 no repo não carrega fonte Roboto real.
  - PR-09 (MEDIUM): `upgrade` sem migração pendente mantém ponteiro de rollback anterior.

### Artifact Checksums (SHA-256)

Medidos localmente nesta máquina Windows (`2026-12-25`):

> **Nota sobre a origem dos artefatos:** `destilador_client.exe` (`91136` bytes) e `destilador-1.0.0-android-debug-smoke.apk` são **builds da rodada PR-09** (anteriores ao bump de `apps/client/pubspec.yaml` para `0.1.0+1` e à configuração de `signingConfigs.release` em `build.gradle.kts`). Além disso, o SHA-256 de `destilador_client.exe` cobre apenas o binário executável (não inclui `data/app.so`). Recomenda-se **rebuild completo** após a aprovação humana para gerar os artefatos finais versionados `0.1.0-alpha.1`.

| Artefato | Rótulo | Tamanho (bytes) | SHA-256 |
| --- | --- | ---: | --- |
| `apps/client/build/windows/x64/runner/Release/destilador_client.exe` | Windows x64 Release (não assinado, rodada PR-09) | `91136` | `c256524867913de074ab15220323593f353c584631c851c5d408641baca35e83` |
| `dist/android/destilador-1.0.0-android-debug-smoke.apk` | Android **`debug-smoke`** (`signed=false`, rodada PR-09, **NÃO é release**) | `150857180` | `d7222e1a3d7e9cef9df636e8fcceedea6b54e03c2212df3ae7d97c5e0c8ff759` |
