# Design · leitura com origem visível
A intenção é conseguir verificar uma afirmação enquanto se lê. A lista dá contexto, o texto ocupa o plano principal e o intervalo funciona como link. Os estudos abaixo propõem a atualização visual solicitada. A seção 6 da [especificação](fonte/DESTILADOR_ESPECIFICACAO_TECNICA.md) rege comportamento e acessibilidade.

![Windows com lista e leitura simultâneas](visual/windows.png)
![Android em três momentos de leitura](visual/android.png)

## Composição
- Windows a partir de 1100 px de largura útil mantém navegação, lista e leitura. Proposta inicial de 192 e 320 px para as duas primeiras colunas, restante flexível. Limitar leitura a cerca de 65 caracteres por linha. Recolher lista quando texto ampliado exigir. Incluir Novo conteúdo e filtros mesmo onde a arte os omite.
- Android mantém Biblioteca, Buscar, Consultar e Ajustes, atuando como cliente pareado do motor no PC Windows (sem ASR ou LLM local no telefone). Exibir indicador persistente de conexão com o host pareado em todas as quatro abas (nome do PC e estado online em LAN/túnel privado, ou aviso persistente "Sem conexão ao motor" nomeando o host inacessível com tentativa manual). No primeiro uso sem pareamento, abrir estado guiado de pareamento sobre as telas existentes (não como nova aba de navegação), solicitando código temporário/token em rede privada até confirmar o host pareado antes de importar mídia. Importação sobre a navegação. Ao voltar de uma prova, restaurar lente, posição, consulta e foco. Em 360 dp e fonte 200%, empilhar metadados e permitir quebra de título.
- Base original de fundo #101713, superfície #202B24, filete #34463A, texto #EDF4EF, secundário #A4B7AA e ação #A2E4B7. Escala 12/14/16/20/28 sp, espaços 4/8/12/16/24 e raios 12–16 em controles. Sans nativa na interface. Proposta de serifa apenas nos títulos editoriais e citações, numerais tabulares nos tempos. Validar acentos, fallback e licença.
- Reservar verde para foco, seleção e ação. Usar sublinhado, texto e marcador lateral junto à cor. Capas geométricas opcionais geradas localmente a partir de identificador estável, decorativas. Sem cartões aninhados. Não importar abas de favoritos, downloads ou séries dos estudos. Tempos, capas, ordenação e falas são fictícios e variam entre pranchas.
- Alvos ≥48 dp, ordem de foco previsível, nomes acessíveis e alternativa textual para gráficos. Movimento proposto de 150 ms na troca de painel, desligável. Evitar deslocar a leitura durante atualização do job.

## Aplicação às dez telas originais
|Referência funcional|Composição e estado a verificar|
|---|---|
|[01 Biblioteca](fonte/assets/01-biblioteca.png)|Lista com duração e progresso reais, filtros e busca. Vazio convida a importar. Exclusão explica alcance e pede confirmação. No Android, exibir status persistente do PC pareado; quando offline, manter aviso do host inacessível com tentativa manual, preservar leitura de itens em cache/exportados e desabilitar importação e novas destilações.|
|[02 Importar](fonte/assets/02-importar.png)|Uma entrada por vez, direito de uso e preflight. Mostrar duplicata, disco insuficiente, alternativa para URL recusada e custo antes de envio. No Android, exibir nome do PC pareado, rótulo de transporte em rede privada (LAN/túnel) e estado de conexão ao vivo antes do upload, informando que o áudio é enviado ao motor no PC pareado (nunca usar texto de desktop como "neste computador"); bloquear envio sem pareamento ou offline com ação de parear/tentar novamente.|
|[03 Lentes](fonte/assets/03-lentes.png)|Lista multisseleção com exemplos curtos, objetivo e modelo. Editor limitado com prévia. Sem seleção válida, explicar bloqueio.|
|[04 Processo](fonte/assets/04-processamento.png)|Etapas em coluna, duração e progresso indeterminado sem total. Cancelar, retomar ou ler parcial.|
|[05 Resultado](fonte/assets/05-resultado.png)|Lentes em abas, tipo de suporte, citação e nota separada. Mapa de relevância deriva das evidências, distinto da onda de áudio.|
|[06 Transcrição](fonte/assets/06-transcricao.png)|Intervalos à esquerda, texto à direita. Abrir 18:42–18:58 destaca a fala. Sem mídia, oferecer origem e tempo manual.|
|[07 Busca](fonte/assets/07-busca.png)|Recortes com termo realçado, origem e tempo. Indicar modo textual e oferecer limpar filtros quando vazio.|
|[08 Consulta](fonte/assets/08-chat.png)|Escopo sempre visível, referências no texto preservadas na cópia. Sem prova, explicar insuficiência. No Android offline, explicitar limite de cache somente leitura, manter leitura de consultas/transcrições em cache e desabilitar novas consultas ao vivo com opção de tentativa manual.|
|[09 Exportar](fonte/assets/09-exportar.png)|Prévia com formato e caminho. Transcrição integral desmarcada. Exibir resultado real e permitir corrigir destino.|
|[10 Ajustes](fonte/assets/10-configuracoes.png)|Agrupar motor, privacidade e dados. Testar conexão, revogar pareamento e restaurar backup. Ocultar segredos. No Android, promover `Pareamento` (host PC pareado, transporte em rede privada, status, testar conexão e revogar pareamento) para o topo e remover controles ou rótulos de execução local no aparelho (exibir ASR/LLM do PC apenas como detalhes somente leitura do host pareado).|

Em PR-07/08 comparar capturas nos estados normal, vazio, falha e parcial aplicáveis, exigindo no Android capturas dos estados não pareado (primeiro uso), pareado online e offline somente leitura. Revisar hierarquia, acabamento, layout, tipografia e movimento com teclado, leitor de tela e redução de movimento.

## Referências por tela

[Galeria de imagens e animações](visual/README.md) · [Android em 40 segundos](visual/android.mp4) · [Windows em 40 segundos](visual/windows.mp4)
