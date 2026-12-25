# ADR 0005 — Adaptadores LLM local-first, privacidade e prova temporal canônica

- **Status:** Proposta (F0 / PR-01) — **requer revisão humana antes de habilitar saídas externas (§16)**
- **Data:** 2026-12-24
- **Relacionado a:** §4.1, §5.3, §9, §10, §12, §14 (AC-05, AC-06, AC-07, AC-11, AC-14, AC-15, AC-23), `DECISOES.md`

## Contexto
A proposta central do Destilador é transformar transcrições em conhecimento acionável **verificável**, com cada afirmação ligada a segmentos temporais reais. Modelos de linguagem podem alucinar timestamps, inventar citações, sofrer prompt injection embutida na fonte ou enviar dados privados para APIs externas sem consentimento.

## Decisão
1. **Local-first por padrão (`packages/providers/llm/`):**
   - **Provedor padrão:** `Ollama` (`ollama/ollama`, licença MIT, release verificada `v0.40.26`) rodando localmente.
   - **CI e testes automatizados:** adaptador `mock` determinístico (sem rede, sem chaves em CI pública).
   - **Provedores remotos (OpenAI / Gemini):** estritamente **opt-in**, desligados por padrão. Só podem ser acionados quando:
     1. Houver credencial configurada no OS credential store (ADR 0004);
     2. O usuário der **consentimento explícito** vendo qual destino e quais dados serão enviados;
     3. Houver **teto de orçamento/tokens** verificado antes das chamadas (AC-23: abortar chamadas seguintes ao exceder o teto, mantendo resultados anteriores).
   - Sem credencial/consentimento remoto, nenhum conteúdo sai do dispositivo (AC-15).
2. **Prova temporal derivada exclusivamente de `segment_id`s canônicos:**
   - O LLM **nunca** devolve timestamps livres (`start_ms`/`end_ms`) nem URLs como fonte de verdade.
   - O schema JSON de saída exige `evidence_ids` apontando para IDs reais de segmentos fornecidos naquele chunk/run.
   - O backend valida existência, pertencimento à mesma `transcript_id`/`source_id` e integridade referencial; só então deriva `start_ms`, `end_ms` e `quote` a partir do banco de dados.
   - Itens com `evidence_id` inventado, range inválido ou de outra fonte são **rejeitados** (`status = 'rejected'`) e não indexados (AC-06).
3. **Zero tool calling no extrator e no Q&A:**
   - O extrator de lentes e o Q&A não recebem ferramentas de shell, arquivos, rede ou execução de código.
   - O conteúdo transcrito é sempre delimitado como **dados não confiáveis** (mitigação de prompt injection, §5.3 / §10).
   - Comandos extraídos na lente `technical` são apenas texto exibido; jamais executados automaticamente.
4. **Parser estrito e retry limitado (AC-07):**
   - Respostas são validadas contra JSON Schema estrito com limite de tamanho e enums fechados (`support_kind`: direto/síntese/inferência; `relevance`: 0..3).
   - Permite-se no máximo **1 tentativa de correção estrutural**; persistindo erro, registra-se falha parcial preservando a transcrição.
5. **Reuso de transcrição (AC-05):**
   - Cada execução de lente registra `transcript_id`, `lens_id`, `lens_version`, `provider`, `model` e `prompt_hash`. Novas lentes reutilizam a mesma transcrição sem reexecutar ASR.

## Consequências
- **Positivas:**
  - Elimina alucinação de timestamps e reduz drasticamente citações fabricadas.
  - Garante privacidade total no modo padrão (zero egress).
  - Isola provedores atrás de uma interface única testável com mock determinístico.
- **Negativas / Riscos:**
  - Modelos locais via Ollama variam em aderência a JSON Schema e tamanho de contexto; o spike F2 deve medir taxa de falha estrutural por modelo.
  - Política detalhada de teto financeiro e classificação de dados para provedores remotos precisa ser aprovada antes de ligar o opt-in (`DECISOES.md`).
