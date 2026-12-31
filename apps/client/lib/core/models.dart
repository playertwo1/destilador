import 'ui_labels.dart';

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
  const CollectionSummary({required this.id, required this.name});

  final String id;
  final String name;

  factory CollectionSummary.fromJson(Map<String, dynamic> json) {
    return CollectionSummary(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name};
}

/// Resumo compacto de uma tag vinculada a uma fonte.
class TagSummary {
  const TagSummary({required this.id, required this.name});

  final String id;
  final String name;

  factory TagSummary.fromJson(Map<String, dynamic> json) {
    return TagSummary(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name};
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
    this.activeJobId,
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
  final String? activeJobId;
  final List<CollectionSummary> collections;
  final List<TagSummary> tags;

  String get formattedDuration => formatDurationMs(durationMs);
  bool get isTimed => isTimedSourceKind(kind);
  String get kindLabel => formatSourceKindLabel(kind);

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
      activeJobId: (json['active_job_id'] ?? json['activeJobId'])?.toString(),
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
    'active_job_id': activeJobId,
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
    this.isCustom = false,
    this.exampleShort = '',
  });

  final String id;
  final String key;
  final String title;
  final String description;
  final String prompt;
  final int version;
  final bool enabled;
  final bool isCustom;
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
      isCustom: _asBool(json['is_custom'] ?? json['isCustom']),
      exampleShort: (json['example_short'] ?? json['exampleShort'] ?? '')
          .toString(),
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
    this.sourceTitle,
    this.workDone = 0,
    this.workTotal,
    this.attempts = 0,
    this.errorCode,
    this.canRetry = false,
    this.startedAt,
    this.failedLensIds = const <String>[],
    this.eventId,
  });

  static const Set<String> _terminalStates = <String>{
    'succeeded',
    'partial',
    'failed',
    'canceled',
  };

  final String jobId;
  final String sourceId;
  final String? sourceTitle;
  final String state;
  final String stage;
  final int workDone;
  final int? workTotal;
  final int attempts;
  final String? errorCode;
  final bool canRetry;
  final DateTime? startedAt;
  final List<String> failedLensIds;
  final String? eventId;

  bool get isTerminal => _terminalStates.contains(state.toLowerCase());

  bool sameSnapshot(JobStatus other) {
    if (failedLensIds.length != other.failedLensIds.length) {
      return false;
    }
    for (var i = 0; i < failedLensIds.length; i++) {
      if (failedLensIds[i] != other.failedLensIds[i]) {
        return false;
      }
    }
    return jobId == other.jobId &&
        sourceId == other.sourceId &&
        sourceTitle == other.sourceTitle &&
        state == other.state &&
        stage == other.stage &&
        workDone == other.workDone &&
        workTotal == other.workTotal &&
        attempts == other.attempts &&
        errorCode == other.errorCode &&
        canRetry == other.canRetry &&
        startedAt == other.startedAt;
  }

  factory JobStatus.fromJson(Map<String, dynamic> json, {String? eventId}) {
    final startedRaw =
        (json['started_at'] ?? json['startedAt'] ?? json['created_at'])
            ?.toString();
    final rawTitle = (json['source_title'] ?? json['sourceTitle'])
        ?.toString()
        .trim();
    final rawEventId =
        eventId ?? (json['event_id'] ?? json['eventId'])?.toString().trim();
    return JobStatus(
      jobId: (json['job_id'] ?? json['id'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      sourceTitle: (rawTitle != null && rawTitle.isNotEmpty) ? rawTitle : null,
      state: (json['state'] ?? 'queued').toString(),
      stage: (json['stage'] ?? 'queued').toString(),
      workDone: _asInt(json['work_done'] ?? json['workDone']) ?? 0,
      workTotal: _asInt(json['work_total'] ?? json['workTotal']),
      attempts: _asInt(json['attempts']) ?? 0,
      errorCode: (json['error_code'] ?? json['errorCode'])?.toString(),
      canRetry: _asBool(json['can_retry'] ?? json['canRetry']),
      startedAt: startedRaw != null ? DateTime.tryParse(startedRaw) : null,
      failedLensIds: _asStringList(
        json['failed_lens_ids'] ?? json['failedLensIds'],
      ),
      eventId: (rawEventId != null && rawEventId.isNotEmpty)
          ? rawEventId
          : null,
    );
  }
}

/// Referência resumida de uma fonte recém-importada (individual ou em lote).
class ImportedSourceRef {
  const ImportedSourceRef({required this.sourceId, required this.title});

  final String sourceId;
  final String title;
}

/// Resultado individual de preflight dentro de um lote (Tela 02).
class BatchPreflightItemResult {
  const BatchPreflightItemResult({
    required this.index,
    required this.supported,
    required this.kind,
    required this.requiresAsr,
    this.filename,
    this.url,
    this.extension,
    this.language = 'pt-BR',
    this.warnings = const <String>[],
    this.alternatives = const <String>[],
    this.estimatedCost = 0.0,
    this.duplicate = false,
    this.existingSourceId,
  });

  final int index;
  final bool supported;
  final String kind;
  final bool requiresAsr;
  final String? filename;
  final String? url;
  final String? extension;
  final String language;
  final List<String> warnings;
  final List<String> alternatives;
  final double estimatedCost;
  final bool duplicate;
  final String? existingSourceId;

  String get displayLabel => filename ?? url ?? 'Item ${index + 1}';

  factory BatchPreflightItemResult.fromJson(Map<String, dynamic> json) {
    return BatchPreflightItemResult(
      index: _asInt(json['index']) ?? 0,
      supported: _asBool(json['supported'], fallback: true),
      kind: (json['kind'] ?? 'media').toString(),
      requiresAsr: _asBool(
        json['requires_asr'] ?? json['requiresAsr'] ?? json['asr_required'],
      ),
      filename: json['filename']?.toString(),
      url: json['url']?.toString(),
      extension: json['extension']?.toString(),
      language: (json['language'] ?? 'pt-BR').toString(),
      warnings: _asStringList(json['warnings']),
      alternatives: _asStringList(json['alternatives']),
      estimatedCost:
          _asDouble(json['estimated_cost'] ?? json['estimatedCost']) ?? 0.0,
      duplicate: _asBool(json['duplicate']),
      existingSourceId: (json['existing_source_id'] ?? json['existingSourceId'])
          ?.toString(),
    );
  }
}

/// Resposta agregada de `POST /v1/sources/preflight/batch`.
class BatchPreflightResult {
  const BatchPreflightResult({
    required this.total,
    required this.supportedCount,
    required this.unsupportedCount,
    required this.duplicateCount,
    required this.items,
  });

  final int total;
  final int supportedCount;
  final int unsupportedCount;
  final int duplicateCount;
  final List<BatchPreflightItemResult> items;

  factory BatchPreflightResult.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final parsedItems = rawItems is List
        ? rawItems
              .whereType<Map<String, dynamic>>()
              .map(BatchPreflightItemResult.fromJson)
              .toList(growable: false)
        : const <BatchPreflightItemResult>[];
    return BatchPreflightResult(
      total: _asInt(json['total']) ?? parsedItems.length,
      supportedCount: _asInt(json['supported_count']) ?? 0,
      unsupportedCount: _asInt(json['unsupported_count']) ?? 0,
      duplicateCount: _asInt(json['duplicate_count']) ?? 0,
      items: parsedItems,
    );
  }
}

