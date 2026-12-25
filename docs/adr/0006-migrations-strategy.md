# ADR 0006 — Estratégia de migrações SQL versionadas puras

- **Status:** Proposta (F0 / PR-01) — **requer revisão humana antes de F1 / PR-02 (§16)**
- **Data:** 2026-12-24
- **Relacionado a:** §4.1, §7, §10, §14 (AC-16), §15, `DECISOES.md`

## Contexto
A especificação (§4.1) permite escolher **uma única abordagem** via ADR: `SQLAlchemy/Alembic` ou **migrações SQL versionadas com testes**. O Destilador usa um único banco SQLite local (com WAL, `foreign_keys=ON`, `FTS5` e potencial `sqlite-vec` opcional) e não precisa trocar de SGBD nem de mapeamento objeto-relacional complexo no MVP.

## Decisão
1. **Adotar migrações SQL versionadas puras** em `packages/storage/migrations/`, sem ORM pesado (SQLAlchemy/Alembic) no MVP.
2. **Convenção de arquivos:**
   - Arquivos numerados sequencialmente em ordem determinística: `0001_initial_schema.sql`, `0002_fts5_indexes.sql`, etc.
   - Migrações já aplicadas são **imutáveis**. Qualquer evolução cria um novo arquivo sequencial.
3. **Tabela de controle `schema_migrations`:**
   - Registra `version` (ex.: `0001`), `filename`, `sha256` do conteúdo do arquivo, `applied_at` (UTC ISO 8601) e `duration_ms`.
   - Na inicialização, o runner verifica se o `sha256` das migrações já aplicadas ainda coincide com o arquivo em disco; divergência bloqueia a inicialização com erro explícito (proteção de integridade).
4. **Execução segura e transacional:**
   - Executa cada migração em transação quando suportado pelo SQLite (`PRAGMA foreign_keys = ON;`).
   - Antes de aplicar migrações pendentes em um banco existente (upgrade), cria backup consistente em staging conforme ADR 0002.
   - Rollback de schema **não** depende de `down.sql` frágil em produção: quando houver risco, o rollback é feito restaurando o backup verificado pré-upgrade (§15).
5. **Testes obrigatórios em CI:**
   - Aplicar do zero em banco limpo e validar `PRAGMA integrity_check;` e `PRAGMA foreign_key_check;`.
   - Testar upgrade a partir da versão anterior com fixture populada.
   - Testar rejeição de checksum adulterado.
   - Testar restore em staging a partir do backup pré-upgrade (AC-16).

## Consequências
- **Positivas:**
  - Controle total e explícito sobre sintaxe SQLite específica (`WAL`, `FTS5`, triggers, índices parciais, `CHECK`, chaves compostas e futuro `sqlite-vec`).
  - Zero abstração ORM desnecessária, startup mais rápido, menos dependências e revisão humana direta em PRs de schema.
  - Checksum SHA-256 impede alteração acidental de migração já lançada.
- **Negativas / Riscos:**
  - Requer disciplina para escrever SQL compatível com SQLite 3.49+ e testar upgrades com dados reais de fixture.
  - Sem gerador automático de diff de schema (como `alembic revision --autogenerate`), mas para um schema pequeno e centrado em evidências isso é preferível por reduzir mudanças acidentais.
