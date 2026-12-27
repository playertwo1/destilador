# Destilador · estudos de movimento

[Percurso Android](android.mp4) · [Percurso Windows](windows.mp4) · [Direção visual](../design.md)

Cada vídeo reúne dez estudos de quatro segundos em ordem de leitura, com cortes entre telas. São simulações silenciosas a 24 quadros por segundo. As cenas têm dados fictícios e não demonstram execução de serviços. Baixe o MP4 se o GitHub não oferecer reprodução.

|Cena|Ação estudada|Android|Windows|
|---|---|---|---|
|00:00 · 01-biblioteca|Selecionar fonte e retomar a escuta|[PNG](android/01-biblioteca.png) · [MP4](android/01-biblioteca.mp4)|[PNG](windows/01-biblioteca.png) · [MP4](windows/01-biblioteca.mp4)|
|00:04 · 02-importar|Verificar o arquivo, confirmar o direito de uso e conferir o envio ao motor (local no Windows; PC pareado via rede privada no Android)|[PNG](android/02-importar.png) · [MP4](android/02-importar.mp4)|[PNG](windows/02-importar.png) · [MP4](windows/02-importar.mp4)|
|00:08 · 03-lentes|Marcar Técnica e Prática, recalcular a ação|[PNG](android/03-lentes.png) · [MP4](android/03-lentes.mp4)|[PNG](windows/03-lentes.png) · [MP4](windows/03-lentes.mp4)|
|00:12 · 04-processamento|Atualizar progresso e unidades da extração|[PNG](android/04-processamento.png) · [MP4](android/04-processamento.mp4)|[PNG](windows/04-processamento.png) · [MP4](windows/04-processamento.mp4)|
|00:16 · 05-resultado|Percorrer a linha do tempo e destacar a prova|[PNG](android/05-resultado.png) · [MP4](android/05-resultado.mp4)|[PNG](windows/05-resultado.png) · [MP4](windows/05-resultado.mp4)|
|00:20 · 06-transcricao|Sincronizar o trecho ativo com a fala em 18:42|[PNG](android/06-transcricao.png) · [MP4](android/06-transcricao.mp4)|[PNG](windows/06-transcricao.png) · [MP4](windows/06-transcricao.mp4)|
|00:24 · 07-busca|Digitar supervisor e revelar três resultados|[PNG](android/07-busca.png) · [MP4](android/07-busca.mp4)|[PNG](windows/07-busca.png) · [MP4](windows/07-busca.mp4)|
|00:28 · 08-chat|Consultar fontes e vincular a resposta à fala|[PNG](android/08-chat.png) · [MP4](android/08-chat.mp4)|[PNG](windows/08-chat.png) · [MP4](windows/08-chat.mp4)|
|00:32 · 09-exportar|Salvar Markdown e confirmar o resultado|[PNG](android/09-exportar.png) · [MP4](android/09-exportar.mp4)|[PNG](windows/09-exportar.png) · [MP4](windows/09-exportar.mp4)|
|00:36 · 10-configuracoes|Testar a conexão com o motor (local no Windows; pareamento, teste do PC pareado e revogação no topo no Android)|[PNG](android/10-configuracoes.png) · [MP4](android/10-configuracoes.mp4)|[PNG](windows/10-configuracoes.png) · [MP4](windows/10-configuracoes.mp4)|

## Uso na implementação

A duração desacelera as mudanças para revisão. Na interface, responder ao gesto imediatamente e reservar 120–200 ms para seleção e foco. Progresso, busca, resposta, gravação e conexão dependem de eventos reais. Se a duração for desconhecida, mostrar estado indeterminado. A confirmação de autorização depende de gesto explícito. Na consulta, validar o conteúdo antes de revelar a resposta.

No Android, o cliente opera pareado a um motor Windows em LAN privada ou túnel autenticado (sem ASR/LLM local no telefone). Os estudos `android/02-importar` e `android/10-configuracoes` ilustram o indicador do host pareado, o envio ao PC em rede privada e a promoção de pareamento, teste de conexão e revogação no topo dos Ajustes; quando offline, o Android mantém apenas leitura de cache/exportação com aviso persistente e tentativa manual.

Com movimento reduzido, trocar estados sem deslocamento ou escrita progressiva. Manter rótulos, contraste, foco e leitura do tempo. Não forçar rolagem da transcrição durante consulta manual. As capas são ilustrações locais. A onda representa áudio, não relevância.

Os estudos cobrem uma interação principal por tela em cada plataforma. Para falhas, estados vazios, pareamento inicial, modo offline somente leitura e diálogos seguir `design.md` e a seção 6 da especificação.