/// Item de resultado de `POST /v1/sources/upload/batch` ou `POST /v1/sources/batch`.
class BatchImportItemResult {
  const BatchImportItemResult({
    required this.index,
    required this.status,
    this.sourceId,
    this.existingSourceId,
    this.title,
    this.filename,
    this.url,
    this.canonicalUrl,
    this.kind,
    this.errorCode,
    this.errorMessage,
    this.asrRequired = false,
  });

  final int index;
  final String status; // created | duplicate | error
  final String? sourceId;
  final String? existingSourceId;
  final String? title;
  final String? filename;
  final String? url;
  final String? canonicalUrl;
  final String? kind;
  final String? errorCode;
  final String? errorMessage;
  final bool asrRequired;

  bool get isCreated => status == 'created';
  bool get isDuplicate => status == 'duplicate';
  bool get isError => status == 'error';

  String get displayLabel =>
      title ?? filename ?? canonicalUrl ?? url ?? 'Item ${index + 1}';

  factory BatchImportItemResult.fromJson(Map<String, dynamic> json) {
    final errObj = json['error'];
    String? errCode;
    String? errMsg;
    if (errObj is Map<String, dynamic>) {
      errCode = errObj['code']?.toString();
      errMsg = errObj['message']?.toString();
    } else if (json['message'] != null) {
      errMsg = json['message']?.toString();
    }
    return BatchImportItemResult(
      index: _asInt(json['index']) ?? 0,
      status: (json['status'] ?? 'error').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'])?.toString(),
      existingSourceId: (json['existing_source_id'] ?? json['existingSourceId'])
          ?.toString(),
      title: json['title']?.toString(),
      filename: json['filename']?.toString(),
      url: json['url']?.toString(),
      canonicalUrl: json['canonical_url']?.toString(),
      kind: json['kind']?.toString(),
      errorCode: errCode,
      errorMessage: errMsg,
      asrRequired: _asBool(json['asr_required'] ?? json['asrRequired']),
    );
  }
}

