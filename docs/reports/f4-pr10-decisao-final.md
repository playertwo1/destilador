# Relatório Final de Decisão — F4 / PR-10 (Destilador)

- **Data UTC:** `2026-12-25`
- **Branch atual:** `feat/pr-10-decisao` (base `HEAD`: `42ec282`; `main` permanece intocada em `e83681a`)
- **Versão candidata:** `0.1.0-alpha.1` (candidato interno à revisão humana — **NÃO publicado, NÃO mesclado, NÃO assinado para produção**)
- **Veredito técnico automatizado:** **PASS (suíte determinística offline)** — todos os checks automatizados (`ruff`, `pytest`, OpenAPI, `flutter analyze`, `flutter test`, `doctor -Json`, `package_android -CheckOnly`, varredura de segredos) saíram com `exit code 0`.
- **Veredito de lançamento público (§14 / §17 / §18):** **PENDENTE AVALIAÇÃO HUMANA** — LLM local real (`Ollama`), build Android `release` assinado, instalador Windows assinado, teste físico Android↔Windows sobre TLS e piloto fechado (10 conteúdos / 30 perguntas / amostra humana de 100 conclusões) permanecem **`NOT_RUN`**.

---

## 1. Sumário Executivo e Mapa de Branches / Commits

O desenvolvimento seguiu estritamente a ordem obrigatória do [`ROADMAP.md`](../../ROADMAP.md), com uma branch por entrega e auditorias independentes (Claude Opus 5.6 High) antes da liberação de cada onda seguinte. A branch `main` permanece intacta no commit documental inicial.

| Branch | SHA | Entrega | Mensagem de commit |
| --- | --- | --- | --- |
| `main` | `e83681a` | Base documental | `Documenta as dez telas com imagens e movimento para Android e Windows` |
| `feat/pr-01-viabilidade` | `3dfeb60` | F0 / PR-01 | `feat(f0): PR-01 viabilidade, pesquisa s12, ADRs, scaffold, CI e benchmark ASR CPU` |
| `feat/pr-02-fundacao` | `885e2a2` | F1 / PR-02 | `feat(f1): PR-02 fundacao SQLite WAL+FTS5, blobs SHA-256, restore staging e API v1 autenticada` |
| `feat/pr-03-entrada` | `669ab80` | F1 / PR-03 | `feat(f1): PR-03 preflight, upload limitado, SRT/VTT, fila SQLite, lease, checkpoint e SSE` |
| `feat/pr-04-tempo` | `167524c` | F1 / PR-04 | `feat(f1): PR-04 normalizacao FFmpeg, ASR janelado com ancoragem, chunking e URL/RSS anti-SSRF` |
| `feat/pr-05-extracao` | `476034e` | F2 / PR-05 | `feat(f2): PR-05 lentes, LLM local/remoto, validador prova e auditoria integral PR-01..PR-05 PASS` |
| `feat/pr-06-recuperacao` | `d02a0f9` | F2 / PR-06 | `feat(f2): PR-06 busca FTS5+simbolos, vetores RRF opcional, purge AC-13, Q&A citado e exportacao (Opus PASS)` |
| `feat/pr-07-flutter-entrada` | `d4542bd` | F3 / PR-07 | `feat(f3): PR-07 cliente Flutter telas 01-04, auth/pareamento, filtros reais e recuperacao de job (Opus PASS)` |
| `feat/pr-08-flutter-leitura` | `d7808a7` | F3 / PR-08 | `feat(f3): PR-08 cliente Flutter telas 05-10, contexto preservado, scroll exato e acessibilidade (Opus PASS)` |
| `feat/pr-09-distribuicao` | `42ec282` | F4 / PR-09 | `feat(f4): PR-09 distribuicao Windows/Android, doctor -Json, upgrade/rollback e E2E (Opus PASS)` |
| `feat/pr-10-decisao` | `42ec282` + arquivos PR-10 | F4 / PR-10 | Decisão, licenças, CI Flutter/secret-scan, correção L3 `DEPLOY_ANDROID.md`, changelog e este relatório (ainda sem commit/push/merge) |

---

## 2. Regressão Completa Executada em PR-10 (números exatos)

