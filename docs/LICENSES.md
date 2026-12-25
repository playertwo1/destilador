# Inventário de Licenças e Obrigações de Redistribuição — Destilador

**Versão de referência:** `0.1.0-alpha.1` (`feat/pr-10-decisao`)  
**Data da auditoria:** 2026-12-25  
**Nota:** Este documento é um inventário técnico de engenharia (baseado nos metadados instalados em `.venv`, `pyproject.toml`, `apps/client/pubspec.yaml`, `apps/client/pubspec.lock` e [`docs/research/referencias-s12.md`](research/referencias-s12.md)), **não** constitui parecer jurídico formal. Antes de distribuição pública ou comercial, recomenda-se revisão jurídica dedicada.

---

## 1. Decisão pendente — Licença do próprio projeto Destilador (`DECISOES.md` F4)

- **Status atual:** **PENDENTE DECISÃO DO DONO** (não há arquivo `LICENSE` na raiz do repositório).
- Conforme [`DECISOES.md`](../DECISOES.md) (linha `F4 produto`), estão em aberto para decisão explícita antes de publicação externa:
  1. Licença escolhida para o código-fonte do Destilador (ex.: MIT, Apache-2.0 ou proprietária).
  2. Nome definitivo do produto ("Destilador" é provisório), marca e domínio.
  3. Estratégia de distribuição de codecs/binários (`FFmpeg` LGPL vs sistema vs GPLv3) e pesos de modelos ASR/LLM.
  4. Assinatura de código Windows (Authenticode) e Android (keystore de produção fora do repositório).

---

## 2. Dependências Python (`pyproject.toml` e ambiente `.venv` verificado)

### 2.1 Dependências diretas de runtime (`[project.dependencies]`)

| Pacote | Faixa (`pyproject.toml`) | Versão instalada (`.venv`) | Licença (SPDX) | Redistribuição |
| --- | --- | --- | --- | --- |
| `fastapi` | `>=0.115.0` | `0.168.4` | MIT | Permissiva — manter aviso de copyright e licença |
| `uvicorn[standard]` | `>=0.30.0` | `0.58.0` | BSD-3-Clause | Permissiva — manter aviso de copyright/cláusula de não-endosso |
| `pydantic` | `>=2.0` | `2.14.4` | MIT | Permissiva — manter aviso de copyright |
| `python-multipart` | `>=0.0.9` | `0.0.37` | Apache-2.0 | Permissiva — manter `LICENSE` e eventual `NOTICE` |
| `httpx` | `>=0.27.0` | `0.29.0` | BSD-3-Clause | Permissiva — manter aviso de copyright |

### 2.2 Dependências opcionais e de desenvolvimento

| Grupo | Pacote | Faixa (`pyproject.toml`) | Versão instalada | Licença (SPDX) | Observação |
| --- | --- | --- | --- | --- | --- |
| `asr` (opcional) | `faster-whisper` | `>=1.1.0` | `1.2.1` (medido em F0; não instalado no `.venv` padrão) | MIT | Pesos Whisper baixados separadamente têm termos próprios |
| `dev` | `pytest` | `>=8.0` | `9.2.0` | MIT | Apenas desenvolvimento/CI (não redistribuir no runtime) |
| `dev` | `ruff` | `>=0.6.0` | `0.17.8` | MIT | Apenas desenvolvimento/CI (não redistribuir no runtime) |

### 2.3 Dependências transitivas verificadas em `.venv` (`importlib.metadata`)

