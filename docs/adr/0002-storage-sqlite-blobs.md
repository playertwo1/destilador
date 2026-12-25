# ADR 0002 — Armazenamento local: SQLite WAL + FTS5 + blobs por SHA-256

- **Status:** Proposta (F0 / PR-01) — **requer revisão humana antes de F1 / PR-02 (§16)**
- **Data:** 2026-12-24
- **Relacionado a:** §4.1, §4.3, §7, §9, §10, §14 (AC-10, AC-13, AC-16), `DECISOES.md`

## Contexto
O Destilador é uma aplicação local-first, de usuário único por instalação Windows, que gerencia metadados, transcrições, segmentos temporais, insights, evidências, fila de jobs, sessões de Q&A e mídias potencialmente grandes (limite inicial: 180 min / 2 GiB por upload). A especificação (§4.1) exclui Redis, bancos vetoriais servidor e Brokers externos no MVP.

Ambiente local verificado:
- **Python:** 3.12.10
- **SQLite:** 3.49.1 com **FTS5 habilitado**

## Decisão
1. **Banco relacional único em SQLite** localizado em `%LOCALAPPDATA%\Destilador\data\` (com permissões do usuário), configurado em toda conexão com:
   - `PRAGMA journal_mode = WAL;` (leituras concorrentes da API enquanto o worker escreve).
   - `PRAGMA foreign_keys = ON;` (integridade referencial obrigatória).
   - `PRAGMA busy_timeout = 5000;` (ou valor ajustado após ensaio de contenção).
   - `PRAGMA synchronous = NORMAL;` (equilíbrio durabilidade/desempenho sob WAL).
2. **Busca lexical nativa com FTS5** como motor de busca primário no MVP (AC-10):
   - Indexa título da fonte, texto de segmentos e insights com `status = 'valid'`.
   - Nunca indexa conteúdo excluído (soft delete) ou rejeitado.
   - Atualização transacional ou rebuild idempotente.
   - `sqlite-vec` permanece **opcional e protegido por feature flag** (desligado por padrão; só ativado na F2 se melhorar o corpus rotulado sem comprometer latência e fallback FTS5).
3. **Blobs fora do SQLite, endereçados por SHA-256:**
   - Arquivos de mídia, legendas originais e artefatos derivados ficam em diretório de blobs (`%LOCALAPPDATA%\Destilador\data\blobs\<aa>\<sha256>`), referenciados na tabela `media_assets` por `safe_relative_path`, `sha256`, `mime`, `bytes` e `retained`.
   - Nenhum caminho absoluto vindo de fonte externa é aceito ou exposto pela API.
   - Deduplicação segura por hash com **associação explícita / refcount lógico**: a exclusão de uma fonte aplica soft delete imediato e só remove o arquivo físico do disco quando nenhuma outra fonte/associação ativa referenciar aquele `sha256` (AC-13).
4. **Proibição de segredos no banco:**
   - Chaves de API, tokens de sessão/pareamento completos e credenciais **nunca** são gravados no SQLite.
5. **Backup e restauração consistentes (AC-16):**
   - Backups usam snapshot consistente (SQLite backup API / `VACUUM INTO`) + cópia/manifesto SHA-256 dos blobs selecionados, sem incluir chaves.
   - Restauração sempre ocorre em diretório de staging, validando `PRAGMA integrity_check;` e checksums antes de substituir o diretório ativo.

## Consequências
- **Positivas:**
  - Zero serviços externos, backup simples em disco local e portabilidade total no Windows.
  - WAL reduz bloqueios entre API FastAPI (leitura/UI) e worker dedicado (escrita).
  - Deduplicação por SHA-256 evita cópias duplicadas de arquivos grandes e garante integridade na ingestão/restore.
- **Negativas / Riscos:**
  - SQLite tem apenas um escritor por vez; exige transações curtas no worker e `busy_timeout` adequado.
  - Exclusão segura exige testes rigorosos de concorrência entre soft delete, limpeza física e referências compartilhadas (AC-13).
  - Limpeza de backups antigos e retenção de disco dependem da política a fechar em F1 (`DECISOES.md`).
