import 'dart:io';

import 'api_client.dart';
import 'http_transport.dart';
import 'models.dart';
import 'models_pr08.dart';

/// Contrato HTTP PR-08 para leitura de insights, transcrição, notas, busca, Q&A,
/// exportação e configurações.
abstract class DestiladorReadingApi {
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  });

  Future<List<TranscriptInfo>> listTranscripts(String sourceId);

  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  });

  Future<List<NoteItem>> listNotes(String sourceId);

  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  });

  Future<void> deleteNote(String noteId);

  Future<List<HighlightItem>> listHighlights(String sourceId);

  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  });

  Future<HighlightItem> updateHighlight(
    String highlightId, {
    String? note,
  }) async {
    throw const ApiException(
      501,
      'NOT_IMPLEMENTED',
      'Edição de destaque indisponível.',
    );
  }

  Future<void> deleteHighlight(String highlightId);

  Future<HighlightListPage> listAllHighlights({
    String? sourceId,
    String? collectionId,
    List<String>? tagIds,
    String? reviewStatus,
    int limit = 50,
    int offset = 0,
  }) async => HighlightListPage(
    items: const <HighlightItem>[],
    total: 0,
    limit: limit,
    offset: offset,
  );

  Future<List<HighlightItem>> listHighlightReviewQueue({
    int limit = 5,
    String? collectionId,
    List<String>? tagIds,
  }) async => const <HighlightItem>[];

  Future<HighlightItem> reviewHighlight(
    String highlightId,
    String action,
  ) async {
    throw const ApiException(501, 'NOT_IMPLEMENTED', 'Revisão indisponível.');
  }

  Future<List<int>?> fetchSourceMediaBytes(String sourceId);

  Future<bool> hasSourceMedia(String sourceId) async => false;

  Future<File?> downloadSourceMediaToFile(
    String sourceId,
    File destination,
  ) async => null;

  Future<SearchResponse> searchLibrary({
    required String query,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? language,
    String? lensId,
    String? kind,
    int limit = 20,
    bool vectorEnabled = false,
  });

  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  });

  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async => const <QaSessionSummary>[];

  Future<QaSessionDetail> getQaSession(String sessionId);

  Future<void> deleteQaSession(String sessionId);

  Future<ExportResult> createExport({
    String? sourceId,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String format = 'md',
    bool includeTranscript = false,
    bool includeTimestamps = true,
    bool includeInsights = true,
    bool includeHighlights = true,
    bool includeNotes = true,
    String? markdownPreset,
    bool? includeFrontmatter,
    String? filenamePattern,
  });

  Future<List<int>> downloadExportBytes(String exportId);

  Future<Map<String, dynamic>> getSettings();

  Future<Map<String, dynamic>> patchSettings(Map<String, dynamic> updates);

  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  });

  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

  Future<BackupInfo> createBackup();

  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  });

  Future<List<SessionRecord>> listSessions();

  Future<void> revokeSession(String sessionId);

  Future<PairingCodeInfo> createPairingCode();
}

/// Contrato opcional de download de exportação em streaming direto para arquivo.
abstract class DestiladorStreamingExportApi {
  Future<File> downloadExportToFile(String exportId, File destination);
}

