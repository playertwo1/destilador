/// Rótulos em português claro para substituir jargão técnico na interface.
library;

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

String formatTranscriptMethodLabel(String method) {
  switch (method.trim().toLowerCase()) {
    case 'human_caption':
    case 'subtitle':
    case 'caption':
      return 'Legenda enviada';
    case 'auto_caption':
      return 'Legenda automática';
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

/// Retorna `false` para fontes puramente textuais (documentos e artigos web).
bool isTimedSourceKind(String? kind, {String? transcriptMethod}) {
  final normalizedKind = (kind ?? '').trim().toLowerCase();
  if (normalizedKind == 'document' || normalizedKind == 'article') {
    return false;
  }
  final normalizedMethod = (transcriptMethod ?? '').trim().toLowerCase();
  if (normalizedMethod == 'document_extract') {
    return false;
  }
  return true;
}

/// Rótulo em português claro para o tipo de fonte na biblioteca e no leitor.
String formatSourceKindLabel(String kind) {
  switch (kind.trim().toLowerCase()) {
    case 'document':
      return 'Documento';
    case 'article':
      return 'Artigo web';
    case 'subtitle':
      return 'Legenda';
    case 'youtube':
      return 'YouTube';
    case 'rss':
      return 'Podcast / RSS';
    case 'media':
    case 'url':
    default:
      return 'Áudio/Vídeo';
  }
}

/// Rótulo em português claro para o modo de busca (sem expor FTS5/vetorial).
String formatSearchModeLabel(String mode, {bool fallback = false}) {
  if (fallback) {
    return 'Busca por palavras (modo básico)';
  }
  switch (mode.trim().toLowerCase()) {
    case 'lexical_fallback':
      return 'Busca por palavras (modo básico)';
    case 'hybrid':
    case 'vector':
    case 'semantic':
      return 'Busca inteligente';
    case 'fts':
    case 'lexical':
    case 'keyword':
    default:
      return 'Busca por palavras';
  }
}

/// Rótulo em português claro para o modo de atualização de progresso (sem SSE/Polling).
String formatStreamModeLabel(String mode) {
  switch (mode.trim().toLowerCase()) {
    case 'sse':
    case 'live':
    case 'realtime':
      return 'Tempo real';
    case 'polling':
    case 'polling_fallback':
    case 'pollingfallback':
    case 'periodic':
    default:
      return 'Atualização periódica';
  }
}

/// Rótulo em português claro para precisão de marcação da transcrição.
String formatTranscriptPrecisionLabel(String token) {
  switch (token.trim().toLowerCase()) {
    case 'subtitle_segment':
      return 'Por legenda';
    case 'word':
      return 'Por palavra';
    case 'segment':
    default:
      return 'Por trecho';
  }
}

/// Rótulo em português claro para o status do provedor.
String formatProviderStatusLabel(String status) {
  switch (status.trim().toLowerCase()) {
    case 'configured':
    case 'available':
    case 'ok':
    case 'ready':
    case 'reachable':
      return 'Configurado';
    case 'missing_key':
    case 'unconfigured':
      return 'Chave não configurada';
    case 'disabled':
    case 'blocked':
      return 'Desativado';
    case 'error':
    case 'failed':
      return 'Erro na verificação';
    case 'unavailable':
    case 'unreachable':
    case 'offline':
    case 'timeout':
    default:
      return 'Indisponível';
  }
}

/// Rótulo em português claro para padrão de nome de arquivo na exportação.
String formatExportFilenamePatternLabel(String pattern) {
  switch (pattern.trim().toLowerCase()) {
    case 'title_slug':
      return 'Nome pelo título';
    case 'date_title_slug':
      return 'Data + Título';
    case 'export_id':
      return 'ID da exportação';
    default:
      return 'Nome pelo título';
  }
}

/// Rótulo de localização por ordinal para fontes textuais sem linha do tempo.
String formatSegmentOrdinalLabel(int ordinal) {
  final safeOrdinal = ordinal < 0 ? 0 : ordinal;
  return 'Trecho ${safeOrdinal + 1}';
}

bool isRemoteProviderProfile(String profile) {
  switch (profile.trim().toLowerCase()) {
    case 'remote_openai':
    case 'remote_gemini':
    case 'remote_opt_in':
    case 'remote':
      return true;
    default:
      return false;
  }
}

String formatProviderProfileLabel(String profile) {
  switch (profile.trim().toLowerCase()) {
    case 'local_default':
    case 'local_ollama':
    case 'ollama':
      return 'Local neste computador (padrão)';
    case 'remote_openai':
      return 'OpenAI na nuvem (requer permissão)';
    case 'remote_gemini':
      return 'Gemini na nuvem (requer permissão)';
    case 'remote_opt_in':
    case 'remote':
      return 'Provedor na nuvem (requer permissão)';
    case 'mock':
      return 'Modo demonstração (local)';
    default:
      return 'Local neste computador';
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
