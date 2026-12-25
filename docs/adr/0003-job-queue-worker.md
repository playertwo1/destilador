# ADR 0003 — Fila persistente em SQLite e processo worker dedicado

- **Status:** Proposta (F0 / PR-01)
- **Data:** 2026-12-24
- **Relacionado a:** §4.1, §5.4, §7, §8, §14 (AC-07, AC-08, AC-09), `DECISOES.md`

## Contexto
Tarefas de ingestão, normalização com FFmpeg, ASR em CPU e extração com LLM podem levar minutos ou horas (mídia de até 180 min). Executar esse trabalho dentro do processo HTTP da API travaria requisições, perderia progresso em reinícios e dificultaria cancelamento. A especificação (§4.1) exclui Redis, Celery ou brokers externos no MVP.

## Decisão
1. **Fila persistente na tabela `jobs` do SQLite** (ADR 0002), evitando qualquer broker externo no MVP.
2. **Processo worker dedicado** (`services/worker/`), desacoplado da API FastAPI (`services/api/`):
   - Fechar o cliente Flutter não interrompe o worker.
   - **1 worker ativo por padrão** (`concurrency=1`), evitando saturação de CPU/RAM durante ASR e LLM local. Concorrência maior somente após benchmark.
3. **Máquina de estados e checkpoints por etapa:**
   - Estados de execução: `queued → ingesting → transcribing → segmenting → extracting → indexing → succeeded`.
   - Estados terminais adicionais: `failed`, `canceled` e `partial` (quando a transcrição foi persistida com sucesso e alguma lente falhou).
   - O status da **fonte** é mantido separado do status do **job**.
   - Cada etapa grava checkpoint atômico e progresso real (`work_done` / `work_total` quando conhecido, senão indeterminado).
4. **Lease e heartbeat:**
   - Ao reivindicar um job (`queued` ou elegível para retomada), o worker adquire atomicamente um `lease_until` e renova `heartbeat_at` periodicamente.
   - Em caso de queda/kill do worker (AC-08), um novo worker detecta lease expirado e retoma a partir do último checkpoint válido sem duplicar insights nem repetir transcrição já concluída.
5. **Idempotência de criação de jobs:**
   - Requisições de criação/disparo aceitam `Idempotency-Key`, persistida junto ao hash canônico dos parâmetros (`params_hash`).
   - Mesma `Idempotency-Key` com mesmo hash retorna o job existente.
   - Mesma `Idempotency-Key` com payload diferente retorna HTTP **409 Conflict** (§5.4).
6. **Cancelamento cooperativo (AC-09):**
   - `POST /v1/jobs/{id}/cancel` apenas sinaliza o pedido de cancelamento (`202 Accepted`).
   - O worker verifica o flag entre chunks/etapas, encerra subprocessos (ex.: FFmpeg) de forma segura, libera o lease, limpa arquivos temporários e preserva dados já válidos (como transcrição persistida), salvo pedido explícito de exclusão.
7. **Retry controlado:**
   - Máximo inicial de **2 novas tentativas** com backoff exponencial + jitter, **apenas para falhas transitórias**.
   - Falhas não transitórias (entrada inválida, permissão negada, excesso de orçamento, schema inválido após retry estrutural) falham imediatamente ou marcam `partial`.

## Consequências
- **Positivas:**
  - Arquitetura simples, auditável e resiliente a quedas no Windows sem Redis/RabbitMQ.
  - Previne duplicidade de trabalho e desperdício de CPU/tokens em reinícios.
- **Negativas / Riscos:**
  - Polling leve da tabela `jobs` pelo worker adiciona pequenas leituras periódicas (mitigável com intervalo configurável, ex. 0,5–2 s).
  - Requer testes de recuperação de lease expirado e encerramento limpo de árvore de subprocessos no Windows (AC-08, AC-09).
  - Sem execução paralela de múltiplos jobs no MVP por padrão (fila FIFO priorizada).
