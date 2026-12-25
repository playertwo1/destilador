/// Exceção padronizada da API v1 do Destilador.
class ApiException implements Exception {
  const ApiException(
    this.statusCode,
    this.code,
    this.message, {
    this.retryable = false,
    this.requestId,
    this.existingSourceId,
  });

  final int statusCode;
  final String code;
  final String message;
  final bool retryable;
  final String? requestId;
  final String? existingSourceId;

  bool get isConflict => statusCode == 409;
  bool get isUnauthorized => statusCode == 401;
  bool get isConnectionError => statusCode == 0;

  @override
  String toString() =>
      'ApiException($statusCode, $code, $message'
      '${existingSourceId != null ? ', existingSourceId: $existingSourceId' : ''})';
}

/// Formata milissegundos em `MM:SS` ou `HH:MM:SS` (ex.: `01:02` ou `57:13`).
String formatDurationMs(int? durationMs) {
  if (durationMs == null || durationMs < 0) return '—';
  final totalSeconds = durationMs ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}

int? _asInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString());
}

double? _asDouble(Object? value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

bool _asBool(Object? value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is String) {
    final lower = value.toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return fallback;
}

List<String> _asStringList(Object? value) {
  if (value is List) {
    return value.map((e) => e.toString()).toList(growable: false);
  }
  return const <String>[];
}

/// Resumo compacto de uma coleção vinculada a uma fonte.
class CollectionSummary {
  const CollectionSummary({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;

  factory CollectionSummary.fromJson(Map<String, dynamic> json) {
    return CollectionSummary(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
      };
}

/// Resumo compacto de uma tag vinculada a uma fonte.
class TagSummary {
  const TagSummary({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;

  factory TagSummary.fromJson(Map<String, dynamic> json) {
    return TagSummary(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
      };
}

/// Coleção salva para agrupar fontes e reutilizar escopos.
class CollectionItem {
  const CollectionItem({
    required this.id,
    required this.name,
    this.description = '',
    this.sourceCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String description;
  final int sourceCount;
  final String? createdAt;
  final String? updatedAt;

  factory CollectionItem.fromJson(Map<String, dynamic> json) {
    return CollectionItem(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      sourceCount: _asInt(json['source_count'] ?? json['sourceCount']) ?? 0,
      createdAt: (json['created_at'] ?? json['createdAt'])?.toString(),
      updatedAt: (json['updated_at'] ?? json['updatedAt'])?.toString(),
    );
  }
}

/// Tag leve para categorizar fontes e filtrar Biblioteca, Busca e Q&A.
class TagItem {
  const TagItem({
    required this.id,
    required this.name,
    this.sourceCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final int sourceCount;
  final String? createdAt;
  final String? updatedAt;

  factory TagItem.fromJson(Map<String, dynamic> json) {
    return TagItem(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      sourceCount: _asInt(json['source_count'] ?? json['sourceCount']) ?? 0,
      createdAt: (json['created_at'] ?? json['createdAt'])?.toString(),
      updatedAt: (json['updated_at'] ?? json['updatedAt'])?.toString(),
    );
  }
}

/// Representa uma fonte na Biblioteca (Tela 01).
class SourceItem {
  const SourceItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.language,
    this.durationMs,
    this.canonicalUrl,
    this.status = 'ready',
    this.insightsCount = 0,
    this.progress,
    this.createdAt,
    this.collections = const <CollectionSummary>[],
    this.tags = const <TagSummary>[],
  });

  final String id;
  final String kind;
  final String title;
  final String language;
  final int? durationMs;
  final String? canonicalUrl;
  final String status;
  final int insightsCount;
  final double? progress;
  final String? createdAt;
  final List<CollectionSummary> collections;
  final List<TagSummary> tags;

  String get formattedDuration => formatDurationMs(durationMs);

  factory SourceItem.fromJson(Map<String, dynamic> json) {
    final rawCols = json['collections'];
    final cols = rawCols is List
        ? rawCols
            .whereType<Map<String, dynamic>>()
            .map(CollectionSummary.fromJson)
            .toList(growable: false)
        : const <CollectionSummary>[];
    final rawTags = json['tags'];
    final parsedTags = rawTags is List
        ? rawTags
            .whereType<Map<String, dynamic>>()
            .map(TagSummary.fromJson)
            .toList(growable: false)
        : const <TagSummary>[];
    return SourceItem(
      id: (json['id'] ?? json['source_id'] ?? '').toString(),
      kind: (json['kind'] ?? json['type'] ?? 'media').toString(),
      title: (json['title'] ?? '').toString(),
      language: (json['language'] ?? 'pt').toString(),
      durationMs: _asInt(json['duration_ms'] ?? json['durationMs']),
      canonicalUrl: json['canonical_url']?.toString(),
      status: (json['status'] ?? 'ready').toString(),
      insightsCount:
          _asInt(json['insights_count'] ?? json['insightsCount']) ?? 0,
      progress: _asDouble(json['progress']),
      createdAt: (json['created_at'] ?? json['createdAt'])?.toString(),
      collections: cols,
      tags: parsedTags,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'kind': kind,
        'title': title,
        'language': language,
        'duration_ms': durationMs,
        'canonical_url': canonicalUrl,
        'status': status,
        'insights_count': insightsCount,
        'progress': progress,
        'created_at': createdAt,
        'collections': collections.map((c) => c.toJson()).toList(growable: false),
        'tags': tags.map((t) => t.toJson()).toList(growable: false),
      };
}

/// Resultado do preflight antes do envio de arquivo ou URL (Tela 02).
class PreflightResult {
  const PreflightResult({
    required this.supported,
    required this.requiresAsr,
    this.warnings = const <String>[],
    this.alternatives = const <String>[],
    this.estimatedCost = 0.0,
    this.isRemote = false,
  });

  final bool supported;
  final bool requiresAsr;
  final List<String> warnings;
  final List<String> alternatives;
  final double estimatedCost;
  final bool isRemote;

  factory PreflightResult.fromJson(Map<String, dynamic> json) {
    return PreflightResult(
      supported: _asBool(json['supported'], fallback: true),
      requiresAsr: _asBool(
        json['requires_asr'] ?? json['requiresAsr'] ?? json['asr_required'],
      ),
      warnings: _asStringList(json['warnings']),
      alternatives: _asStringList(json['alternatives']),
      estimatedCost:
          _asDouble(json['estimated_cost'] ?? json['estimatedCost']) ?? 0.0,
      isRemote: _asBool(json['is_remote'] ?? json['isRemote']),
    );
  }
}

/// Resultado do upload de arquivo ou legenda.
class UploadResult {
  const UploadResult({
    required this.sourceId,
    required this.asrRequired,
    this.transcriptId,
    this.segmentCount = 0,
    this.bytes = 0,
  });

  final String sourceId;
  final bool asrRequired;
  final String? transcriptId;
  final int segmentCount;
  final int bytes;

  factory UploadResult.fromJson(Map<String, dynamic> json) {
    return UploadResult(
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      asrRequired: _asBool(json['asr_required'] ?? json['asrRequired']),
      transcriptId: (json['transcript_id'] ?? json['transcriptId'])?.toString(),
      segmentCount: _asInt(json['segment_count'] ?? json['segmentCount']) ?? 0,
      bytes: _asInt(json['bytes']) ?? 0,
    );
  }
}

/// Lente de extração (Tela 03).
class LensItem {
  const LensItem({
    required this.id,
    required this.key,
    required this.title,
    required this.description,
    required this.prompt,
    this.version = 1,
    this.enabled = true,
    this.exampleShort = '',
  });

  final String id;
  final String key;
  final String title;
  final String description;
  final String prompt;
  final int version;
  final bool enabled;
  final String exampleShort;

  factory LensItem.fromJson(Map<String, dynamic> json) {
    return LensItem(
      id: (json['id'] ?? '').toString(),
      key: (json['key'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      prompt: (json['prompt'] ?? '').toString(),
      version: _asInt(json['version']) ?? 1,
      enabled: _asBool(json['enabled'], fallback: true),
      exampleShort:
          (json['example_short'] ?? json['exampleShort'] ?? '').toString(),
    );
  }
}

/// Estado de execução de job (Tela 04).
class JobStatus {
  const JobStatus({
    required this.jobId,
    required this.sourceId,
    required this.state,
    required this.stage,
    this.workDone = 0,
    this.workTotal,
    this.attempts = 0,
    this.errorCode,
    this.canRetry = false,
    this.startedAt,
  });

  static const Set<String> _terminalStates = <String>{
    'succeeded',
    'partial',
    'failed',
    'canceled',
  };

  final String jobId;
  final String sourceId;
  final String state;
  final String stage;
  final int workDone;
  final int? workTotal;
  final int attempts;
  final String? errorCode;
  final bool canRetry;
  final DateTime? startedAt;

  bool get isTerminal => _terminalStates.contains(state.toLowerCase());

  factory JobStatus.fromJson(Map<String, dynamic> json) {
    final startedRaw =
        (json['started_at'] ?? json['startedAt'] ?? json['created_at'])
            ?.toString();
    return JobStatus(
      jobId: (json['job_id'] ?? json['id'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      state: (json['state'] ?? 'queued').toString(),
      stage: (json['stage'] ?? 'queued').toString(),
      workDone: _asInt(json['work_done'] ?? json['workDone']) ?? 0,
      workTotal: _asInt(json['work_total'] ?? json['workTotal']),
      attempts: _asInt(json['attempts']) ?? 0,
      errorCode: (json['error_code'] ?? json['errorCode'])?.toString(),
      canRetry: _asBool(json['can_retry'] ?? json['canRetry']),
      startedAt: startedRaw != null ? DateTime.tryParse(startedRaw) : null,
    );
  }
}