| Pacote | Versão | Licença (SPDX / metadado) | Atenção especial |
| --- | --- | --- | --- |
| `annotated-doc` | `0.0.7` | MIT | — |
| `annotated-types` | `0.8.0` | MIT | — |
| `anyio` | `4.16.0` | MIT | — |
| **`certifi`** | `2026.11.20` | **MPL-2.0** | Copyleft fraco por arquivo: se modificar arquivos do `certifi`, disponibilizar o fonte modificado; se redistribuir bundle sem alteração, incluir aviso MPL-2.0 e link/referência ao código-fonte |
| `click` | `8.5.1` | BSD-3-Clause | — |
| `colorama` | `0.4.6` | BSD License | — |
| `h11` | `0.16.0` | MIT | — |
| `httpcore` | `1.0.9` | BSD-3-Clause | — |
| `httptools` | `0.9.0` | MIT | — |
| `idna` | `3.22` | BSD-3-Clause | — |
| `iniconfig` | `2.3.1` | MIT | Somente `dev` (via `pytest`) |
| `opentelemetry-api` | `1.46.2` | Apache-2.0 | — |
| `packaging` | `26.4` | Apache-2.0 OR BSD-2-Clause | Escolher qualquer uma na redistribuição |
| `pluggy` | `1.7.0` | MIT | Somente `dev` (via `pytest`) |
| `pydantic_core` | `2.50.5` | MIT | — |
| `Pygments` | `2.21.1` | BSD-2-Clause | Somente `dev` (via `pytest`) |
| `python-dotenv` | `1.2.4` | BSD-3-Clause | Via `uvicorn[standard]` |
| `PyYAML` | `6.0.5` | MIT | Via `uvicorn[standard]` |
| `starlette` | `1.11.2` | BSD-3-Clause | — |
| `typing-inspection` | `0.4.5` | MIT | — |
| `typing_extensions` | `4.16.0` | PSF-2.0 | Permissiva — manter aviso PSF-2.0 |
| `uvloop` | (não instalado no Windows) | MIT / Apache-2.0 | Dependência de `uvicorn[standard]` fora do Windows (Linux/macOS) |
| `watchfiles` | `1.3.0` | MIT | Via `uvicorn[standard]` |
| `websockets` | `17.4` | BSD-3-Clause | Via `uvicorn[standard]` |

> **Nota de F0:** ao habilitar `faster-whisper` (`-WithAsr`), verificar também as licenças das dependências transitivas trazidas por ele (ex.: `ctranslate2`, `onnxruntime`, `huggingface-hub`, `tokenizers`, `av`/PyAV). No ambiente F0 também foi identificado `TypeError` entre `faster-whisper 1.2.1` e `PyAV` recente (contornado por decodificação WAV via stdlib `wave` + `numpy`).

---

## 3. Dependências Flutter / Dart (`apps/client/pubspec.yaml` e `pubspec.lock`)

O cliente Flutter tem superfície de dependências extremamente enxuta (`publish_to: 'none'`).

| Pacote | Tipo | Versão (`pubspec.lock`) | Licença (SPDX) | Redistribuição |
| --- | --- | --- | --- | --- |
| `flutter` (SDK) | Direct main | `3.47.9` (Dart `3.13.7`) | BSD-3-Clause | Permissiva — preservar `NOTICE`/licenças geradas pelo SDK (`LicenseRegistry`) |
| `cupertino_icons` | Direct main | `1.0.9` | MIT | Permissiva — preservar aviso MIT e copyright dos ícones |
| `flutter_test` (SDK) | Direct dev | SDK | BSD-3-Clause | Apenas testes/CI |
| `flutter_lints` | Direct dev | `6.0.0` | BSD-3-Clause | Apenas lint/CI |
| `lints` | Transitive (dev) | `6.1.0` | BSD-3-Clause | Apenas lint/CI |
| `material_color_utilities` | Transitive | `0.13.0` | Apache-2.0 | Permissiva — incluir `LICENSE`/`NOTICE` no `LicenseRegistry` |
| Demais transitivos de runtime (`async`, `characters`, `collection`, `meta`, `path`, `vector_math`) | Transitive | Ver `pubspec.lock` | BSD-3-Clause | Permissiva — preservados automaticamente via `flutter build` / `showLicensePage` |
| Demais transitivos de teste/ferramenta (`boolean_selector`, `clock`, `fake_async`, `leak_tracker*`, `matcher`, `source_span`, `stack_trace`, `stream_channel`, `string_scanner`, `term_glyph`, `test_api`, `vm_service`) | Transitive | Ver `pubspec.lock` | BSD-3-Clause | Apenas testes/dev (não entram no binário final de release) |

---

## 4. Ferramentas de Sistema e Referências Técnicas (§12)

