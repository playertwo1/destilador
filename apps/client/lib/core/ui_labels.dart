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

bool isTimedSourceKind(String? kind) {
  final normalized = (kind ?? '').trim().toLowerCase();
  return normalized != 'document' && normalized != 'article';
}

String formatSourceKindLabel(String kind) {
  switch (kind.trim().toLowerCase()) {
    case 'document':
      return 'Documento';
    case 'article':
      return 'Artigo web';
    case 'subtitle':
      return 'Legenda';
    case 'media':
    case 'url':
    case 'rss':
    default:
      return 'Áudio/Vídeo';
  }
}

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

String formatSearchModeLabel(String mode) {
  switch (mode.trim().toLowerCase()) {
    case 'hybrid':
      return 'Busca inteligente';
    case 'lexical_fallback':
      return 'Busca por palavras (modo básico)';
    case 'lexical':
    default:
      return 'Busca por palavras';
  }
}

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

String formatProviderStatusLabel(String status) {
  switch (status.trim().toLowerCase()) {
    case 'configured':
    case 'available':
    case 'ok':
    case 'ready':
      return 'Configurado';
    case 'unavailable':
      return 'Indisponível';
    case 'disabled':
      return 'Desativado';
    case 'error':
    case 'failed':
      return 'Erro na verificação';
    default:
      return 'Indisponível';
  }
}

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
