# Inventário de Referências Técnicas — §12 (F0 / PR-01)

**Data da verificação:** 2026-12-24  
**Hardware local de referência (Windows, CPU-only para CUDA):**
- **CPU:** Intel Core Ultra X7 358H (16 cores / 16 threads)
- **RAM:** 31,4 GB
- **GPU:** Intel Arc B390 (sem suporte NVIDIA CUDA)

**Ambiente local verificado:**
- **Python:** `3.12.10`
- **SQLite:** `3.49.1` (com extensão **FTS5 habilitada** — verificado via `CREATE VIRTUAL TABLE t USING fts5(x)`)
- **FFmpeg:** `9.0.1-full_build-www.gyan.dev` (compilado com `--enable-gpl --enable-version3`)
- **Flutter:** `3.47.9` (Dart `3.13.7`, revisão `c197ca5199`, em `C:\Users\notefael\tools\flutter\bin`)

> **Legenda de verificação:**
> - **Online (`gh api`):** metadados coletados em 2026-12-24 via GitHub REST API (`repos/<owner>/<repo>` e `/releases/latest`).
> - **Local:** versão e capacidade verificadas diretamente nesta máquina Windows.
> - **Nota jurídica:** este inventário é registro de engenharia, não parecer jurídico. Antes de distribuição pública ou comercial (F4), revisar licenças completas, termos de modelos/pesos e obrigações de redistribuição.

---

## Tabela-resumo de decisões

| # | Projeto | Release / Versão | Licença (SPDX) | Origem da verificação | Decisão |
|---|---|---|---|---|---|
| 1 | `faster-whisper` | `v1.2.1` | MIT | Online (`gh api`) | **ADOTAR** |
| 2 | `WhisperX` | `v3.8.6` | BSD-2-Clause | Online (`gh api`) | **REJEITAR / ADIAR PÓS-MVP** |
| 3 | `whisper.cpp` | `v1.9.6` | MIT | Online (`gh api`) | **REJEITAR / ADIAR PÓS-MVP** (plano B de ASR) |
| 4 | `yt-dlp` | `2026.12.12` | Unlicense | Online (`gh api`) | **ADOTAR OPCIONAL (feature flag)** |
| 5 | `FFmpeg` | `9.0.1` (local gyan.dev) | LGPL-2.1+ / **GPL-3.0** (conforme flags) | Local + Online (`gh api` = `NOASSERTION`) | **ADOTAR** (com alerta de distribuição) |
| 6 | `Fabric` | `v1.4.638` | MIT | Online (`gh api`) | **REFERÊNCIA APENAS** |
| 7 | `Open Notebook` | `v1.16.0` | MIT | Online (`gh api`) | **REFERÊNCIA APENAS** |
| 8 | `Khoj` | `2.0.0` | **AGPL-3.0** | Online (`gh api`) | **REFERÊNCIA APENAS** |
| 9 | `sqlite-vec` | `v0.1.9` (pré-v1) | Apache-2.0 | Online (`gh api`) | **ADOTAR OPCIONAL (feature flag)** |
| 10 | `Ollama` | `v0.40.26` | MIT | Online (`gh api`) | **ADOTAR** |
| 11 | `FastAPI` | `0.168.4` | MIT | Online (`gh api`) | **ADOTAR** |
| 12 | `Flutter` | `3.47.9` (local) | BSD-3-Clause | Local + Online (`gh api`) | **ADOTAR** |
| 13 | `sentence-transformers` | `v6.3.0` | Apache-2.0 | Online (`gh api`) | **ADOTAR OPCIONAL (feature flag)** |
| 14 | `FastAPI docs` / `SQLite FTS5` | SQLite `3.49.1` (FTS5 OK) | Docs / Public Domain | Local + Oficial | **ADOTAR** |

---

## Detalhamento por referência

