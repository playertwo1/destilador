# Changelog

Todas as mudanÃ§as notÃ¡veis do projeto Destilador serÃ£o documentadas neste arquivo.
O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e
[Semantic Versioning](https://semver.org/lang/pt-BR/).

## [Unreleased]

## [0.1.0-alpha.2] - 2026-12-28 (pré-lançamento)

- Consolida guardrails de CI/OpenAPI/secrets, hardening SQLite (BEGIN IMMEDIATE e chunked IN), APIs de artigos/highlights e melhorias de UX/polling no Flutter (#10).

## [0.1.0-alpha.1] - 2026-12-27 (prÃ©-lanÃ§amento)

> PublicaÃ§Ã£o autorizada pelo responsÃ¡vel em 2026-12-27. Seguem em aberto o piloto fechado (Â§17) e as decisÃµes de marca e licenÃ§a (`DECISOES.md` F4).

### Added (consolidado apÃ³s o PR-10)

- Presets de exportaÃ§Ã£o PKM, destaques na transcriÃ§Ã£o, tags, coleÃ§Ãµes e importaÃ§Ã£o em lote (#6, #4).
- SessÃµes de perguntas e respostas, exportaÃ§Ã£o de destaques e notas, consentimento por provedor e restauraÃ§Ã£o segura do SQLite (#9).
- MigraÃ§Ãµes `0005` a `0009`: Ã­ndices, embeddings binÃ¡rios, checkpoints de ASR e vÃ­nculo de exportaÃ§Ãµes (#7).
- ConfirmaÃ§Ã£o antes de aÃ§Ãµes destrutivas e estados de erro com nova tentativa no cliente (#8).

### Added

- **F0 / PR-01 (`feat/pr-01-viabilidade`, `3dfeb60`) â€” Viabilidade e scaffold:**
  - InventÃ¡rio das 13 referÃªncias da Â§12 + SQLite FTS5 (`docs/research/referencias-s12.md`).
  - ADRs iniciais `0001` a `0006` (`docs/adr/`).
  - Scaffold do monorepo (`packages/domain`, `packages/providers`, `packages/storage`, `services/api`, `services/worker`), scripts Windows (`bootstrap.ps1`, `doctor.ps1`, `run.ps1`) e CI mÃ­nima (`.github/workflows/ci.yml`).
  - Corpus sintÃ©tico local SAPI PT/EN (`tests/fixtures/f0/`), benchmark ASR CPU INT8 real com `faster-whisper 1.2.1` (`tiny` e `base`), parser SRT/VTT inicial e protÃ³tipo da lente tÃ©cnica (`docs/reports/f0-viabilidade.md`).
- **F1 / PR-02 (`feat/pr-02-fundacao`, `885e2a2`) â€” FundaÃ§Ã£o de storage e API v1:**
  - SQLite em modo WAL com `foreign_keys=ON` e FTS5; armazenamento de blobs deduplicado por SHA-256 (`packages/storage/blobs.py`); repositÃ³rios e backup/restore em staging com `integrity_check` e revogaÃ§Ã£o de sessÃµes pÃ³s-restore.
  - API FastAPI `/v1` autenticada por Bearer token em loopback (`127.0.0.1:8765`), pareamento privado revogÃ¡vel, settings, notes, backups, logs redigidos, contrato congelado em `docs/api/openapi.json` e `docs/adr/0007-pr02-contract-gaps.md`.
- **F1 / PR-03 (`feat/pr-03-entrada`, `669ab80`) â€” IngestÃ£o, legendas e fila persistente:**
  - Preflight, validaÃ§Ã£o por magic bytes, upload em streaming limitado, deduplicaÃ§Ã£o (`409 existing_source_id`) e parser SRT/VTT preservando offsets sem acionar ASR.
  - Fila SQLite com lease/heartbeat, checkpoint, cancelamento limpo, chave de idempotÃªncia, `WorkerEngine` e endpoints de jobs + SSE.
- **F1 / PR-04 (`feat/pr-04-tempo`, `167524c`) â€” Tempo, ASR janelado e URL/RSS:**
  - NormalizaÃ§Ã£o FFmpeg (16 kHz mono sem remover silÃªncio), ASR janelado com ancoragem de fronteiras/reconciliaÃ§Ã£o, chunking de 800â€“1200 tokens.
  - Adaptadores URL/RSS autorizados com defesa anti-SSRF (revalidaÃ§Ã£o DNS e redirects), proteÃ§Ã£o XXE e limite de download.
- **F2 / PR-05 (`feat/pr-05-extracao`, `476034e`) â€” Lentes, LLM e prova canÃ´nica:**
  - Schemas das seis lentes (tÃ©cnica, prÃ¡tica, conhecimento, crÃ­tica, oportunidades e personalizada restrita), `docs/adr/0008-pr05-lens-proof-contract.md`.
  - Adaptadores Mock, Ollama local (`trust_env=False`) e remoto opt-in com consentimento explÃ­cito e `BudgetGuard` (`AC-15`, `AC-23`).
  - Validador de prova canÃ´nica (`run â†’ transcript â†’ segment` na mesma fonte), retry estrutural limitado, estados `partial`/`failed` preservando transcriÃ§Ã£o e auditoria integral PR-01..PR-05 aprovada (Opus 5.6 High).
- **F2 / PR-06 (`feat/pr-06-recuperacao`, `d02a0f9`) â€” Busca, Q&A citado e exportaÃ§Ã£o:**
  - Busca lexical FTS5 com preservaÃ§Ã£o de sÃ­mbolos de cÃ³digo, busca vetorial RRF opcional com fallback lexical automÃ¡tico (`AC-10`), purge completo com proteÃ§Ã£o de blobs compartilhados (`AC-13`) e `docs/adr/0009-pr06-search-export-contract.md`.
  - Q&A citado com recusa explÃ­cita `insufficient_evidence` (`AC-11`, `AC-22`), exportaÃ§Ã£o UTF-8 em MD/TXT/JSON/SRT sem transcriÃ§Ã£o integral por padrÃ£o e sem vazamento de paths/links maliciosos (`AC-12`), integraÃ§Ãµes externas desligadas por padrÃ£o (`AC-19`).
- **F3 / PR-07 (`feat/pr-07-flutter-entrada`, `d4542bd`) â€” Cliente Flutter (Telas 01â€“04):**
  - Core Flutter, tema editorial escuro verde discreto, cliente HTTP autenticado v1, shell responsivo e telas `01 Biblioteca`, `02 Importar`, `03 Lentes` e `04 Processamento` com paginaÃ§Ã£o, filtros reais e recuperaÃ§Ã£o de job apÃ³s reinÃ­cio.
- **F3 / PR-08 (`feat/pr-08-flutter-leitura`, `d7808a7`) â€” Cliente Flutter (Telas 05â€“10):**
  - Telas `05 Resultado`, `06 TranscriÃ§Ã£o`, `07 Busca`, `08 Consulta`, `09 Exportar` e `10 ConfiguraÃ§Ãµes` (incluindo backup/restore, pareamento e revogaÃ§Ã£o de sessÃµes).
  - PreservaÃ§Ã£o de contexto de navegaÃ§Ã£o, `ValueKey` por fonte no desktop, rolagem exata atÃ© segmento alvo (validada em auditoria com fonte Roboto real em 40/40 combinaÃ§Ãµes), invalidaÃ§Ã£o de estado de exportaÃ§Ã£o e acessibilidade.
- **F4 / PR-09 (`feat/pr-09-distribuicao`, `42ec282`) â€” DistribuiÃ§Ã£o Windows/Android e E2E:**
  - Empacotamento Windows portÃ¡vel determinÃ­stico sem admin (`scripts/package_windows.ps1`), `scripts/doctor.ps1 -Json`, `scripts/upgrade_rollback.ps1` e `docs/DEPLOY_WINDOWS.md`.
  - Empacotamento Android com polÃ­tica estrita de assinatura em `build.gradle.kts` (sem fallback silencioso para debug em `release`), validaÃ§Ã£o `keytool`/`apksigner` (`scripts/package_android.ps1`), `docs/DEPLOY_ANDROID.md`, `docs/adr/0010-pr09-packaging-and-signing.md`.
  - SuÃ­te E2E `tests/integration/test_e2e_full_journey.py` cobrindo a jornada `AC-01..AC-19` com mocks determinÃ­sticos na CI.
- **F4 / PR-10 (`feat/pr-10-decisao`, este candidato) â€” DecisÃ£o, licenÃ§as, CI e relatÃ³rio final:**
  - InventÃ¡rio consolidado de licenÃ§as e obrigaÃ§Ãµes de redistribuiÃ§Ã£o em [`docs/LICENSES.md`](docs/LICENSES.md).
  - Workflow `.github/workflows/ci.yml` expandido com job `flutter-client` (`flutter pub get`, `flutter analyze --no-pub`, `flutter test --no-pub` com Flutter `3.47.9`) e job `secret-scan`.
  - RelatÃ³rio final de decisÃ£o com matriz `AC-01..AC-23`, histÃ³rico das auditorias independentes Opus 5.6 High e checklist de revisÃ£o humana/piloto em [`docs/reports/f4-pr10-decisao-final.md`](docs/reports/f4-pr10-decisao-final.md).

### Changed

- Corrigida em [`docs/DEPLOY_ANDROID.md`](docs/DEPLOY_ANDROID.md) a sintaxe do comando Tailscale Serve para `tailscale serve --bg 8765` (compatÃ­vel com Tailscale `1.102.4` instalado; achado L3 da auditoria PR-09).

### Database Migrations

- `packages/storage/migrations/0001_initial.sql` â€” schema inicial (`schema_migrations`, `sources`, `media_assets`, `transcripts`, `segments`, `chunks`, `chunk_segments`, `lenses`, `runs`, `insights`, `evidence`, `notes`, `jobs`, `exports`, `embeddings`, `integration_events`, sessÃµes/pareamento, settings e tabelas FTS5).
- `packages/storage/migrations/0002_indexes_and_triggers.sql` â€” Ã­ndices secundÃ¡rios e triggers de integridade referencial cruzada (`trg_runs_validate_source_transcript_*`, `trg_evidence_validate_transcript_*`, `trg_chunk_segments_validate_transcript_insert`).

### Rollback

Procedimento seguro suportado via [`scripts/upgrade_rollback.ps1`](scripts/upgrade_rollback.ps1) (alvo padrÃ£o `destilador.db` em `%LOCALAPPDATA%\Destilador\data`):

1. **Antes do upgrade:** `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action upgrade` cria backup consistente (`Database.backup()`) antes de aplicar migraÃ§Ãµes pendentes, grava ponteiro `last_pre_upgrade_backup.json` e executa `PRAGMA integrity_check`.
2. **Rollback:** `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action rollback` restaura o backup apontado via `Database.restore_from_staging()` exigindo validaÃ§Ã£o de SHA-256 (`ExpectedSha256` ou manifest irmÃ£o), executando `integrity_check` + `foreign_key_check` e revogando todas as sessÃµes antigas (dispositivos Android devem re-parear apÃ³s restore).
3. **AtenÃ§Ã£o (achado residual nÃ£o bloqueante da auditoria PR-09):** quando `upgrade` Ã© executado sem migraÃ§Ãµes pendentes e jÃ¡ existe ponteiro vÃ¡lido, ele preserva o ponteiro antigo; portanto, um rollback posterior restaura aquele backup anterior sem criar cÃ³pia automÃ¡tica do estado intermediÃ¡rio. FaÃ§a backup manual (`POST /v1/backups`) antes de qualquer rollback intencional.

### Known Limitations

- **Ollama nÃ£o instalado localmente:** execuÃ§Ã£o real de LLM local via Ollama permanece `NOT_RUN`; a suÃ­te automatizada e E2E exercitam `MockLlmAdapter`.
- **`faster-whisper` nÃ£o instalado no `.venv` padrÃ£o:** foi validado em ambiente isolado no benchmark F0 (`1.2.1`, CPU INT8, RTF `0.0318â€“0.0521` com `base`); no `.venv` padrÃ£o, `doctor.ps1` reporta `WARN (opcional)`.
- **Assinatura de produÃ§Ã£o pendente:** nÃ£o hÃ¡ certificado Authenticode (Windows) nem keystore de produÃ§Ã£o (Android) configurados. O empacotamento Windows gera bundle ZIP portÃ¡vel (ADR 0010), e o APK gerado em `dist/android/` Ã© exclusivamente `debug-smoke` (`signed=false`).
- **Piloto humano nÃ£o executado (Â§17):** corpus autorizado de 10 conteÃºdos de tecnologia e gestÃ£o, 30 perguntas rotuladas e amostra humana independente de 100 conclusÃµes permanecem `PENDENTE AVALIAÃ‡ÃƒO HUMANA`.
- **LicenÃ§a, marca e distribuiÃ§Ã£o FFmpeg pendentes:** nÃ£o existe arquivo `LICENSE` na raiz (`DECISOES.md` F4). O `ffmpeg` local (`gyan.dev full_build`) Ã© compilado com `--enable-gpl --enable-version3` (GPLv3); decidir estratÃ©gia antes de redistribuiÃ§Ã£o externa (`docs/LICENSES.md`).
- **Achados nÃ£o bloqueantes registrados nas auditorias anteriores:**
  - PR-05 (LOW): em segmento de atÃ© 800 ms, sobreposiÃ§Ã£o de 200 ms atinge 25% na guarda de reconciliaÃ§Ã£o ASR.
  - PR-08 (MEDIUM/LOW): em `transcript_screen.dart`, lista sem destaque jÃ¡ rolada + "Ir para tempo" no 1Âº segmento pode nÃ£o voltar ao topo; possÃ­vel overflow no cabeÃ§alho em altura Ãºtil muito reduzida (360Ã—640 com teclado ou 320Ã—568 escala 1.5); "Limpar busca" sem destaque vÃ¡lido volta para `transcripts.first`; teste H6 no repo nÃ£o carrega fonte Roboto real.
  - PR-09 (MEDIUM): `upgrade` sem migraÃ§Ã£o pendente mantÃ©m ponteiro de rollback anterior.

### Artifact Checksums (SHA-256)

Medidos localmente nesta mÃ¡quina Windows (`2026-12-25`):

> **Nota sobre a origem dos artefatos:** `destilador_client.exe` (`91136` bytes) e `destilador-1.0.0-android-debug-smoke.apk` sÃ£o **builds da rodada PR-09** (anteriores ao bump de `apps/client/pubspec.yaml` para `0.1.0+1` e Ã  configuraÃ§Ã£o de `signingConfigs.release` em `build.gradle.kts`). AlÃ©m disso, o SHA-256 de `destilador_client.exe` cobre apenas o binÃ¡rio executÃ¡vel (nÃ£o inclui `data/app.so`). Recomenda-se **rebuild completo** apÃ³s a aprovaÃ§Ã£o humana para gerar os artefatos finais versionados `0.1.0-alpha.1`.

| Artefato | RÃ³tulo | Tamanho (bytes) | SHA-256 |
| --- | --- | ---: | --- |
| `apps/client/build/windows/x64/runner/Release/destilador_client.exe` | Windows x64 Release (nÃ£o assinado, rodada PR-09) | `91136` | `c256524867913de074ab15220323593f353c584631c851c5d408641baca35e83` |
| `dist/android/destilador-1.0.0-android-debug-smoke.apk` | Android **`debug-smoke`** (`signed=false`, rodada PR-09, **NÃƒO Ã© release**) | `150857180` | `d7222e1a3d7e9cef9df636e8fcceedea6b54e03c2212df3ae7d97c5e0c8ff759` |
