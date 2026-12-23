# Roadmap de implementação
A seção 13 prevalece sobre a expressão genérica “uma PR por fase” da seção 16. Cada linha depende da anterior integrada e validada. A e B indicam frentes simultâneas dentro da mesma PR após acordo de interfaces. QA prepara casos em paralelo e reproduz o resultado integrado. P0 bloqueia avanço no âmbito aplicável. [Critérios e piloto](VALIDACAO.md).

|Fase e ordem|Frente A|Frente B|Integração e saída exigida|
|---|---|---|---|
|F0 PR-01 · viabilidade|Inventariar 13 referências da §12, licenças, versões e riscos. Preparar scaffold e CI mínima|Rotular três mídias, ensaiar ASR CPU, legendas e lente técnica local com mock de controle|Relatório comparável e ADRs da §16, segmentos válidos, precisão julgada viável. Se falhar, suspender features e revisar motor|
|F1 PR-02 · fundação|Modelo, FKs, blobs, migrações e restore em staging|API v1, sessão local, erros e OpenAPI|Banco novo e atualizado, restauração íntegra e acesso indevido negado|
|F1 PR-03 · entrada|Preflight, upload limitado e parser SRT/VTT|Fila, lease, checkpoint, cancelamento e idempotência|Reinício recupera trabalho sem duplicação. Legenda evita ASR|
|F1 PR-04 · tempo|Normalização, ASR, janelas e reconciliação|URL/RSS autorizados, limites e alternativa manual|PT/EN real em CPU, silêncio e fronteiras corretos. Revalidar recuperação durante ASR|
|F2 PR-05 · extração|Schemas das seis lentes, adaptador local, versões|Validador de prova, rejeição, estados parciais|Duas lentes, um transcript, zero novo ASR. Falha de lente preserva texto|
|F2 PR-06 · recuperação|FTS5, filtros, exclusão e ensaio vetorial opcional|Consulta citada, fallback e serviço de exportação|Busca sem vetor, insuficiência explícita, exportação rastreável. Serviço antecipado aqui para estabilizar contrato antes da UI|
|F3 PR-07 · entrada Flutter|Biblioteca, filtros, importação e duplicata|Lentes, progresso e recuperação do job|Telas 01–04 ligadas ao worker real. Fechar e reabrir cliente sem perder progresso|
|F3 PR-08 · leitura|Resultado, player, transcrição, exportação|Busca, consulta, ajustes e pareamento na UI|Telas 05–10, voltar à origem e restaurar contexto. Conferir teclado, leitor e escala|
|F4 PR-09 · distribuição|Instalador Windows, doctor, upgrade e rollback|APK e pareamento privado revogável|Instalação limpa CPU sem admin, smoke nas duas plataformas, artefatos reproduzíveis e instruções|
|F4 PR-10 · decisão|Auditar controles, licenças, CI e regressão completa|Piloto autorizado e avaliação humana|P0 integral, decisão sobre P1, changelog, hashes e aceite explícito antes de publicar|

Estimativa original de 8–12 semanas equivalentes para um desenvolvedor experiente com agentes. Reestimar após F0 com capacidade, hardware e custo medidos. Paralelismo não divide automaticamente o prazo.

Após PR-10, decidir continuar, corrigir ou interromper. PR-11+ só com valor demonstrado e autorização específica. Priorizar contrato versionado e preview antes de qualquer envio a Lúmen ou Segundamente. Avaliar OCR, diarização, TTS e síntese cruzada separadamente.
