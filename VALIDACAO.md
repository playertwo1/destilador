# Plano de validação
Estado inicial de todos os testes de produto **NOT_RUN**. Usar os cenários completos da [§14](fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md). Atribuição abaixo indica primeira cobertura ou revalidação obrigatória.

|Entrega|AC|Evidência esperada|
|---|---|---|
|01|03, 20 preliminares|Hardware, versões, direitos, tempos manuais, RTF, memória e saídas reais separados de mocks|
|02|16, 14–15 base|Upgrade, restore em staging, sessão expirada e logs redigidos|
|03–04|01–04, 08–09, 14|Arquivos válidos e inválidos, contador de ASR, fronteiras, quedas, cancelamento e URL recusada|
|05|05–09, 14–15, 23|Duas lentes, IDs alheios, JSON inválido, injeção, falha parcial e limite remoto|
|06|10–13, 19, 22|Consulta PT sobre EN, insuficiência, fallback, exportação, exclusão e isolamento|
|07–08|12, 18, 21|Capturas e percurso acessível com fixture em dez telas|
|09|15–19, 21|Instalação limpa, atualização, pareamento revogado e E2E nos dois alvos|
|10|01–23|Reprodução independente e decisão de piloto|

Por execução registrar AC, SHA, ambiente, fixture e permissão, seed, comando, esperado, observado, evidência redigida, PASS/FAIL/NOT_RUN, responsável e risco. CI determinística sem rede externa. Exercitar em separado mídia licenciada de 2–5 min até exclusão, incluindo seek e exportação, ASR e LLM reais. P0 01–19 e 21 (acessibilidade, contraste WCAG 2.1 AA, responsividade 320–1280 px, escala até 200%, foco e navegação por teclado) bloqueiam release. P1 20, 22 e 23 sem meta exigem decisão registrada.

## Piloto fechado
Dez conteúdos autorizados de tecnologia e gestão, duas lentes cada e 30 perguntas rotuladas. Comparar com consumo convencional no mesmo objetivo. Separar ruído, idioma e casos sem resposta. Registrar preparo, erros, itens úteis, custo por hora e tokens. Amostra humana independente de 100 conclusões. Não publicar corpus privado.

Metas propostas na §3: 100% com prova válida, ≥90% de apoio semântico, ≥90% dos saltos limpos em ±3 s, Recall@5 ≥0,80, p95 ≤2 s até 10 mil segmentos, zero retranscrição válida e ≥70% de ações úteis quando solicitadas. Registrar denominadores e divergências. Decidir continuidade com o dono. Para lançamento conferir §18, assinaturas, hashes, licenças, changelog, rollback e autorização.