| Ferramenta / Projeto | Versão verificada | Licença (SPDX) | Uso no Destilador | Alerta / Obrigações de Redistribuição |
| --- | --- | --- | --- | --- |
| **FFmpeg / ffprobe** | `9.0.1-full_build-www.gyan.dev` (local) | **LGPL-2.1+ ou GPL-3.0** (conforme flags de compilação) | Obrigatório via subprocesso (`shell=False`) para inspeção e normalização de áudio | **ALERTA GPLv3 vs LGPL:** o build local `gyan.dev full_build` foi compilado com `--enable-gpl --enable-version3` (**GPLv3**). Não há problema no uso local pessoal, mas **NÃO redistribua este binário dentro de instalador comercial/fechado** sem cumprir integralmente a GPLv3 (fornecer código-fonte correspondente, scripts de build e avisos). Alternativas para distribuição: (a) não embutir FFmpeg e usar instalação do sistema do usuário, (b) usar build estritamente LGPL sem flags `--enable-gpl`/`--enable-version3` (verificando codecs habilitados), ou (c) distribuir em conformidade total com GPLv3. |
| **SQLite (+ FTS5)** | `3.49.1` (embutido no Python 3.12) | **Public Domain** (Domínio Público) | Banco local principal, WAL, FTS5, fila e auditoria | Sem obrigações de copyleft ou atribuição obrigatória |
| **faster-whisper** | `v1.2.1` | **MIT** | Motor ASR local opcional (CPU INT8) | Permissiva no código. **Pesos dos modelos Whisper** baixados pelo usuário seguem licença/termos próprios da OpenAI/CTranslate2/repositório de origem |
| **Ollama** | `v0.40.26` (não instalado localmente) | **MIT** | Provedor LLM local padrão | Permissiva no código. **Pesos dos modelos LLM** (Llama, Qwen, Mistral, etc.) baixados pelo usuário possuem licenças individuais variadas — nunca redistribuir pesos sem revisão específica |
| **FastAPI** | `0.168.4` | **MIT** | Camada de API HTTP/SSE em loopback `127.0.0.1:8765` | Permissiva — manter aviso MIT |
| **Flutter** | `3.47.9` (local fixado) | **BSD-3-Clause** | Cliente Windows desktop e Android | Permissiva — incluir avisos BSD-3-Clause (incluindo fontes/ícones embutidos) |
| `yt-dlp` | `2026.12.12` (opcional) | Unlicense | Adaptador opcional sob feature flag | Domínio público; respeitar estritamente proibições de DRM/paywall/auth (§2, §10) |
| `sqlite-vec` | `v0.1.9` (opcional) | Apache-2.0 | Busca vetorial opcional (feature flag; desligada) | Permissiva; manter `NOTICE` se habilitada/empacotada |
| `sentence-transformers` | `v6.3.0` (opcional) | Apache-2.0 | Embeddings locais opcionais (desligado) | Permissiva; verificar licenças de pesos multilíngues separadamente |
| `WhisperX` | `v3.8.6` | BSD-2-Clause | **Adiado pós-MVP** | Modelos de alinhamento/diarização (ex.: `pyannote`) exigem termos e tokens próprios |
| `whisper.cpp` | `v1.9.6` | MIT | **Adiado (plano B de ASR)** | Permissiva |
| `Fabric` | `v1.4.638` | MIT | **Referência apenas** (zero código embutido) | — |
| `Open Notebook` | `v1.16.0` | MIT | **Referência apenas** (zero código embutido) | — |
| **`Khoj`** | `2.0.0` | **`AGPL-3.0`** | **Referência conceitual apenas** | **Copyleft forte — ZERO código copiado ou incorporado** |

---

## 5. Checklist de obrigações antes de redistribuição pública

- [ ] Definir e adicionar arquivo `LICENSE` do próprio projeto Destilador (`DECISOES.md` F4).
- [ ] Gerar arquivo `THIRD_PARTY_NOTICES.txt` consolidando avisos MIT / BSD-3-Clause / Apache-2.0 / PSF-2.0 / MPL-2.0 (`certifi`).
- [ ] Resolver estratégia do **FFmpeg** (não embutir `full_build` GPLv3 sem oferta de fonte GPLv3; preferir detecção no sistema ou build LGPL auditado).
- [ ] Confirmar que **nenhum peso de modelo** (Whisper, LLM, embeddings) é embutido ou redistribuído sem verificação individual da licença do modelo.
- [ ] Confirmar que **nenhum código do Khoj (`AGPL-3.0`)** foi copiado para o repositório.
- [ ] Expor tela/seção de licenças de terceiros no cliente Flutter (`showLicensePage` ou equivalente) antes da publicação geral.
