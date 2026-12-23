# Escopo e decisões
Base documental nas seções 1–4, 11 e 17. Confirmado significa exigido pelo briefing ou pela especificação do MVP. As tecnologias e metas sujeitas a ensaio continuam propostas.

## Compromissos
- Público inicial de estudo, desenvolvimento e pesquisa. Importar mídia autorizada, SRT/VTT, URL suportada ou episódio RSS autorizado. PT-BR e inglês, detecção corrigível. Preferir legenda fornecida, depois permitida, por fim ASR local com CPU.
- Extrair com lentes técnica, prática, conhecimento, crítica, oportunidades e personalizada restrita. Preservar literal, síntese e hipótese identificáveis. Comando apenas visual fica como não capturado.
- Filtrar e buscar, consultar por escopo, voltar ao trecho, exportar MD/TXT/JSON e SRT quando disponível. Controle local, exclusão e recuperação. Windows e cliente Android com conexão segura.
- Fora do MVP ficam OCR, diarização obrigatória, TTS, grafo, monitoramento, automação de comandos, marketplace, sincronização complexa e conectores ativos. Nunca contornar DRM ou autenticação.

## Registro de decisões a tomar
|Quando e responsável|Proposta de partida|Evidência que decide|
|---|---|---|
|F0 produto|Windows primeiro, Android cliente sem ASR|Confirmar PC, idiomas, três mídias autorizadas e condições de rede do piloto|
|F0 motor|Python 3.11+, FFmpeg, faster-whisper INT8, Ollama|Versões compatíveis, RAM, RTF, precisão, licença e instalação CPU. Comparar alternativa se falhar|
|F0 plataforma|FastAPI/Pydantic, SQLite WAL, blobs por hash, um worker, Flutter|ADR por fila, storage, migrações SQL ou Alembic, autenticação e pareamento. Demonstrar recuperação e viabilidade de build|
|F1 operação|180 min, 2 GiB, dois retries transitórios|Medir disco e memória. Definir retenção, limpeza de backups e adaptadores permitidos antes de habilitar|
|F2 busca|FTS5 primeiro|Só ativar vetor se melhorar corpus rotulado sem comprometer latência e fallback|
|F2 privacidade|Somente local inicialmente|Definir provedor remoto, teto e política antes de opt-in. Sem autorização, manter desligado|
|F3 design|Direção editorial moderna solicitada|Validar tipografia, capas e navegação com usuário e acessibilidade|
|F4 produto|Nome provisório Destilador|Confirmar marca, domínio, licença do projeto, distribuição de codecs/pesos, assinatura e aprovação de release|

O destino público playertwo1/destilador em main foi confirmado para documentação e imagens. Isso não autoriza publicação de dados do piloto, código futuro ou releases.