Ambiente: Windows 11 (`Intel Core Ultra X7 358H`, `31.4 GB RAM`, `Intel Arc B390` sem CUDA), Python `3.12.10` (`.venv`), SQLite `3.49.1` com FTS5, FFmpeg `9.0.1-full_build-www.gyan.dev`, Flutter `3.47.9` (Dart `3.13.7`, em `C:\Users\notefael\tools\flutter\bin\flutter.bat`), `HEAD` = `42ec282`.

| Verificação | Comando executado | Exit | Resultado exato |
| --- | --- | ---: | --- |
| Lint Python | `.venv\Scripts\python.exe -m ruff check .` | `0` | `All checks passed!` |
| Suíte Python integral | `.venv\Scripts\python.exe -m pytest -q` (validado em Windows PowerShell 5.1 e `pwsh` 7) | `0` | **`211 passed, 1 warning`** (`StarletteDeprecationWarning` de `httpx` no `TestClient`) |
| Paridade OpenAPI | `.venv\Scripts\python.exe -c "... assert app.openapi() == frozen"` | `0` | `OPENAPI_OK` |
| Análise Flutter | `C:\Users\notefael\tools\flutter\bin\flutter.bat analyze --no-pub` (em `apps/client`) | `0` | `No issues found! (ran in 47.6s)` |
| Testes Flutter | `C:\Users\notefael\tools\flutter\bin\flutter.bat test --no-pub` (em `apps/client`) | `0` | **`50 passed`** (`00:04 +50: All tests passed!`) |
| Diagnóstico do ambiente | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/doctor.ps1 -Json` | `0` | `"status": "ok"`, `"failures": 0` (3 `WARN` opcionais: `faster-whisper`, `ollama`, `API local` desligada; 300.93 GB livres; `%LOCALAPPDATA%\Destilador\data` gravável sem admin) |
| Pré-requisitos Android | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_android.ps1 -CheckOnly` | `0` | `[OK]` Flutter `3.47.9`, Android SDK, Java 21, Gradle Wrapper, `INTERNET`, `Seguranca Keystores` |
| Varredura de segredos / keystores | `git ls-files` + varredura de disco + `git grep` (regex `AKIA\|ghp_\|gho_\|github_pat_\|sk-\|xox*\|AIza\|PRIVATE KEY`) | `0` / `1` (sem matches) | **0** arquivos `.keystore`, `.jks`, `key.properties`, `.env`, `.pem`, `.p12`, `.pfx`; **0** padrões de token/chave privada em arquivos rastreados |
| Sintaxe YAML do CI | `yaml.safe_load('.github/workflows/ci.yml')` | `0` | `CI_YAML_OK jobs: ['check', 'flutter-client', 'secret-scan']` |
| Help Tailscale local | `tailscale version; tailscale serve --help` | `0` | Tailscale `1.102.4` confirma `tailscale serve --bg 8765` (corrigido em [`docs/DEPLOY_ANDROID.md`](../DEPLOY_ANDROID.md)) |
| GitHub Actions (execução remota no CI) | — | NOT_RUN | Workflow validado por sintaxe YAML e execução local; execução remota aguarda push autorizado |

### Artefatos medidos e checksums SHA-256

> **Nota sobre a origem dos artefatos:** `destilador_client.exe` (`91136` bytes) e `destilador-1.0.0-android-debug-smoke.apk` são **builds da rodada PR-09** (anteriores ao bump de `apps/client/pubspec.yaml` para `0.1.0+1` e à configuração de `signingConfigs.release` em `build.gradle.kts`). Além disso, o SHA-256 de `destilador_client.exe` cobre apenas o binário executável (não inclui `data/app.so`). Recomenda-se **rebuild completo** após a aprovação humana para gerar os artefatos finais versionados `0.1.0-alpha.1`.

| Artefato | Rótulo | Tamanho (bytes) | SHA-256 |
| --- | --- | ---: | --- |
| `apps/client/build/windows/x64/runner/Release/destilador_client.exe` | Windows x64 Release (não assinado, rodada PR-09) | `91136` | `c256524867913de074ab15220323593f353c584631c851c5d408641baca35e83` |
| `dist/android/destilador-1.0.0-android-debug-smoke.apk` | Android **`debug-smoke`** (`signed=false`, rodada PR-09) | `150857180` | `d7222e1a3d7e9cef9df636e8fcceedea6b54e03c2212df3ae7d97c5e0c8ff759` |

---

## 3. Matriz Completa AC-01 a AC-23 (`VALIDACAO.md` / §14.1)

