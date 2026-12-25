# ADR 0001 — Motor de ASR padrão (`faster-whisper` CPU INT8) e prioridade de legendas

- **Status:** Proposta (F0 / PR-01)
- **Data:** 2026-12-24
- **Relacionado a:** §4.1, §5.1, §5.2, §12, §14 (AC-02, AC-03, AC-04), `DECISOES.md`

## Contexto
O Destilador precisa transcrever áudio e vídeo em PT-BR e inglês com timestamps confiáveis por segmento (`start_ms`, `end_ms`), operando inicialmente em hardware Windows sem GPU NVIDIA/CUDA:

- **CPU:** Intel Core Ultra X7 358H (16 cores / 16 threads)
- **RAM:** 31,4 GB
- **GPU:** Intel Arc B390 (sem CUDA)
- **Python local verificado:** 3.12.10
- **FFmpeg local verificado:** 9.0.1 (`full_build` gyan.dev)

Além disso, a especificação exige (§5.1) evitar custo de ASR quando houver legenda válida e não manter dois motores de transcrição no primeiro release sem benchmark que justifique.

## Decisão
1. **Prioridade estrita de obtenção de texto/timestamps (AC-02):**
   1. Legenda fornecida pelo usuário (`SRT`/`VTT`) — rotulada `human_caption` ou conforme declaração.
   2. Legenda disponível por meio autorizado/permitido — rotulada `auto_caption` ou `human_caption`.
   3. ASR local em CPU — rotulado `asr`.
   Quando uma legenda válida existir, o motor de ASR **não é invocado**.
2. **Motor de ASR padrão no MVP:** `faster-whisper` (`SYSTRAN/faster-whisper`, licença MIT, release verificada `v1.2.1`), executado em **CPU com quantização INT8** (`compute_type="int8"`) e VAD habilitado, encapsulado atrás de uma interface de provedor em `packages/providers/asr/`.
3. **Normalização prévia:** `ffprobe` valida codec, duração e tipo; `FFmpeg` normaliza para mono 16 kHz sem alterar o relógio original nem remover silêncio fisicamente sem mapa de offset (§5.2).
4. **Mídia longa:** processamento em janelas de 10–20 min com pequena sobreposição e reconciliação de fronteiras para evitar drift temporal e frases duplicadas (AC-04). Parâmetros finais calibrados no benchmark F0.
5. **Alternativas adiadas:**
   - `whisper.cpp` (MIT, `v1.9.6`): mantido como plano B caso `faster-whisper` falhe em RTF, memória ou empacotamento Windows no benchmark F0. Não entra no MVP em paralelo para evitar duplicidade de manutenção.
   - `WhisperX` (BSD-2-Clause, `v3.8.6`): adiado para pós-MVP (PR-11+). Alinhamento por palavra e diarização refinada não são obrigatórios no MVP e adicionam peso de dependências (PyTorch/pyannote) e termos de modelos.

## Consequências
- **Positivas:**
  - Dependência única de ASR no MVP, licença permissiva (MIT), suporte direto a Python e boa performance em CPU INT8 via CTranslate2.
  - GPU CUDA não é requisito; o app roda integralmente no PC de referência.
  - Arquitetura de adaptador permite trocar ou adicionar `whisper.cpp` futuramente sem alterar domínio ou API.
- **Negativas / Riscos:**
  - Precisão de PT-BR, RTF e pico de RAM em CPU precisam ser comprovados com as 3 mídias autorizadas do spike F0 (AC-03/AC-04).
  - Sem alinhamento forçado por palavra no MVP: precisão temporal padrão é por segmento (`timestamp_precision: "segment"`).
  - Modelos de pesos do Whisper exigem download explícito (com tamanho e licença exibidos) e não devem ser embutidos no Git.

## Critério de revisão / reversão
Se o benchmark F0 em CPU (Intel Core Ultra X7 358H, 31,4 GB RAM) apresentar RTF inviável, falhas de instalação/empacotamento em Python 3.12 no Windows ou erro sistemático de timestamp acima da meta (±3 s em amostra limpa), avaliar `whisper.cpp` (`v1.9.6`) como substituto em nova ADR antes de avançar para F1 / PR-04.
