# ADRs — Decisões de Arquitetura do Destilador

Índice das Architecture Decision Records (ADRs) registradas na fase **F0 / PR-01 (Viabilidade)**, em conformidade com [DESTILADOR_ESPECIFICACAO_TECNICA.md](../../fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md) (§§4, 7, 8, 10, 12, 13 e 16) e [DECISOES.md](../../DECISOES.md).

> **Convenção de status:**
> - **Proposta:** registrada em F0 para revisão técnica; sujeita a confirmação pelos gates de benchmark/evidência.
> - **Aceita:** confirmada após evidência de ensaio e revisão humana (quando exigida por §16).
> - **Substituída / Adiada:** mantida para rastreabilidade histórica.

## Índice

| ID | Título | Status | Fase / Gate | Revisão humana (§16) |
|---|---|---|---|---|
| [0001](0001-asr-engine.md) | Motor de ASR padrão (`faster-whisper` CPU INT8) e prioridade de legendas | Proposta | F0 / PR-01 → F1 / PR-04 | Não (benchmark técnico) |
| [0002](0002-storage-sqlite-blobs.md) | Armazenamento local: SQLite WAL + FTS5 + blobs por SHA-256 | Proposta | F0 / PR-01 → F1 / PR-02 | Sim (modelo de dados / retenção) |
| [0003](0003-job-queue-worker.md) | Fila persistente em SQLite e processo worker dedicado | Proposta | F0 / PR-01 → F1 / PR-03 | Não |
| [0004](0004-local-auth-pairing.md) | Autenticação local em loopback e pareamento Android | Proposta | F0 / PR-01 → F1 / PR-02 & F4 / PR-09 | **Sim (auth, chaves e acesso remoto)** |
| [0005](0005-llm-adapters-privacy.md) | Adaptadores LLM local-first, privacidade e prova temporal canônica | Proposta | F0 / PR-01 → F2 / PR-05 | **Sim (saídas externas / consentimento)** |
| [0006](0006-migrations-strategy.md) | Estratégia de migrações SQL versionadas puras | Proposta | F0 / PR-01 → F1 / PR-02 | **Sim (migrações de banco)** |

## Referências cruzadas
- Inventário técnico e de licenças (§12): [docs/research/referencias-s12.md](../research/referencias-s12.md)
- Especificação integral: [fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md](../../fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md)
- Compromissos e decisões abertas: [DECISOES.md](../../DECISOES.md)

## Critérios para alteração
1. Nenhuma ADR aceita é alterada silenciosamente: crie uma nova ADR que marque a anterior como `Substituída por XXXX`.
2. Mudanças em ADRs marcadas com revisão humana (`0002`, `0004`, `0005`, `0006`) exigem aprovação explícita antes de mesclar código afetado.
3. Nenhuma ADR contém segredos, credenciais, caminhos privados de clientes ou dados reais do piloto.