/// Resposta agregada de criação/upload em lote.
class BatchImportResult {
  const BatchImportResult({
    required this.total,
    required this.createdCount,
    required this.duplicateCount,
    required this.errorCount,
    required this.sourceIds,
    required this.items,
  });

  final int total;
  final int createdCount;
  final int duplicateCount;
  final int errorCount;
  final List<String> sourceIds;
  final List<BatchImportItemResult> items;

  List<ImportedSourceRef> get createdSources {
    final refs = <ImportedSourceRef>[];
    for (final item in items) {
      if (item.isCreated &&
          item.sourceId != null &&
          item.sourceId!.isNotEmpty) {
        refs.add(
          ImportedSourceRef(sourceId: item.sourceId!, title: item.displayLabel),
        );
      }
    }
    return List<ImportedSourceRef>.unmodifiable(refs);
  }

  factory BatchImportResult.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final parsedItems = rawItems is List
        ? rawItems
              .whereType<Map<String, dynamic>>()
              .map(BatchImportItemResult.fromJson)
              .toList(growable: false)
        : const <BatchImportItemResult>[];
    return BatchImportResult(
      total: _asInt(json['total']) ?? parsedItems.length,
      createdCount: _asInt(json['created_count']) ?? 0,
      duplicateCount: _asInt(json['duplicate_count']) ?? 0,
      errorCount: _asInt(json['error_count']) ?? 0,
      sourceIds: _asStringList(json['source_ids']),
      items: parsedItems,
    );
  }
}

/// Item individual de resposta de `POST /v1/sources/distill/batch`.
class BatchDistillItemResult {
  const BatchDistillItemResult({
    required this.sourceId,
    required this.status,
    this.jobId,
    this.state,
    this.stage,
    this.errorCode,
    this.errorMessage,
  });

  final String sourceId;
  final String status; // queued | error
  final String? jobId;
  final String? state;
  final String? stage;
  final String? errorCode;
  final String? errorMessage;

  factory BatchDistillItemResult.fromJson(Map<String, dynamic> json) {
    final errObj = json['error'];
    String? errCode;
    String? errMsg;
    if (errObj is Map<String, dynamic>) {
      errCode = errObj['code']?.toString();
      errMsg = errObj['message']?.toString();
    }
    return BatchDistillItemResult(
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      status: (json['status'] ?? 'error').toString(),
      jobId: (json['job_id'] ?? json['jobId'])?.toString(),
      state: json['state']?.toString(),
      stage: json['stage']?.toString(),
      errorCode: errCode,
      errorMessage: errMsg,
    );
  }
}

/// Resposta agregada de `POST /v1/sources/distill/batch`.
class BatchDistillResult {
  const BatchDistillResult({
    required this.total,
    required this.queuedCount,
    required this.errorCount,
    required this.jobIds,
    required this.items,
  });

  final int total;
  final int queuedCount;
  final int errorCount;
  final List<String> jobIds;
  final List<BatchDistillItemResult> items;

  factory BatchDistillResult.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final parsedItems = rawItems is List
        ? rawItems
              .whereType<Map<String, dynamic>>()
              .map(BatchDistillItemResult.fromJson)
              .toList(growable: false)
        : const <BatchDistillItemResult>[];
    return BatchDistillResult(
      total: _asInt(json['total']) ?? parsedItems.length,
      queuedCount: _asInt(json['queued_count']) ?? 0,
      errorCount: _asInt(json['error_count']) ?? 0,
      jobIds: _asStringList(json['job_ids']),
      items: parsedItems,
    );
  }
}