Legenda da coluna **Modo**:
- **REAL**: exercitado diretamente contra código/binário/banco/FFmpeg/ASR/Flutter real.
- **MOCK**: exercitado com backend determinístico (`MockAsrBackend`, `MockLlmAdapter` ou API fake em widget test).
- **NOT_RUN**: não executado nesta máquina/ciclo.

> **Regra de honestidade (§16):** nenhum critério dependente de `Ollama` real, keystore de produção ou avaliação humana é marcado como `PASS` integral.

| AC | Prio | Comando / Teste exato | Ambiente | Modo | Status | Evidência e Risco residual |
| --- | --- | --- | --- | --- | --- | --- |
| **AC-01** | P0 | `pytest -q tests/unit/test_subtitles_and_upload.py tests/integration/test_e2e_full_journey.py` | Win11 / Python 3.12 / TestClient | **REAL** (preflight, magic bytes, upload, dedup 409, rejeição) | **PASS** | MP3/SRT/VTT aceitos; inválidos/excesso/URL proibida rejeitados sem iniciar worker; duplicata retorna `409 existing_source_id`. Risco baixo: testar também arquivos >100 MB em disco real. |
| **AC-02** | P0 | `pytest -q tests/unit/test_subtitles_and_upload.py tests/integration/test_jobs_recovery.py tests/integration/test_e2e_full_journey.py` | Win11 / Python 3.12 / SQLite | **REAL** (parser SRT/VTT + worker) | **PASS** | Legenda válida define `asr_required=false`, preserva offsets exatos e mantém contador de ASR em `0`. |
| **AC-03** | P0 | Benchmark F0 (`scripts/benchmark_f0.py` → `docs/reports/f0-viabilidade.md`) + `pytest -q tests/integration/test_asr_windowing.py tests/integration/test_e2e_full_journey.py` | Win11 CPU (`Ultra X7 358H`, INT8) | **REAL** (F0 `faster-whisper 1.2.1` SAPI PT/EN) + **MOCK** (CI/E2E) | **PARTIAL** | F0 real: `base` CPU INT8 obteve RTF `0.0318–0.0521`, RSS `342–350 MB`, segmentos monotônicos. Pendente: fala humana real 2–5 min (termos técnicos PT-BR degradaram em `tiny`/`base`) e `faster-whisper` no `.venv` padrão. |
| **AC-04** | P0 | `pytest -q tests/integration/test_asr_windowing.py tests/integration/test_worker_e2e_fixes.py` | Win11 / Python 3.12 | **REAL** (FFmpeg normalização + reconciliação janelada) + **MOCK** (ASR sintético) | **PASS** | Drift de `0 ms` pós-normalização; guarda de sobreposição corrigida nas rodadas r4–r7 da auditoria PR-05. Residual LOW: em segmentos ≤800 ms, overlap de 200 ms atinge 25%. |
| **AC-05** | P0 | `pytest -q tests/integration/test_extraction_and_proof.py tests/integration/test_e2e_full_journey.py` | Win11 / WorkerEngine + SQLite | **REAL** (reuso de transcript/DB) + **MOCK** (`MockLlmAdapter`) | **PARTIAL** | Duas lentes distintas reutilizam a mesma transcrição com **zero** novo ASR comprovado (`len(asr_backend.calls)` inalterado). Pendente: repetir com **Ollama real**. |
| **AC-06** | P0 | `pytest -q tests/integration/test_extraction_and_proof.py tests/unit/test_storage_db.py tests/integration/test_e2e_full_journey.py` | Win11 / SQLite triggers + `proof.py` | **REAL** (validador + triggers SQLite `0002`) + **MOCK** (`MockLlmAdapter`) | **PASS** | IDs inventados, range inválido ou de outra fonte/transcrição são rejeitados tanto em Python quanto por triggers SQLite (`trg_evidence_validate_transcript_*`), sem indexação. |
| **AC-07** | P0 | `pytest -q tests/unit/test_lenses_and_llm.py tests/integration/test_extraction_and_proof.py tests/integration/test_worker_e2e_fixes.py` | Win11 / WorkerEngine | **MOCK** (JSON inválido/falha parcial simulada) | **PASS** | Retry estrutural limitado; 1 lente falhando gera job `partial` preservando transcrição; todas falhando gera `failed`. Pendente validação de aderência JSON com **Ollama real**. |
| **AC-08** | P0 | `pytest -q tests/integration/test_jobs_recovery.py tests/integration/test_worker_e2e_fixes.py` | Win11 / SQLite WAL + lease | **REAL** (SQLite, lease, checkpoint, transação atômica) + **MOCK** (worker crash) | **PASS** | Reinício/expiração de lease retoma checkpoint sem duplicar insights (`prompt_hash` + transação atômica). |
| **AC-09** | P0 | `pytest -q tests/integration/test_jobs_recovery.py tests/integration/test_worker_e2e_fixes.py` | Win11 / WorkerEngine + SSE | **REAL** (cancelamento cooperativo, heartbeat, limpeza temp) | **PASS** | Cancelamento interrompe ASR/LLM cooperativamente, libera lease, preserva dados válidos e limpa temporários. |
| **AC-10** | P0 | `pytest -q tests/integration/test_search_and_deletion.py tests/integration/test_e2e_full_journey.py` | Win11 / SQLite `3.49.1` FTS5 | **REAL** (FTS5 + símbolos + `lexical_fallback`) | **PASS** | Busca lexical com preservação de símbolos (`C++`, etc.) e fallback automático (`search_mode == "lexical_fallback"`) quando vetor está indisponível. |
| **AC-11** | P0 | `pytest -q tests/integration/test_qa_and_export.py tests/integration/test_e2e_full_journey.py` | Win11 / SQLite FTS5 | **REAL** (regras de cobertura/recusa) + **MOCK** (LLM) | **PASS** | Pergunta sem suporte retorna `insufficient_evidence` e `references == []`; pergunta suportada traz referências navegáveis. |
| **AC-12** | P0 | `pytest -q tests/integration/test_qa_and_export.py tests/integration/test_e2e_full_journey.py` | Win11 / API download UTF-8 | **REAL** (MD/JSON/TXT/SRT, sanitizador) | **PASS** | UTF-8, `include_transcript=False` por padrão, zero vazamento de paths do servidor e bloqueio de `javascript:`/`data:`/`< >` em URLs (2519 payloads testados em auditoria PR-06). |
| **AC-13** | P0 | `pytest -q tests/integration/test_search_and_deletion.py tests/integration/test_e2e_full_journey.py` | Win11 / SQLite + BlobStore | **REAL** (exclusão, FTS purge, refcount SHA-256) | **PASS** | Fonte excluída some da busca e de `GET /v1/sources/{id}` (`404`); demais fontes intactas; blob deduplicado só é removido sem associação restante. |
| **AC-14** | P0 | `pytest -q tests/unit/test_ssrf_and_rss.py tests/integration/test_api_base.py tests/integration/test_worker_e2e_fixes.py` | Win11 / Python 3.12 | **REAL** (anti-SSRF, DNS/redirect, XXE, path traversal, rate limit, redação de logs) | **PASS** | Bloqueia IP privado/redirect/XXE, `permission_confirmed=false`, `?token=` em query, `--no-access-log`, prompt injection como dado e segredos em logs. |
| **AC-15** | P0 | `pytest -q tests/unit/test_lenses_and_llm.py tests/integration/test_api_base.py` | Win11 / Python 3.12 | **REAL** (gate de consentimento/revogação) + **MOCK** (adaptador remoto) | **PASS** | Sem credencial/consentimento remoto, conteúdo não sai do dispositivo; revogação e erro observável testados. Envio real a API remota: `NOT_RUN`. |
| **AC-16** | P0 | `pytest -q tests/integration/test_storage_restore.py tests/integration/test_packaging_and_rollback.py tests/integration/test_e2e_full_journey.py` | Win11 / SQLite WAL | **REAL** (`Database.backup()`, restore staging, SHA-256, `integrity_check`, revogação sessões) | **PASS** | Rejeita backup de 0 byte/SHA inválido; revoga sessões pós-restore. Residual MEDIUM (PR-09): `upgrade` sem migração pendente mantém ponteiro antigo. |
| **AC-17** | P0 | `scripts/doctor.ps1 -Json` + `scripts/package_windows.ps1` + `scripts/package_android.ps1 -CheckOnly` + `tests/integration/test_e2e_full_journey.py` | Win11 CPU sem admin / Android debug-smoke | **REAL** (doctor, Windows release exe, APK debug-smoke, API pareamento) | **PARTIAL** | Windows sem admin/CPU e pareamento revogável (uso único, rate limit, revogação `401`) validados. **`NOT_RUN`:** APK `release` assinado com keystore de produção, instalador EXE/MSIX Authenticode e teste E2E em aparelho Android físico sobre Tailscale Serve/TLS. |
| **AC-18** | P0 | `flutter analyze --no-pub` + `flutter test --no-pub` (50 testes em `apps/client/test/`) | Win11 / Flutter `3.47.9` | **MOCK** (API fake + `HttpServer` local nos testes HTTP) | **PARTIAL** | 10 telas implementadas e testadas (estados vazio/erro/acessibilidade/fluxos sem botões inertes). **`NOT_RUN`:** revisão visual humana lado a lado com `fonte/assets/01..10-*.png` em dispositivo real com motor ligado. |
| **AC-19** | P0 | `pytest -q tests/integration/test_qa_and_export.py tests/integration/test_e2e_full_journey.py` | Win11 / API + Worker | **REAL** (feature flags desligadas → `403`) | **PASS** | `POST /v1/integrations/lumen/preview` retorna `403`; ingestão, busca, Q&A e exportação continuam íntegros. |
| **AC-20** | P1 | `scripts/benchmark_f0.py` (`docs/reports/f0-viabilidade.md`) | Win11 CPU (`Ultra X7 358H`) | **REAL** (preliminar sintético 3 mídias) / **NOT_RUN** (corpus humano + LLM real) | **PARTIAL** | RTF `base` `0.0318–0.0521` e RSS `342–350 MB` medidos. Metas da §3 (≥90% apoio semântico, Recall@5 ≥0,80, p95 ≤2 s em 10 mil segmentos, ≥70% ações úteis) aguardam corpus humano/piloto. |
| **AC-21** | P1 | `flutter test --no-pub` (`pr07_*`, `pr08_*`) + sonda auditoria PR-08 (Roboto real 40/40) | Win11 / Flutter `3.47.9` | **REAL** (layout/escala 2.0/Roboto em auditoria) | **PARTIAL** | 360 dp, desktop amplo, alvos ≥48 dp, `TextScaler 2.0` e scroll H6 (40/40 com Roboto) validados. Residual MEDIUM (PR-08): overflow em 360×640 com teclado 280 px e 320×568 escala 1.5; teste H6 no repo não carrega Roboto. |
| **AC-22** | P1 | `pytest -q tests/integration/test_qa_and_export.py` | Win11 / SQLite FTS5 | **REAL** (consulta PT sobre EN) + **MOCK** (LLM) | **PASS** | Evidência preservada no idioma original da fonte (EN). Pendente validação semântica cross-lingual com **Ollama real** no piloto. |
| **AC-23** | P1 | `pytest -q tests/unit/test_lenses_and_llm.py tests/integration/test_extraction_and_proof.py` | Win11 / Python 3.12 | **MOCK** (`BudgetGuard` + provedor remoto simulado) | **PASS** | Aborta chamadas seguintes ao estourar orçamento, preserva resultados anteriores e exibe custo estimado. |

