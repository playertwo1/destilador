/// Rótulos em português claro para substituir jargão técnico na interface.
library;

String formatSourceStatusLabel(String status) {
  switch (status.trim().toLowerCase()) {
    case 'ready':
    case 'succeeded':
    case 'done':
      return 'Pronto';
    case 'partial':
      return 'Parcial';
    case 'queued':
      return 'Na fila';
    case 'running':
    case 'ingesting':
    case 'transcribing':
    case 'segmenting':
    case 'extracting':
    case 'indexing':
    case 'processing':
      return 'Processando';
    case 'failed':
    case 'error':
      return 'Com erro';
    case 'canceled':
    case 'cancelled':
      return 'Cancelado';
    default:
      return 'Novo';
  }
}

String formatSourceKindLabel(String kind) {
  switch (kind.trim().toLowerCase()) {
    case 'media':
    case 'upload':
    case 'file':
      return 'Arquivo';
    case 'subtitle':
      return 'Legenda';
    case 'document':
      return 'Documento';
    case 'url':
      return 'Link';
    case 'rss':
      return 'Podcast (RSS)';
    default:
      return 'Conteúdo';
  }
}

String formatJobStateLabel(String state) {
  switch (state.trim().toLowerCase()) {
    case 'queued':
      return 'Na fila';
    case 'ingesting':
      return 'Preparando conteúdo';
    case 'transcribing':
      return 'Transcrevendo áudio';
    case 'segmenting':
      return 'Organizando trechos';
    case 'extracting':
      return 'Extraindo insights';
    case 'indexing':
      return 'Indexando na biblioteca';
    case 'succeeded':
      return 'Concluído';
    case 'partial':
      return 'Concluído parcialmente';
    case 'failed':
      return 'Falhou';
    case 'canceled':
    case 'cancelled':
      return 'Cancelado';
    default:
      return 'Em andamento';
  }
}

String formatLensKeyLabel(String key) {
  switch (key.trim().toLowerCase()) {
    case 'technical':
      return 'Técnica';
    case 'practical':
      return 'Prática';
    case 'knowledge':
      return 'Conhecimento';
    case 'critical':
      return 'Crítica';
    case 'opportunity':
      return 'Oportunidades';
    default:
      final trimmed = key.trim();
      if (trimmed.isEmpty) return 'Personalizada';
      if (!trimmed.contains('_')) return trimmed;
      final cleaned = trimmed.replaceAll('_', ' ');
      return '${cleaned[0].toUpperCase()}${cleaned.substring(1)}';
  }
}

String formatInsightKindLabel(String kind) {
  switch (kind.trim().toLowerCase()) {
    case 'concept':
      return 'Conceito';
    case 'technique':
      return 'Técnica';
    case 'step':
    case 'action':
      return 'Passo prático';
    case 'claim':
      return 'Afirmação';
    case 'risk':
    case 'gap':
      return 'Ponto de atenção';
    case 'opportunity':
      return 'Oportunidade';
    case 'tool':
      return 'Ferramenta';
    case 'metric':
      return 'Métrica';
    case 'quote':
      return 'Citação';
    default:
      return 'Insight';
  }
}

String formatSupportKindLabel(String supportKind) {
  switch (supportKind.trim().toLowerCase()) {
    case 'direct':
      return 'Citação direta';
    case 'synthesis':
      return 'Síntese';
    case 'inference':
      return 'Inferência';
    default:
      return 'Com evidência';
  }
}

String formatTranscriptMethodLabel(String method) {
  switch (method.trim().toLowerCase()) {
    case 'human_caption':
    case 'subtitle':
    case 'caption':
      return 'Legenda enviada';
    case 'asr':
    case 'whisper':
    case 'faster_whisper':
      return 'Transcrição automática';
    case 'document_extract':
      return 'Texto extraído';
    default:
      return 'Transcrição';
  }
}

String formatSearchModeLabel(String mode) {
  switch (mode.trim().toLowerCase()) {
    case 'hybrid':
    case 'hybrid_rrf':
      return 'Busca inteligente';
    case 'lexical_fallback':
      return 'Busca por palavras';
    case 'lexical':
    default:
      return 'Busca por palavras';
  }
}

String formatModelProfileLabel(String profile) {
  switch (profile.trim().toLowerCase()) {
    case 'local_default':
    case 'ollama':
      return 'Local no computador';
    case 'remote_opt_in':
    case 'remote':
      return 'Provedor remoto (opcional)';
    case 'mock':
      return 'Simulação (desenvolvimento)';
    default:
      return 'Local no computador';
  }
}

String formatHostSummary(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (trimmed.isEmpty) return 'Não configurado';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return trimmed;
  final host = uri.host.toLowerCase();
  final portSuffix = uri.hasPort ? ':${uri.port}' : '';
  if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
    return 'Este computador ($host$portSuffix)';
  }
  return '$host$portSuffix';
}

/// Gera uma chave `snake_case` válida para lentes personalizadas a partir do
/// título informado pelo usuário.
String generateLensKeyFromTitle(String title) {
  const accentMap = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ç': 'c',
    'ñ': 'n',
  };
  final lower = title.trim().toLowerCase();
  final buffer = StringBuffer();
  for (var i = 0; i < lower.length; i++) {
    final ch = lower[i];
    final mapped = accentMap[ch] ?? ch;
    if (RegExp(r'[a-z0-9]').hasMatch(mapped)) {
      buffer.write(mapped);
    } else {
      buffer.write('_');
    }
  }
  var key = buffer
      .toString()
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (key.isEmpty || !RegExp(r'^[a-z]').hasMatch(key)) {
    key = 'lente_$key'.replaceAll(RegExp(r'_+$'), '');
  }
  if (key.length < 2) {
    key = 'lente_customizada';
  }
  if (key.length > 48) {
    key = key.substring(0, 48).replaceAll(RegExp(r'_+$'), '');
  }
  const reserved = <String>{
    'technical',
    'practical',
    'knowledge',
    'critical',
    'opportunity',
  };
  if (reserved.contains(key)) {
    key = '${key}_custom';
  }
  return key;
}

String formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