### 1. faster-whisper
- **URL oficial:** https://github.com/SYSTRAN/faster-whisper
- **Versão / release verificada:** `v1.2.1` (online `gh api`; último push `2026-12-21`).
- **Licença e compatibilidade:** `MIT` — permissiva, compatível com uso local e distribuição fechada ou aberta. (Atenção separada à licença/origem dos pesos de modelos Whisper baixados pelo usuário.)
- **Requisitos e compatibilidade Windows CPU:** Executa via CTranslate2 em CPU com quantização **INT8** (`compute_type="int8"`), sem exigir CUDA. Compatível com Python 3.12 no Windows e bem dimensionado para Intel Core Ultra X7 358H (16 cores) + 31,4 GB RAM.
- **Riscos principais:** Precisão de PT-BR, RTF em áudio longo (120–180 min) e reconciliação de fronteiras ainda precisam ser medidos no benchmark F0. Não fornece alinhamento por palavra garantido sem pós-processamento adicional.
- **Decisão:** **ADOTAR** — motor de ASR padrão do MVP (ver [ADR 0001](../adr/0001-asr-engine.md)), sempre atrás da prioridade de legendas existentes.

### 2. WhisperX
- **URL oficial:** https://github.com/m-bain/whisperX
- **Versão / release verificada:** `v3.8.6` (online `gh api`; último push `2026-12-24`).
- **Licença e compatibilidade:** `BSD-2-Clause` no código; porém puxa dependências e modelos de diarização/alinhamento (ex.: `pyannote`) com termos e tokens próprios.
- **Requisitos e compatibilidade Windows CPU:** Pesado em dependências (PyTorch + pipelines de alinhamento/diarização). Em CPU pura tende a aumentar muito tempo de instalação, tamanho de pacote e consumo de RAM/latência.
- **Riscos principais:** Complexidade de empacotamento no Windows, licença/termos de modelos externos e diarização fora do escopo do MVP (§2).
- **Decisão:** **REJEITAR / ADIAR PÓS-MVP** — candidato apenas para PR-11+ se alinhamento por palavra ou diarização virarem requisito validado.

### 3. whisper.cpp
- **URL oficial:** https://github.com/ggml-org/whisper.cpp
- **Versão / release verificada:** `v1.9.6` (online `gh api`; último push `2026-12-11`).
- **Licença e compatibilidade:** `MIT` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** Excelente opção nativa C/C++ para CPU (e potencial aceleração futura via Vulkan/OpenVINO em Intel Arc, fora do escopo F0). Exige empacotamento de binário separado ou bindings Python.
- **Riscos principais:** Manter dois motores ASR em paralelo no MVP aumenta manutenção e área de bugs sem benefício comprovado antes do benchmark.
- **Decisão:** **REJEITAR / ADIAR PÓS-MVP** — mantido como plano B caso `faster-whisper` falhe nos critérios de RTF, RAM ou estabilidade no benchmark F0.

### 4. yt-dlp
- **URL oficial:** https://github.com/yt-dlp/yt-dlp
- **Versão / release verificada:** `2026.12.12` (online `gh api`; último push `2026-12-22`).
- **Licença e compatibilidade:** `Unlicense` (domínio público / permissiva).
- **Requisitos e compatibilidade Windows CPU:** CLI/biblioteca Python pura, roda perfeitamente em Windows/Python 3.12 CPU.
- **Riscos principais:** Fragilidade de extractors diante de mudanças em sites de terceiros; risco legal/ToS se usado fora de fontes autorizadas. **Proibido** contornar DRM, autenticação ou paywall (§2, §10).
- **Decisão:** **ADOTAR OPCIONAL (feature flag)** — encapsular em adaptador estrito com allowlist de fontes permitidas, confirmação de direito de uso pelo usuário e fallback claro para upload de arquivo/legenda autorizados.

### 5. FFmpeg
- **URL oficial:** https://github.com/FFmpeg/FFmpeg
- **Versão / release verificada:** `9.0.1-full_build-www.gyan.dev` (**local**); no GitHub não usa GitHub Releases (`NOASSERTION` online `gh api`; último push `2026-12-25`).
- **Licença e compatibilidade:** Núcleo é **LGPL-2.1+**, mas builds com `--enable-gpl --enable-version3` (como o `full_build` local da gyan.dev) são **GPLv3**.
  - **Alerta de distribuição:** no uso local pessoal funciona normalmente, mas antes de **empacotar/redistribuir** o instalador Windows (F4 / PR-09), decidir entre usar build LGPL sem flags GPL, invocar FFmpeg do sistema ou cumprir integralmente obrigações GPLv3 (fornecer fonte/avisos).