/// Implementação HTTP usando `dart:io` `HttpClient` reutilizando `baseUrl` e
/// `token` do [HttpDestiladorApiClient] (sempre no header `Authorization: Bearer`).
class HttpDestiladorReadingApi
    implements DestiladorReadingApi, DestiladorStreamingExportApi {
  HttpDestiladorReadingApi(this.baseClient, {HttpClient? httpClient})
    : _ownsTransport = httpClient != null,
      _transport = httpClient != null
          ? DestiladorHttpTransport(
              baseUrlProvider: () => baseClient.baseUrl,
              tokenProvider: () => baseClient.token,
              timeout: baseClient.timeout,
              httpClient: httpClient,
            )
          : baseClient.transport;

  final HttpDestiladorApiClient baseClient;
  final bool _ownsTransport;
  final DestiladorHttpTransport _transport;

  Future<dynamic> _sendJson(
    String method,
    String path, {
    Map<String, Object?>? query,
    Map<String, dynamic>? body,
  }) {
    return _transport.sendJson(method, path, query: query, body: body);
  }

  Future<List<int>> _sendBytes(String method, String path) {
    return _transport.sendBytes(method, path);
  }

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async {
    final res = await _sendJson(
      'GET',
      '/v1/sources/$sourceId/insights',
      query: <String, String?>{'lens_id': lensId, 'kind': kind},
    );
    if (res is Map<String, dynamic>) {
      return SourceInsightsResponse.fromJson(res);
    }
    return SourceInsightsResponse(
      sourceId: sourceId,
      items: const <InsightItem>[],
      relevanceMap: const <RelevanceBucket>[],
    );
  }

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async {
    final res = await _sendJson('GET', '/v1/sources/$sourceId/transcripts');
    if (res is Map<String, dynamic> && res['items'] is List) {
      final topSourceKind = res['source_kind'] ?? res['sourceKind'];
      final topIsTimed = res['is_timed'] ?? res['isTimed'];
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map((raw) {
            if ((raw.containsKey('source_kind') ||
                    raw.containsKey('sourceKind')) &&
                (raw.containsKey('is_timed') || raw.containsKey('isTimed'))) {
              return TranscriptInfo.fromJson(raw);
            }
            return TranscriptInfo.fromJson(<String, dynamic>{
              'source_kind': ?topSourceKind,
              'is_timed': ?topIsTimed,
              ...raw,
            });
          })
          .toList(growable: false);
    }
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(TranscriptInfo.fromJson)
          .toList(growable: false);
    }
    return const <TranscriptInfo>[];
  }

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async {
    const int maxPages = 20;
    final items = <SegmentItem>[];
    String? cursor;

    for (var page = 0; page < maxPages; page++) {
      final res = await _sendJson(
        'GET',
        '/v1/transcripts/$transcriptId/segments',
        query: <String, String?>{
          'limit': '200',
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          'q': q,
          if (fromMs != null) 'from_ms': fromMs.toString(),
          if (toMs != null) 'to_ms': toMs.toString(),
        },
      );
      if (res is Map<String, dynamic> && res['items'] is List) {
        items.addAll(
          (res['items'] as List).whereType<Map<String, dynamic>>().map(
            SegmentItem.fromJson,
          ),
        );
        final next = res['next_cursor']?.toString().trim();
        if (next == null || next.isEmpty || next == cursor) {
          break;
        }
        cursor = next;
      } else if (res is List) {
        items.addAll(
          res.whereType<Map<String, dynamic>>().map(SegmentItem.fromJson),
        );
        break;
      } else {
        break;
      }
    }
    return List<SegmentItem>.unmodifiable(items);
  }

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async {
    final res = await _sendJson('GET', '/v1/sources/$sourceId/notes');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(NoteItem.fromJson)
          .toList(growable: false);
    }
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(NoteItem.fromJson)
          .toList(growable: false);
    }
    return const <NoteItem>[];
  }

  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/sources/$sourceId/notes',
      body: <String, dynamic>{
        'note': note.trim(),
        if (insightId != null && insightId.trim().isNotEmpty)
          'insight_id': insightId.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return NoteItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<void> deleteNote(String noteId) async {
    await _sendJson('DELETE', '/v1/notes/$noteId');
  }

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async {
    final res = await _sendJson('GET', '/v1/sources/$sourceId/highlights');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(HighlightItem.fromJson)
          .toList(growable: false);
    }
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(HighlightItem.fromJson)
          .toList(growable: false);
    }
    return const <HighlightItem>[];
  }

  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/sources/$sourceId/highlights',
      body: <String, dynamic>{
        'segment_id': segmentId.trim(),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (quote != null && quote.trim().isNotEmpty) 'quote': quote.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return HighlightItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<HighlightItem> updateHighlight(
    String highlightId, {
    String? note,
  }) async {
    final trimmed = note?.trim();
    final res = await _sendJson(
      'PATCH',
      '/v1/highlights/$highlightId',
      body: <String, dynamic>{
        'note': (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      },
    );
    if (res is Map<String, dynamic>) {
      return HighlightItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<void> deleteHighlight(String highlightId) async {
    await _sendJson('DELETE', '/v1/highlights/$highlightId');
  }

  @override
  Future<HighlightListPage> listAllHighlights({
    String? sourceId,
    String? collectionId,
    List<String>? tagIds,
    String? reviewStatus,
    int limit = 50,
    int offset = 0,
  }) async {
    final cleanedTags = tagIds
        ?.map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final res = await _sendJson(
      'GET',
      '/v1/highlights',
      query: <String, Object?>{
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'source_id': sourceId.trim(),
        if (collectionId != null && collectionId.trim().isNotEmpty)
          'collection_id': collectionId.trim(),
        if (cleanedTags != null && cleanedTags.isNotEmpty)
          'tag_ids': cleanedTags,
        if (reviewStatus != null && reviewStatus.trim().isNotEmpty)
          'review_status': reviewStatus.trim().toLowerCase(),
        'limit': limit.toString(),
        'offset': offset.toString(),
      },
    );
    if (res is Map<String, dynamic>) {
      return HighlightListPage.fromJson(res);
    }
    return HighlightListPage(
      items: const <HighlightItem>[],
      total: 0,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<List<HighlightItem>> listHighlightReviewQueue({
    int limit = 5,
    String? collectionId,
    List<String>? tagIds,
  }) async {
    final cleanedTags = tagIds
        ?.map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final res = await _sendJson(
      'GET',
      '/v1/highlights/review',
      query: <String, Object?>{
        'limit': limit.toString(),
        if (collectionId != null && collectionId.trim().isNotEmpty)
          'collection_id': collectionId.trim(),
        if (cleanedTags != null && cleanedTags.isNotEmpty)
          'tag_ids': cleanedTags,
      },
    );
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(HighlightItem.fromJson)
          .toList(growable: false);
    }
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(HighlightItem.fromJson)
          .toList(growable: false);
    }
    return const <HighlightItem>[];
  }

  @override
  Future<HighlightItem> reviewHighlight(
    String highlightId,
    String action,
  ) async {
    final res = await _sendJson(
      'POST',
      '/v1/highlights/$highlightId/review',
      body: <String, dynamic>{'action': action.trim().toLowerCase()},
    );
    if (res is Map<String, dynamic>) {
      return HighlightItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) async {
    try {
      return await _sendBytes('GET', '/v1/sources/$sourceId/media');
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<bool> hasSourceMedia(String sourceId) {
    return _transport.sendHead('/v1/sources/$sourceId/media');
  }

  @override
  Future<File?> downloadSourceMediaToFile(String sourceId, File destination) {
    return _transport.downloadToFile(
      '/v1/sources/$sourceId/media',
      destination,
    );
  }

  @override
  Future<SearchResponse> searchLibrary({
    required String query,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? language,
    String? lensId,
    String? kind,
    int limit = 20,
    bool vectorEnabled = false,
  }) async {
    final filters = <String, dynamic>{
      if (language != null && language.trim().isNotEmpty)
        'language': language.trim(),
      if (lensId != null && lensId.trim().isNotEmpty) 'lens_id': lensId.trim(),
      if (kind != null && kind.trim().isNotEmpty) 'kind': kind.trim(),
    };
    final res = await _sendJson(
      'POST',
      '/v1/search',
      body: <String, dynamic>{
        'query': query,
        'scope_source_ids': ?scopeSourceIds,
        if (collectionId != null && collectionId.trim().isNotEmpty)
          'collection_id': collectionId.trim(),
        if (tagIds != null && tagIds.isNotEmpty) 'tag_ids': tagIds,
        if (filters.isNotEmpty) 'filters': filters,
        'limit': limit,
        'vector_enabled': vectorEnabled,
      },
    );
    if (res is Map<String, dynamic>) {
      return SearchResponse.fromJson(res);
    }
    return const SearchResponse(
      hits: <SearchHit>[],
      searchMode: 'lexical',
      total: 0,
    );
  }

  @override
  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/qa',
      body: <String, dynamic>{
        'question': question,
        'scope_source_ids': ?scopeSourceIds,
        if (collectionId != null && collectionId.trim().isNotEmpty)
          'collection_id': collectionId.trim(),
        if (tagIds != null && tagIds.isNotEmpty) 'tag_ids': tagIds,
        if (sessionId != null && sessionId.trim().isNotEmpty)
          'session_id': sessionId.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return QaResponse.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async {
    final res = await _sendJson(
      'GET',
      '/v1/qa/sessions',
      query: <String, String?>{
        'limit': limit.toString(),
        'offset': offset.toString(),
      },
    );
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(QaSessionSummary.fromJson)
          .toList(growable: false);
    }
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(QaSessionSummary.fromJson)
          .toList(growable: false);
    }
    return const <QaSessionSummary>[];
  }

  @override
  Future<QaSessionDetail> getQaSession(String sessionId) async {
    final res = await _sendJson('GET', '/v1/qa/sessions/$sessionId');
    if (res is Map<String, dynamic>) {
      return QaSessionDetail.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<void> deleteQaSession(String sessionId) async {
    await _sendJson('DELETE', '/v1/qa/sessions/$sessionId');
  }

  @override
  Future<ExportResult> createExport({
    String? sourceId,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String format = 'md',
    bool includeTranscript = false,
    bool includeTimestamps = true,
    bool includeInsights = true,
    bool includeHighlights = true,
    bool includeNotes = true,
    String? markdownPreset,
    bool? includeFrontmatter,
    String? filenamePattern,
  }) async {
    final cleanedTags = tagIds
        ?.map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final res = await _sendJson(
      'POST',
      '/v1/exports',
      body: <String, dynamic>{
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'source_id': sourceId.trim(),
        'scope_source_ids': ?scopeSourceIds,
        if (collectionId != null && collectionId.trim().isNotEmpty)
          'collection_id': collectionId.trim(),
        if (cleanedTags != null && cleanedTags.isNotEmpty)
          'tag_ids': cleanedTags,
        'format': format,
        'include_transcript': includeTranscript,
        'include_timestamps': includeTimestamps,
        'include_insights': includeInsights,
        'include_highlights': includeHighlights,
        'include_notes': includeNotes,
        if (markdownPreset != null && markdownPreset.trim().isNotEmpty)
          'markdown_preset': markdownPreset.trim(),
        'include_frontmatter': ?includeFrontmatter,
        if (filenamePattern != null && filenamePattern.trim().isNotEmpty)
          'filename_pattern': filenamePattern.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return ExportResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<List<int>> downloadExportBytes(String exportId) {
    return _sendBytes('GET', '/v1/exports/$exportId/download');
  }

  @override
  Future<File> downloadExportToFile(String exportId, File destination) async {
    final downloaded = await _transport.downloadToFile(
      '/v1/exports/$exportId/download',
      destination,
    );
    if (downloaded == null) {
      throw const ApiException(
        404,
        'NOT_FOUND',
        'Exportação não encontrada para download.',
      );
    }
    return downloaded;
  }

  @override
  Future<Map<String, dynamic>> getSettings() async {
    final res = await _sendJson('GET', '/v1/settings');
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async {
    final res = await _sendJson('PATCH', '/v1/settings', body: updates);
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  @override
  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/providers/test',
      body: <String, dynamic>{
        'profile': profile,
        if (baseUrl != null && baseUrl.trim().isNotEmpty)
          'base_url': baseUrl.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (apiKey != null && apiKey.trim().isNotEmpty)
          'api_key': apiKey.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return ProviderTestResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<List<BackupInfo>> listBackups() async {
    final res = await _sendJson('GET', '/v1/backups');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(BackupInfo.fromJson)
          .toList(growable: false);
    }
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(BackupInfo.fromJson)
          .toList(growable: false);
    }
    return const <BackupInfo>[];
  }

  @override
  Future<BackupInfo> createBackup() async {
    final res = await _sendJson('POST', '/v1/backups');
    if (res is Map<String, dynamic>) {
      return BackupInfo.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/backups/restore',
      body: <String, dynamic>{
        'filename': filename.trim(),
        if (expectedSha256 != null && expectedSha256.trim().isNotEmpty)
          'expected_sha256': expectedSha256.trim(),
      },
    );
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  @override
  Future<List<SessionRecord>> listSessions() async {
    final res = await _sendJson('GET', '/v1/auth/sessions');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(SessionRecord.fromJson)
          .toList(growable: false);
    }
    return const <SessionRecord>[];
  }

  @override
  Future<void> revokeSession(String sessionId) async {
    await _sendJson('DELETE', '/v1/auth/sessions/$sessionId');
  }

  @override
  Future<PairingCodeInfo> createPairingCode() async {
    final res = await _sendJson('POST', '/v1/auth/pairing/code');
    if (res is Map<String, dynamic>) {
      return PairingCodeInfo.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  void close() {
    if (_ownsTransport) {
      _transport.close(force: true);
    }
  }
}
