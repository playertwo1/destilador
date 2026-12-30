import 'models.dart';

/// Formata intervalo de tempo em milissegundos como `MM:SS–MM:SS` ou `HH:MM:SS–HH:MM:SS`.
String formatMsRange(int startMs, int endMs) {
  return '${formatDurationMs(startMs)}–${formatDurationMs(endMs)}';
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

bool? _asNullableBool(Object? value) {
  if (value is bool) return value;
  if (value is String) {
    final lower = value.toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return null;
}

List<String> _asStringList(Object? value) {
  if (value is List) {
    return value.map((e) => e.toString()).toList(growable: false);
  }
  return const <String>[];
}

/// Evidência literal vinculada a um insight (Tela 05).
class EvidenceItem {
  const EvidenceItem({
    required this.segmentId,
    required this.sourceId,
    required this.startMs,
    required this.endMs,
    required this.formattedRange,
    required this.timestampPrecision,
    required this.quote,
    this.segmentOrdinal,
  });

  final String segmentId;
  final String sourceId;
  final int startMs;
  final int endMs;
  final String formattedRange;
  final String timestampPrecision;
  final String quote;
  final int? segmentOrdinal;

  factory EvidenceItem.fromJson(Map<String, dynamic> json) {
    final startMs = _asInt(json['start_ms'] ?? json['startMs']) ?? 0;
    final endMs = _asInt(json['end_ms'] ?? json['endMs']) ?? startMs;
    final formatted = (json['formatted_range'] ?? json['formattedRange'])
        ?.toString();
    return EvidenceItem(
      segmentId: (json['segment_id'] ?? json['segmentId'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      startMs: startMs,
      endMs: endMs,
      formattedRange: (formatted != null && formatted.isNotEmpty)
          ? formatted
          : formatMsRange(startMs, endMs),
      timestampPrecision:
          (json['timestamp_precision'] ??
                  json['timestampPrecision'] ??
                  'segment')
              .toString(),
      quote: (json['quote'] ?? '').toString(),
      segmentOrdinal: _asInt(json['segment_ordinal'] ?? json['segmentOrdinal']),
    );
  }
}

/// Insight validado com evidências ancoradas (Tela 05).
class InsightItem {
  const InsightItem({
    required this.id,
    required this.runId,
    required this.lensKey,
    required this.title,
    required this.claim,
    required this.kind,
    required this.supportKind,
    required this.relevance,
    required this.status,
    required this.evidence,
    this.action,
  });

  final String id;
  final String runId;
  final String lensKey;
  final String title;
  final String claim;
  final String kind;
  final String supportKind;
  final int relevance;
  final String status;
  final List<EvidenceItem> evidence;
  final Map<String, dynamic>? action;

  factory InsightItem.fromJson(Map<String, dynamic> json) {
    final rawEvidence = json['evidence'];
    final evidence = rawEvidence is List
        ? rawEvidence
              .whereType<Map<String, dynamic>>()
              .map(EvidenceItem.fromJson)
              .toList(growable: false)
        : const <EvidenceItem>[];
    final rawAction = json['action'];
    return InsightItem(
      id: (json['id'] ?? '').toString(),
      runId: (json['run_id'] ?? json['runId'] ?? '').toString(),
      lensKey: (json['lens_key'] ?? json['lensKey'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      claim: (json['claim'] ?? '').toString(),
      kind: (json['kind'] ?? json['type'] ?? '').toString(),
      supportKind: (json['support_kind'] ?? json['supportKind'] ?? 'direct')
          .toString(),
      relevance: _asInt(json['relevance']) ?? 0,
      status: (json['status'] ?? 'valid').toString(),
      evidence: evidence,
      action: rawAction is Map<String, dynamic>
          ? Map<String, dynamic>.from(rawAction)
          : null,
    );
  }
}

/// Janela agregada do mapa de relevância derivado de evidências válidas.
class RelevanceBucket {
  const RelevanceBucket({
    required this.windowStartMs,
    required this.windowEndMs,
    required this.formattedRange,
    required this.score,
    required this.normalizedScore,
    required this.insightCount,
  });

  final int windowStartMs;
  final int windowEndMs;
  final String formattedRange;
  final double score;
  final double normalizedScore;
  final int insightCount;

  factory RelevanceBucket.fromJson(Map<String, dynamic> json) {
    final startMs =
        _asInt(json['window_start_ms'] ?? json['windowStartMs']) ?? 0;
    final endMs =
        _asInt(json['window_end_ms'] ?? json['windowEndMs']) ?? startMs;
    final formatted = (json['formatted_range'] ?? json['formattedRange'])
        ?.toString();
    final score = _asDouble(json['score']) ?? 0.0;
    final normalized =
        _asDouble(json['normalized_score'] ?? json['normalizedScore']) ?? 0.0;
    return RelevanceBucket(
      windowStartMs: startMs,
      windowEndMs: endMs,
      formattedRange: (formatted != null && formatted.isNotEmpty)
          ? formatted
          : formatMsRange(startMs, endMs),
      score: score,
      normalizedScore: normalized.clamp(0.0, 1.0),
      insightCount: _asInt(json['insight_count'] ?? json['insightCount']) ?? 0,
    );
  }
}

/// Resposta de leitura de insights e mapa de relevância de uma fonte.
class SourceInsightsResponse {
  const SourceInsightsResponse({
    required this.sourceId,
    required this.items,
    required this.relevanceMap,
    this.sourceKind,
    this.isTimed,
  });

  final String sourceId;
  final List<InsightItem> items;
  final List<RelevanceBucket> relevanceMap;
  final String? sourceKind;
  final bool? isTimed;

  factory SourceInsightsResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map<String, dynamic>>()
              .map(InsightItem.fromJson)
              .toList(growable: false)
        : const <InsightItem>[];

    final rawMap = json['relevance_map'] ?? json['relevanceMap'];
    final parsedBuckets = rawMap is List
        ? rawMap
              .whereType<Map<String, dynamic>>()
              .map(RelevanceBucket.fromJson)
              .toList(growable: false)
        : const <RelevanceBucket>[];

    // Se o backend não enviou `normalized_score`, deriva localmente pelo maior score.
    double maxScore = 0.0;
    var hasExplicitNormalized = false;
    for (final bucket in parsedBuckets) {
      if (bucket.score > maxScore) maxScore = bucket.score;
      if (bucket.normalizedScore > 0.0) hasExplicitNormalized = true;
    }

    final relevanceMap = (!hasExplicitNormalized && maxScore > 0.0)
        ? parsedBuckets
              .map(
                (b) => RelevanceBucket(
                  windowStartMs: b.windowStartMs,
                  windowEndMs: b.windowEndMs,
                  formattedRange: b.formattedRange,
                  score: b.score,
                  normalizedScore: (b.score / maxScore).clamp(0.0, 1.0),
                  insightCount: b.insightCount,
                ),
              )
              .toList(growable: false)
        : parsedBuckets;

    return SourceInsightsResponse(
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      items: items,
      relevanceMap: relevanceMap,
      sourceKind: (json['source_kind'] ?? json['sourceKind'])?.toString(),
      isTimed: _asNullableBool(json['is_timed'] ?? json['isTimed']),
    );
  }
}

/// Metadados de uma transcrição (Tela 06).
class TranscriptInfo {
  const TranscriptInfo({
    required this.id,
    required this.sourceId,
    required this.method,
    required this.language,
    this.durationMs,
    this.modelName,
    this.sourceKind,
    this.isTimed,
  });

  final String id;
  final String sourceId;
  final String method;
  final String language;
  final int? durationMs;
  final String? modelName;
  final String? sourceKind;
  final bool? isTimed;

  factory TranscriptInfo.fromJson(Map<String, dynamic> json) {
    return TranscriptInfo(
      id: (json['id'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      method: (json['method'] ?? 'asr').toString(),
      language: (json['language'] ?? 'pt-BR').toString(),
      durationMs: _asInt(json['duration_ms'] ?? json['durationMs']),
      modelName: (json['model_name'] ?? json['modelName'])?.toString(),
      sourceKind: (json['source_kind'] ?? json['sourceKind'])?.toString(),
      isTimed: _asNullableBool(json['is_timed'] ?? json['isTimed']),
    );
  }
}

/// Segmento textual da transcrição (Tela 06).
class SegmentItem {
  const SegmentItem({
    required this.id,
    required this.transcriptId,
    required this.ordinal,
    required this.startMs,
    required this.endMs,
    required this.text,
    this.speaker,
  });

  final String id;
  final String transcriptId;
  final int ordinal;
  final int startMs;
  final int endMs;
  final String text;
  final String? speaker;

  String get formattedRange => formatMsRange(startMs, endMs);

  factory SegmentItem.fromJson(Map<String, dynamic> json) {
    return SegmentItem(
      id: (json['id'] ?? json['segment_id'] ?? '').toString(),
      transcriptId: (json['transcript_id'] ?? json['transcriptId'] ?? '')
          .toString(),
      ordinal: _asInt(json['ordinal']) ?? 0,
      startMs: _asInt(json['start_ms'] ?? json['startMs']) ?? 0,
      endMs: _asInt(json['end_ms'] ?? json['endMs']) ?? 0,
      text: (json['text'] ?? '').toString(),
      speaker: json['speaker']?.toString(),
    );
  }
}

/// Nota pessoal separada da prova original (Tela 05).
class NoteItem {
  const NoteItem({
    required this.id,
    required this.sourceId,
    required this.note,
    required this.createdAt,
    this.insightId,
  });

  final String id;
  final String sourceId;
  final String? insightId;
  final String note;
  final String createdAt;

  factory NoteItem.fromJson(Map<String, dynamic> json) {
    return NoteItem(
      id: (json['id'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      insightId: (json['insight_id'] ?? json['insightId'])?.toString(),
      note: (json['note'] ?? '').toString(),
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
    );
  }
}

/// Destaque manual ancorado em segmento da transcrição (Telas 05 e 06).
class HighlightItem {
  const HighlightItem({
    required this.id,
    required this.sourceId,
    required this.transcriptId,
    required this.segmentId,
    required this.startMs,
    required this.endMs,
    required this.formattedRange,
    required this.quote,
    required this.createdAt,
    this.note,
    this.sourceTitle,
    this.reviewStatus = 'active',
    this.reviewCount = 0,
    this.lastReviewedAt,
    this.nextReviewAt,
  });

  final String id;
  final String sourceId;
  final String? sourceTitle;
  final String transcriptId;
  final String segmentId;
  final int startMs;
  final int endMs;
  final String formattedRange;
  final String quote;
  final String? note;
  final String reviewStatus;
  final int reviewCount;
  final String? lastReviewedAt;
  final String? nextReviewAt;
  final String createdAt;

  factory HighlightItem.fromJson(Map<String, dynamic> json) {
    final startMs = _asInt(json['start_ms'] ?? json['startMs']) ?? 0;
    final endMs = _asInt(json['end_ms'] ?? json['endMs']) ?? startMs;
    final formatted = (json['formatted_range'] ?? json['formattedRange'])
        ?.toString();
    final rawNote = json['note']?.toString();
    final rawTitle = (json['source_title'] ?? json['sourceTitle'])
        ?.toString()
        .trim();
    return HighlightItem(
      id: (json['id'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      sourceTitle: (rawTitle != null && rawTitle.isNotEmpty) ? rawTitle : null,
      transcriptId: (json['transcript_id'] ?? json['transcriptId'] ?? '')
          .toString(),
      segmentId: (json['segment_id'] ?? json['segmentId'] ?? '').toString(),
      startMs: startMs,
      endMs: endMs,
      formattedRange: (formatted != null && formatted.isNotEmpty)
          ? formatted
          : formatMsRange(startMs, endMs),
      quote: (json['quote'] ?? '').toString(),
      note: (rawNote != null && rawNote.trim().isNotEmpty) ? rawNote : null,
      reviewStatus: (json['review_status'] ?? json['reviewStatus'] ?? 'active')
          .toString(),
      reviewCount: _asInt(json['review_count'] ?? json['reviewCount']) ?? 0,
      lastReviewedAt: (json['last_reviewed_at'] ?? json['lastReviewedAt'])
          ?.toString(),
      nextReviewAt: (json['next_review_at'] ?? json['nextReviewAt'])
          ?.toString(),
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
    );
  }
}

/// Página de destaques da biblioteca global (`GET /v1/highlights`).
class HighlightListPage {
  const HighlightListPage({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
  });

  final List<HighlightItem> items;
  final int total;
  final int limit;
  final int offset;

  factory HighlightListPage.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map<String, dynamic>>()
              .map(HighlightItem.fromJson)
              .toList(growable: false)
        : const <HighlightItem>[];
    return HighlightListPage(
      items: items,
      total: _asInt(json['total']) ?? items.length,
      limit: _asInt(json['limit']) ?? 50,
      offset: _asInt(json['offset']) ?? 0,
    );
  }
}

/// Resultado individual da busca na biblioteca (Tela 07).
class SearchHit {
  const SearchHit({
    required this.entityType,
    required this.entityId,
    required this.sourceId,
    required this.sourceTitle,
    required this.sourceLanguage,
    this.segmentId,
    this.startMs,
    this.endMs,
    this.formattedRange,
    required this.snippet,
    required this.text,
    required this.score,
    this.lensKey,
    this.kind,
  });

  final String entityType;
  final String entityId;
  final String sourceId;
  final String sourceTitle;
  final String sourceLanguage;
  final String? segmentId;
  final int? startMs;
  final int? endMs;
  final String? formattedRange;
  final String snippet;
  final String text;
  final double score;
  final String? lensKey;
  final String? kind;

  factory SearchHit.fromJson(Map<String, dynamic> json) {
    final startMs = _asInt(json['start_ms'] ?? json['startMs']);
    final endMs = _asInt(json['end_ms'] ?? json['endMs']);
    final rawFormatted = (json['formatted_range'] ?? json['formattedRange'])
        ?.toString();
    final formattedRange = (rawFormatted != null && rawFormatted.isNotEmpty)
        ? rawFormatted
        : (startMs != null && endMs != null
              ? formatMsRange(startMs, endMs)
              : null);
    final title = (json['title'] ?? '').toString();
    final snippet = (json['snippet'] ?? json['text'] ?? title).toString();
    final text =
        (json['text'] ?? json['body'] ?? (title.isNotEmpty ? title : snippet))
            .toString();
    return SearchHit(
      entityType: (json['entity_type'] ?? json['entityType'] ?? '').toString(),
      entityId: (json['entity_id'] ?? json['entityId'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      sourceTitle: (json['source_title'] ?? json['sourceTitle'] ?? '')
          .toString(),
      sourceLanguage: (json['source_language'] ?? json['sourceLanguage'] ?? '')
          .toString(),
      segmentId: (json['segment_id'] ?? json['segmentId'])?.toString(),
      startMs: startMs,
      endMs: endMs,
      formattedRange: formattedRange,
      snippet: snippet,
      text: text,
      score: _asDouble(json['score']) ?? 0.0,
      lensKey: (json['lens_key'] ?? json['lensKey'])?.toString(),
      kind: (json['kind'] ?? json['type'])?.toString(),
    );
  }
}

/// Resposta de busca FTS5/híbrida.
class SearchResponse {
  const SearchResponse({
    required this.hits,
    required this.searchMode,
    required this.total,
    this.warnings = const <String>[],
  });

  final List<SearchHit> hits;
  final String searchMode;
  final int total;
  final List<String> warnings;

  factory SearchResponse.fromJson(Map<String, dynamic> json) {
    final rawHits = json['hits'];
    final hits = rawHits is List
        ? rawHits
              .whereType<Map<String, dynamic>>()
              .map(SearchHit.fromJson)
              .toList(growable: false)
        : const <SearchHit>[];
    return SearchResponse(
      hits: hits,
      searchMode: (json['search_mode'] ?? json['searchMode'] ?? 'lexical')
          .toString(),
      total: _asInt(json['total']) ?? hits.length,
      warnings: _asStringList(json['warnings']),
    );
  }
}

/// Referência citada em uma resposta de Q&A (Tela 08).
class QaReference {
  const QaReference({
    required this.segmentId,
    required this.sourceId,
    required this.sourceTitle,
    required this.sourceLanguage,
    required this.startMs,
    required this.endMs,
    required this.formattedRange,
    required this.quote,
    required this.timestampPrecision,
  });

  final String segmentId;
  final String sourceId;
  final String sourceTitle;
  final String sourceLanguage;
  final int startMs;
  final int endMs;
  final String formattedRange;
  final String quote;
  final String timestampPrecision;

  factory QaReference.fromJson(Map<String, dynamic> json) {
    final startMs = _asInt(json['start_ms'] ?? json['startMs']) ?? 0;
    final endMs = _asInt(json['end_ms'] ?? json['endMs']) ?? startMs;
    final formatted = (json['formatted_range'] ?? json['formattedRange'])
        ?.toString();
    return QaReference(
      segmentId: (json['segment_id'] ?? json['segmentId'] ?? '').toString(),
      sourceId: (json['source_id'] ?? json['sourceId'] ?? '').toString(),
      sourceTitle: (json['source_title'] ?? json['sourceTitle'] ?? '')
          .toString(),
      sourceLanguage: (json['source_language'] ?? json['sourceLanguage'] ?? '')
          .toString(),
      startMs: startMs,
      endMs: endMs,
      formattedRange: (formatted != null && formatted.isNotEmpty)
          ? formatted
          : formatMsRange(startMs, endMs),
      quote: (json['quote'] ?? '').toString(),
      timestampPrecision:
          (json['timestamp_precision'] ??
                  json['timestampPrecision'] ??
                  'segment')
              .toString(),
    );
  }
}

/// Resposta de Q&A com citações verificadas contra o banco (Tela 08).
class QaResponse {
  const QaResponse({
    required this.sessionId,
    required this.messageId,
    required this.status,
    required this.answer,
    required this.references,
    required this.searchMode,
  });

  final String sessionId;
  final String messageId;
  final String status;
  final String answer;
  final List<QaReference> references;
  final String searchMode;

  factory QaResponse.fromJson(Map<String, dynamic> json) {
    final rawRefs = json['references'];
    final refs = rawRefs is List
        ? rawRefs
              .whereType<Map<String, dynamic>>()
              .map(QaReference.fromJson)
              .toList(growable: false)
        : const <QaReference>[];
    return QaResponse(
      sessionId: (json['session_id'] ?? json['sessionId'] ?? '').toString(),
      messageId: (json['message_id'] ?? json['messageId'] ?? '').toString(),
      status: (json['status'] ?? 'insufficient_evidence').toString(),
      answer: (json['answer'] ?? '').toString(),
      references: refs,
      searchMode: (json['search_mode'] ?? json['searchMode'] ?? 'lexical')
          .toString(),
    );
  }
}

/// Escopo persistido de uma sessão de Q&A (Tela 08).
class QaSessionScope {
  const QaSessionScope({
    this.sourceIds = const <String>[],
    this.collectionId,
    this.tagIds = const <String>[],
  });

  final List<String> sourceIds;
  final String? collectionId;
  final List<String> tagIds;

  factory QaSessionScope.fromJson(Map<String, dynamic> json) {
    final rawCol = (json['collection_id'] ?? json['collectionId'])
        ?.toString()
        .trim();
    return QaSessionScope(
      sourceIds: _asStringList(json['source_ids'] ?? json['sourceIds']),
      collectionId: (rawCol != null && rawCol.isNotEmpty) ? rawCol : null,
      tagIds: _asStringList(json['tag_ids'] ?? json['tagIds']),
    );
  }
}

/// Resumo de uma sessão persistida de Q&A (Tela 08).
class QaSessionSummary {
  const QaSessionSummary({
    required this.sessionId,
    required this.title,
    required this.scope,
    required this.messageCount,
    required this.createdAt,
    required this.updatedAt,
  });

  final String sessionId;
  final String title;
  final QaSessionScope scope;
  final int messageCount;
  final String createdAt;
  final String updatedAt;

  int get turnCount => (messageCount / 2).ceil();

  factory QaSessionSummary.fromJson(Map<String, dynamic> json) {
    final rawScope = json['scope'];
    return QaSessionSummary(
      sessionId: (json['session_id'] ?? json['sessionId'] ?? json['id'] ?? '')
          .toString(),
      title: (json['title'] ?? 'Nova conversa').toString(),
      scope: rawScope is Map<String, dynamic>
          ? QaSessionScope.fromJson(rawScope)
          : const QaSessionScope(),
      messageCount: _asInt(json['message_count'] ?? json['messageCount']) ?? 0,
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
      updatedAt: (json['updated_at'] ?? json['updatedAt'] ?? '').toString(),
    );
  }
}

/// Mensagem individual de uma sessão de Q&A (Tela 08).
class QaSessionMessage {
  const QaSessionMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.citations,
    required this.createdAt,
    this.status,
  });

  final String id;
  final String role;
  final String content;
  final List<QaReference> citations;
  final String? status;
  final String createdAt;

  factory QaSessionMessage.fromJson(Map<String, dynamic> json) {
    final rawCitations = json['references'] ?? json['citations'];
    final citations = rawCitations is List
        ? rawCitations
              .whereType<Map<String, dynamic>>()
              .map(QaReference.fromJson)
              .toList(growable: false)
        : const <QaReference>[];
    final rawStatus = json['status']?.toString().trim();
    return QaSessionMessage(
      id: (json['id'] ?? '').toString(),
      role: (json['role'] ?? '').toString(),
      content: (json['body'] ?? json['content'] ?? '').toString(),
      citations: citations,
      status: (rawStatus != null && rawStatus.isNotEmpty) ? rawStatus : null,
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
    );
  }
}

/// Detalhe completo de uma sessão de Q&A com histórico de mensagens (Tela 08).
class QaSessionDetail {
  const QaSessionDetail({
    required this.sessionId,
    required this.title,
    required this.scope,
    required this.createdAt,
    required this.updatedAt,
    required this.messages,
  });

  final String sessionId;
  final String title;
  final QaSessionScope scope;
  final String createdAt;
  final String updatedAt;
  final List<QaSessionMessage> messages;

  factory QaSessionDetail.fromJson(Map<String, dynamic> json) {
    final rawScope = json['scope'];
    final rawMessages = json['messages'];
    final messages = rawMessages is List
        ? rawMessages
              .whereType<Map<String, dynamic>>()
              .map(QaSessionMessage.fromJson)
              .toList(growable: false)
        : const <QaSessionMessage>[];
    return QaSessionDetail(
      sessionId: (json['session_id'] ?? json['sessionId'] ?? json['id'] ?? '')
          .toString(),
      title: (json['title'] ?? 'Nova conversa').toString(),
      scope: rawScope is Map<String, dynamic>
          ? QaSessionScope.fromJson(rawScope)
          : const QaSessionScope(),
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
      updatedAt: (json['updated_at'] ?? json['updatedAt'] ?? '').toString(),
      messages: messages,
    );
  }
}

/// Escopo de exportação em lote acionado a partir da Biblioteca (coleção, tag ou seleção).
class LibraryExportScope {
  const LibraryExportScope({
    this.scopeSourceIds,
    this.collectionId,
    this.collectionName,
    this.tagIds,
    this.tagLabels,
    this.label,
  });

  final List<String>? scopeSourceIds;
  final String? collectionId;
  final String? collectionName;
  final List<String>? tagIds;
  final List<String>? tagLabels;
  final String? label;

  String get displayTitle {
    final explicit = label?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final parts = <String>[];
    final col = collectionName?.trim();
    if (col != null && col.isNotEmpty) {
      parts.add('Coleção: $col');
    } else if (collectionId != null && collectionId!.trim().isNotEmpty) {
      parts.add('Coleção selecionada');
    }
    final tags = (tagLabels ?? tagIds ?? const <String>[])
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tags.isNotEmpty) {
      parts.add(tags.map((t) => t.startsWith('#') ? t : '#$t').join(', '));
    }
    if (parts.isNotEmpty) {
      if (scopeSourceIds != null && scopeSourceIds!.isNotEmpty) {
        parts.add(
          scopeSourceIds!.length == 1
              ? '1 fonte'
              : '${scopeSourceIds!.length} fontes',
        );
      }
      return parts.join(' • ');
    }
    final count = scopeSourceIds?.length ?? 0;
    if (count == 1) return '1 fonte selecionada';
    if (count > 1) return '$count fontes selecionadas';
    return 'Exportação em lote';
  }

  String get scopeKey {
    final ids = (scopeSourceIds ?? const <String>[]).join(',');
    final tags = (tagIds ?? const <String>[]).join(',');
    return 'bulk:${collectionId ?? ""}:$tags:$ids';
  }
}

/// Resultado da criação de exportação MD/TXT/JSON/SRT/ZIP (Tela 09).
class ExportResult {
  const ExportResult({
    required this.exportId,
    required this.format,
    required this.contentHash,
    required this.bytes,
    required this.includeTranscript,
    this.sourceCount = 1,
    this.archiveEntries = const <String>[],
    this.includeHighlights,
    this.includeNotes,
    this.subtitleOrigin,
    this.suggestedFilename,
    this.markdownPreset,
    this.includeFrontmatter,
    this.filenamePattern,
  });

  final String exportId;
  final String format;
  final String contentHash;
  final int bytes;
  final bool includeTranscript;
  final int sourceCount;
  final List<String> archiveEntries;
  final bool? includeHighlights;
  final bool? includeNotes;
  final String? subtitleOrigin;
  final String? suggestedFilename;
  final String? markdownPreset;
  final bool? includeFrontmatter;
  final String? filenamePattern;

  factory ExportResult.fromJson(Map<String, dynamic> json) {
    final rawFrontmatter =
        json['include_frontmatter'] ?? json['includeFrontmatter'];
    final rawHighlights =
        json['include_highlights'] ?? json['includeHighlights'];
    final rawNotes = json['include_notes'] ?? json['includeNotes'];
    final rawEntries = json['archive_entries'] ?? json['archiveEntries'];
    final entries = rawEntries is List
        ? rawEntries
              .map((entry) => entry.toString().trim())
              .where((entry) => entry.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final parsedCount = _asInt(json['source_count'] ?? json['sourceCount']);
    final fallbackCount = entries.isNotEmpty ? entries.length : 1;
    return ExportResult(
      exportId: (json['export_id'] ?? json['exportId'] ?? '').toString(),
      format: (json['format'] ?? 'md').toString(),
      contentHash: (json['content_hash'] ?? json['contentHash'] ?? '')
          .toString(),
      bytes: _asInt(json['bytes']) ?? 0,
      includeTranscript: _asBool(
        json['include_transcript'] ?? json['includeTranscript'],
      ),
      sourceCount: parsedCount ?? fallbackCount,
      archiveEntries: List<String>.unmodifiable(entries),
      includeHighlights: rawHighlights == null ? null : _asBool(rawHighlights),
      includeNotes: rawNotes == null ? null : _asBool(rawNotes),
      subtitleOrigin: (json['subtitle_origin'] ?? json['subtitleOrigin'])
          ?.toString(),
      suggestedFilename:
          (json['suggested_filename'] ?? json['suggestedFilename'])?.toString(),
      markdownPreset: (json['markdown_preset'] ?? json['markdownPreset'])
          ?.toString(),
      includeFrontmatter: rawFrontmatter == null
          ? null
          : _asBool(rawFrontmatter),
      filenamePattern: (json['filename_pattern'] ?? json['filenamePattern'])
          ?.toString(),
    );
  }
}

/// Resultado do teste de provedor LLM (Tela 10).
class ProviderTestResult {
  const ProviderTestResult({
    required this.profile,
    required this.status,
    required this.available,
    required this.remote,
    required this.message,
  });

  final String profile;
  final String status;
  final bool available;
  final bool remote;
  final String message;

  factory ProviderTestResult.fromJson(Map<String, dynamic> json) {
    return ProviderTestResult(
      profile: (json['profile'] ?? '').toString(),
      status: (json['status'] ?? 'unavailable').toString(),
      available: _asBool(json['available']),
      remote: _asBool(json['remote']),
      message: (json['message'] ?? '').toString(),
    );
  }
}

/// Metadados públicos de backup sem expor caminhos do servidor (Tela 10).
class BackupInfo {
  const BackupInfo({
    required this.backupId,
    required this.filename,
    required this.dbSha256,
    required this.bytes,
    required this.createdAt,
  });

  final String backupId;
  final String filename;
  final String dbSha256;
  final int bytes;
  final String createdAt;

  factory BackupInfo.fromJson(Map<String, dynamic> json) {
    return BackupInfo(
      backupId: (json['backup_id'] ?? json['backupId'] ?? '').toString(),
      filename: (json['filename'] ?? '').toString(),
      dbSha256: (json['db_sha256'] ?? json['dbSha256'] ?? '').toString(),
      bytes: _asInt(json['bytes']) ?? 0,
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
    );
  }
}

/// Registro público de sessão autenticada (Tela 10).
class SessionRecord {
  const SessionRecord({
    required this.id,
    required this.label,
    required this.createdAt,
    required this.expiresAt,
    this.revokedAt,
  });

  final String id;
  final String label;
  final String createdAt;
  final String expiresAt;
  final String? revokedAt;

  factory SessionRecord.fromJson(Map<String, dynamic> json) {
    return SessionRecord(
      id: (json['id'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      createdAt: (json['created_at'] ?? json['createdAt'] ?? '').toString(),
      expiresAt: (json['expires_at'] ?? json['expiresAt'] ?? '').toString(),
      revokedAt: (json['revoked_at'] ?? json['revokedAt'])?.toString(),
    );
  }
}

/// Código temporário de pareamento gerado para cliente remoto (Tela 10).
class PairingCodeInfo {
  const PairingCodeInfo({required this.code, required this.expiresAt});

  final String code;
  final String expiresAt;

  factory PairingCodeInfo.fromJson(Map<String, dynamic> json) {
    return PairingCodeInfo(
      code: (json['code'] ?? '').toString(),
      expiresAt: (json['expires_at'] ?? json['expiresAt'] ?? '').toString(),
    );
  }
}