- **Requisitos e compatibilidade Windows CPU:** Binário nativo Windows, muito rápido para inspeção (`ffprobe`) e normalização de áudio (mono 16 kHz) em CPU.
- **Riscos principais:** Risco de licença na redistribuição; necessidade de invocar via subprocesso sem shell (`shell=False`), com timeout, limites e cancelamento limpo.
- **Decisão:** **ADOTAR** — obrigatório para inspeção (`ffprobe`) e normalização de áudio (§5.2), com revisão de licença de distribuição antes de F4.

### 6. Fabric
- **URL oficial:** https://github.com/danielmiessler/fabric
- **Versão / release verificada:** `v1.4.638` (online `gh api`; último push `2026-12-24`).
- **Licença e compatibilidade:** `MIT` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** CLI em Go; não será embutido como dependência.
- **Riscos principais:** Prompts genéricos da coleção não garantem contrato de prova temporal (`evidence_ids` canônicos) nem resistência a prompt injection exigida em §5.3.
- **Decisão:** **REFERÊNCIA APENAS** — aproveitar apenas ideias estruturais de extração por padrões; não copiar a coleção inteira nem depender do binário.

### 7. Open Notebook
- **URL oficial:** https://github.com/lfnovo/open-notebook
- **Versão / release verificada:** `v1.16.0` (online `gh api`; último push `2026-12-22`).
- **Licença e compatibilidade:** `MIT` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** Não será instalado nem integrado como dependência.
- **Riscos principais:** Incorporar arquitetura ou UI inteira violaria o escopo mínimo e a identidade do Destilador (§12).
- **Decisão:** **REFERÊNCIA APENAS** — inspiração conceitual de organização de fontes e transformações.

### 8. Khoj
- **URL oficial:** https://github.com/khoj-ai/khoj
- **Versão / release verificada:** `2.0.0` (online `gh api`; último push `2026-12-20`).
- **Licença e compatibilidade:** **`AGPL-3.0`** — copyleft forte (incompatível com incorporação direta sem cumprir obrigações AGPL para o produto inteiro).
- **Requisitos e compatibilidade Windows CPU:** Não será instalado nem acoplado ao projeto.
- **Riscos principais:** Contaminação de licença AGPL-3.0 caso código fosse copiado; acoplamento desnecessário a serviço externo.
- **Decisão:** **REFERÊNCIA APENAS** — estudo conceitual de busca e Q&A sobre base de conhecimento pessoal. **Zero cópia de código.**

### 9. sqlite-vec
- **URL oficial:** https://github.com/asg017/sqlite-vec
- **Versão / release verificada:** `v0.1.9` (online `gh api`; último push `2026-05-18`).
- **Licença e compatibilidade:** `Apache-2.0` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** Extensão SQLite embutida em C, sem servidor vetorial. Deve ser validada na combinação exata Python 3.12 + SQLite 3.49.1 no Windows.
- **Riscos principais:** Projeto ainda **pré-v1** (risco de breaking changes); último push há ~7 meses. Não pode ser requisito obrigatório do MVP.
- **Decisão:** **ADOTAR OPCIONAL (feature flag)** — desligado por padrão; fallback FTS5 sempre garantido (AC-10). Só ativar em F2 se demonstrar ganho real de Recall@5 no corpus rotulado sem degradar latência.

### 10. Ollama
- **URL oficial:** https://github.com/ollama/ollama
- **Versão / release verificada:** `v0.40.26` (online `gh api`; último push `2026-12-25`).
- **Licença e compatibilidade:** `MIT` — permissiva. (Atenção separada à licença de cada modelo/peso baixado pelo usuário no Ollama.)
- **Requisitos e compatibilidade Windows CPU:** Roda nativamente no Windows e suporta execução em CPU com 31,4 GB RAM (modelos 3B–8B quantizados). Não exige CUDA; aceleração em Intel Arc é bônus opcional não assumido no F0.
- **Riscos principais:** Aderência variável a JSON Schema estrito, limite de janela de contexto e latência em CPU dependendo do modelo escolhido.
- **Decisão:** **ADOTAR** — provedor LLM local padrão (ver [ADR 0005](../adr/0005-llm-adapters-privacy.md)), sempre com fallback de mock determinístico para CI e provedores remotos apenas opt-in.