---

## 4. Histórico de Auditorias Independentes (Claude Opus 5.6 High)

Resumo extraído do log local do board da Colmeia (`.t3-swarm/destilador-roadmap/board.jsonl`, ignorado no Git):

| Onda | Rodadas | Principais achados encontrados e corrigidos | Veredito final |
| --- | --- | --- | --- |
| **PR-01..PR-05** | 9 rodadas (`audit-pr05` → `audit-pr05-r2` → `audit-full-pr01-05` → `r2` → `r3` → `r4` → `r5` → `r6` → `r7`) | **PR-05 inicial:** 2 HIGH (lente custom/desabilitada quebrava `extractor.py`; prompt gravado não ia ao LLM) + 10 outros (#1..#12). **r2:** R1 HIGH (job `succeeded` em vez de `partial`), R2–R5 (heartbeat/cancel, `trust_env=False`, escaping, `redact_text`). **Integral:** H1–H7 (ASR/URL/RSS ligados ao worker, `run.ps1` iniciando worker e token, dedup transacional H3, restore 0-byte H4, rate limit pareamento H5, overlap/reconciliação ASR H6, `--no-access-log` H7) + M1..M16 + L1..L8. **r2–r6:** refinamentos cirúrgicos em fusão de insights contraditórios (`M4`), `reuse_transcript=false`, limite URL/RSS e guarda de sobreposição ASR (`drop_count > 0`, razão 0.5/0.25). | **`AUDIT_RESULT: PASS`** (`r7`, `pytest 185 passed`, residual LOW: segmento ≤800 ms) |
| **PR-06** | 4 rodadas (`audit-pr06` → `r2` → `r3` → `r4`) | 2 HIGH (H1/AC-11 Q&A aceitava 1 termo/substring irrelevante; H2/AC-12 export MD mantinha links `javascript:`/`data:` e `< >` em URLs http/https), M1–M5 (DELETE blob Windows, `O que e C++?`, sanitizador `< >`, FTS pós-purge, `sufficient=false`), L1/L3/L6 (controle em `base_url`, limite 500 IDs). Validado contra 2519 payloads e 16 URLs hostis. | **`AUDIT_RESULT: PASS`** (`r4`, `pytest 200 passed`) |
| **PR-07** | 4 rodadas (`audit-pr07` → `r2` → `r3` → `r4`) | 1 CRITICAL (C1: app não enviava token Bearer), 5 HIGH (H1 dados inventados na Biblioteca, H2 filtros lente/idioma/status, H3 paginação `next_cursor`, H4 botão voltar mobile Tela 03, H5 recuperação/retry de job), M1–M3/M6–M8 (preflight `confirm_permission`, banner desktop) e separação de ID do painel vs aviso (`r3`). | **`AUDIT_RESULT: PASS`** (`r4`, `flutter 32 passed` + 5 sondas shell) |
| **PR-08** | 3 rodadas (`audit-pr08` → `r2` → `r3`) | 7 HIGH (H1 `provider_profile` no PATCH, H2/H3 UUID de lente e prefixo idioma, H4 preservação contexto/`PopScope`, H5 `ValueKey` desktop, H6 scroll automático até seg 150/260 validado em 40/40 combinações com Roboto real, H7 invalidação de export após desmarcar transcrição integral) + 2 MEDIUM (`transcript_screen.dart` e vazamento de lente). | **`AUDIT_RESULT: PASS`** (`r3`, `flutter 50 passed`, residuais MEDIUM/LOW documentados) |
| **PR-09** | 2 rodadas (`audit-pr09` → `r2`) | 1 CRITICAL (C1: `upgrade_rollback.ps1` usava `destilador.sqlite` em vez de `destilador.db`), 1 HIGH (H1: `package_android.ps1` rotulava `release` com chave debug), 5 MEDIUM + 4 LOW (ZIP reproduzível, `keytool`/`apksigner`, ADR 0010). **L3 (`tailscale serve --bg 8765`) corrigido nesta PR-10.** | **`AUDIT_RESULT: PASS`** (`r2`, 8 testes de empacotamento/E2E; residual MEDIUM: ponteiro sem migração pendente) |

---

## 5. Checklist de Revisão Humana Obrigatória (`AGENTS.md` / §16)

Itens sensíveis que **exigem aprovação humana explícita** antes de mesclar em `main` ou publicar:

- [ ] **Autenticação e pareamento:** revisar fluxo Bearer + código de uso único (`POST /v1/auth/pairing/code` / `exchange`), rate limit (5/min IP, 20/min global), revogação de sessões (`DELETE /v1/auth/sessions/{id}`) e revogação automática pós-restore.
- [ ] **Workflows CI (`.github/workflows/ci.yml`):** revisar novo job `flutter-client` (`subosito/flutter-action@v2`, `3.47.9`) e `secret-scan`; confirmar execução real em GitHub Actions após push autorizado.
- [ ] **Migrações e restore:** revisar `0001_initial.sql`, `0002_indexes_and_triggers.sql` e `scripts/upgrade_rollback.ps1` (incluindo decisão sobre o residual MEDIUM de `upgrade` sem migrações pendentes).
- [ ] **Chaves e assinatura:** provisionar certificado Authenticode (Windows) e keystore de produção fora do repositório (Android, variáveis `DESTILADOR_ANDROID_KEYSTORE*`), executar `package_android.ps1 -Mode release` com `apksigner verify`.
- [ ] **Saídas externas e exportação:** confirmar política de integrações desligadas por padrão (`403`), sanitização Markdown e política de opt-in remoto (`AC-15`/`AC-23`).
- [ ] **Licenças e marca (`DECISOES.md` F4):** escolher licença do Destilador (`LICENSE` raiz), decidir estratégia de redistribuição do `FFmpeg` (GPLv3 vs LGPL vs sistema, ver [`docs/LICENSES.md`](../LICENSES.md)) e confirmar nome/domínio definitivo.
- [ ] **Autorização explícita de merge/publicação:** autorizar (ou não) `git push`, abertura de PR, merge em `main` e publicação de release.

---

## 6. Plano do Piloto Fechado (§17) e Checklist de Lançamento (§18)

### Pronto nesta entrega (software/engenharia)
- [x] Monorepo, API v1 autenticada, worker persistente com checkpoint/cancelamento, SQLite WAL+FTS5 e blobs SHA-256.
- [x] 6 lentes com validador de prova canônica, triggers de integridade referencial no banco e Q&A com `insufficient_evidence`.
- [x] Exportação MD/TXT/JSON/SRT UTF-8 sanitizada e sem transcrição integral por padrão.
- [x] 10 telas Flutter implementadas, testadas (`50/50`) e auditadas; build Windows Release (`destilador_client.exe`) e APK `debug-smoke` gerados com SHA-256.
- [x] Scripts Windows sem admin (`bootstrap`, `doctor -Json`, `run`, `package_windows`, `upgrade_rollback`) e `package_android`.
- [x] Suíte offline determinística verde (`ruff`, `pytest 211 passed`, OpenAPI, `flutter analyze`, `flutter test 50 passed`, `secret-scan` 0 vazamentos).

### Pendente avaliação humana / piloto fechado (§17)
- [ ] Instalar e medir **Ollama real** (ex.: modelo 3B–8B CPU) com métricas de latência, RAM e taxa de JSON válido.
- [ ] Habilitar `faster-whisper` no ambiente de piloto (incluindo avaliação de `small`/`medium` para termos técnicos em PT-BR).
- [ ] Selecionar **10 conteúdos autorizados** de tecnologia e gestão (não publicar corpus privado), executar **2 lentes por conteúdo** e responder **30 perguntas rotuladas**.
- [ ] Comparar com leitura/consumo convencional (tempo de preparo, erros, itens úteis, custo/hora e tokens).
- [ ] Conduzir **amostra humana independente de 100 conclusões** e validar metas da §3: 100% com prova válida, ≥90% apoio semântico, ≥90% saltos limpos em ±3 s, Recall@5 ≥0,80, p95 ≤2 s até 10 mil segmentos, zero retranscrição válida e ≥70% ações úteis.
- [ ] Realizar **revisão visual humana** das 10 telas contra [`fonte/assets/`](../../fonte/assets/) e **teste E2E físico** Android ↔ Windows via Tailscale Serve (`tailscale serve --bg 8765`).

### Checklist final de lançamento (§18)
- [ ] Aprovar benchmark real (ASR + Ollama) e contratos de evidência.
- [ ] Validar instalação limpa no Windows + Android autenticado com APK `release` assinado.
- [ ] Fechar 100% dos critérios P0 em ambiente real (publicar métricas e limitações reais).
- [ ] Conferir licenças, `THIRD_PARTY_NOTICES.txt`, decisão FFmpeg e arquivo `LICENSE` raiz.
- [x] Backup/restore, cancelamento e recuperação verificados na suíte automatizada.
- [ ] Revisão humana de UI frente às referências e acessibilidade em dispositivo real.
- [x] Exportação MD/JSON com backlinks de evidência verificada na suíte automatizada.
- [x] Integrações opcionais mantidas desligadas por padrão (`403`).
- [ ] Versionar tag final, changelog definitivo, checksums, instruções e publicar **somente com autorização explícita**.

---

## 7. Decisão Recomendada

**Recomendação:** **MANTER COMO CANDIDATO INTERNO (`0.1.0-alpha.1`) — NÃO PUBLICAR NEM INICIAR PR-11+ AINDA.**  
A base técnica e de segurança passou por auditorias rigorosas (Opus 5.6 High) e está com **211/211 testes Python + 50/50 testes Flutter** passando offline. O próximo passo correto, conforme `ROADMAP.md` e §17, é o dono executar a revisão humana da seção 5 e o piloto fechado (Ollama real + `faster-whisper` + 10 conteúdos autorizados / 30 perguntas / amostra de 100 conclusões) para decidir entre **continuar para PR-11+**, **corrigir o núcleo** ou **encerrar**.