### 11. FastAPI
- **URL oficial:** https://github.com/fastapi/fastapi
- **Versão / release verificada:** `0.168.4` (online `gh api`; último push `2026-12-24`).
- **Licença e compatibilidade:** `MIT` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** Framework Python leve com Pydantic v2 e geração automática de OpenAPI para API v1 (`/v1/*`). Compatível com Python 3.12.10 no Windows.
- **Riscos principais:** Fixar versões compatíveis (`fastapi`, `pydantic`, `uvicorn`) em lockfile para evitar regressões; não executar trabalho pesado síncrono dentro das rotas.
- **Decisão:** **ADOTAR** — camada de API HTTP/SSE em loopback `127.0.0.1:8765` (ver [ADR 0004](../adr/0004-local-auth-pairing.md)).

### 12. Flutter
- **URL oficial:** https://github.com/flutter/flutter
- **Versão / release verificada:** **`3.47.9`** / Dart `3.13.7` (**local** em `C:\Users\notefael\tools\flutter\bin`, revisão `c197ca5199`, 2026-10-29). Nota: a API `releases/latest` do GitHub retorna uma tag pré-release antiga (`3.19.0-0.1.pre`) porque o Flutter distribui versões estáveis via canais/tags git; usar **somente** a instalação local fixada conforme `AGENTS.md`.
- **Licença e compatibilidade:** `BSD-3-Clause` — permissiva.
- **Requisitos e compatibilidade Windows CPU:** Suporta build desktop Windows e cliente Android a partir do mesmo código. Não alterar nem instalar outro SDK neste ambiente (`AGENTS.md`).
- **Riscos principais:** Acessibilidade (teclado/foco/escala 200%/360 dp), tamanho do build Windows e pareamento TLS seguro no Android precisam de validação em F3/F4.
- **Decisão:** **ADOTAR** — cliente compartilhado Windows e Android (sem ASR no Android).

### 13. sentence-transformers
- **URL oficial:** https://github.com/UKPLab/sentence-transformers
- **Versão / release verificada:** `v6.3.0` (online `gh api`; último push `2026-12-24`).
- **Licença e compatibilidade:** `Apache-2.0` — permissiva. (Verificar licença individual de cada modelo/peso multilíngue PT/EN antes de baixar.)
- **Requisitos e compatibilidade Windows CPU:** Pode rodar em CPU, mas traz PyTorch/transformers como dependência pesada.
- **Riscos principais:** Aumento expressivo no tamanho do ambiente Python e tempo de cold start/RAM em CPU. Só se justifica se busca híbrida superar FTS5 no corpus rotulado.
- **Decisão:** **ADOTAR OPCIONAL (feature flag)** — desligado por padrão até o gate de avaliação de F2 (`DECISOES.md`).

### 14. Documentação oficial: FastAPI docs & SQLite FTS5
- **URLs oficiais:**
  - FastAPI docs: https://fastapi.tiangolo.com/
  - SQLite FTS5: https://www.sqlite.org/fts5.html
- **Versão / capacidade verificada:** SQLite **`3.49.1` com FTS5 habilitado** (**local** via Python `3.12.10`).
- **Licença e compatibilidade:** SQLite é domínio público (Public Domain).
- **Requisitos e compatibilidade Windows CPU:** Embutido no Python 3.12 padrão, zero dependência externa, baixa latência e consumo mínimo de memória.
- **Riscos principais:** Validar sintaxe de tokenização para PT-BR (acentos) e preservação de símbolos de código (§9) com testes automatizados em F2.
- **Decisão:** **ADOTAR** — motor primário de busca lexical do MVP (ver [ADR 0002](../adr/0002-storage-sqlite-blobs.md)) e referência normativa de contratos da API.
