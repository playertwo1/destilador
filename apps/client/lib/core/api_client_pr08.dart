import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'api_client.dart';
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

  Future<void> deleteHighlight(String highlightId);

  Future<List<int>?> fetchSourceMediaBytes(String sourceId);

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

  Future<ExportResult> createExport({
    String? sourceId,
    List<String>? scopeSourceIds,
    String format = 'md',
    bool includeTranscript = false,
    bool includeTimestamps = true,
    bool includeInsights = true,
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
  });

  Future<BackupInfo> createBackup();

  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  });

  Future<List<SessionRecord>> listSessions();

  Future<void> revokeSession(String sessionId);

  Future<PairingCodeInfo> createPairingCode();
}

/// Implementação HTTP usando `dart:io` `HttpClient` reutilizando `baseUrl` e
/// `token` do [HttpDestiladorApiClient] (sempre no header `Authorization: Bearer`).
class HttpDestiladorReadingApi implements DestiladorReadingApi {
  HttpDestiladorReadingApi(
    this.baseClient, {
    HttpClient? httpClient,
  }) : _httpClient = httpClient ?? HttpClient();

  final HttpDestiladorApiClient baseClient;
  final HttpClient _httpClient;

  Uri _buildUri(String path, [Map<String, String?>? query]) {
    final base = baseClient.baseUrl;
    final normalizedBase =
        base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$normalizedBase$cleanPath');
    if (query == null) return uri;
    final filtered = <String, String>{};
    for (final entry in query.entries) {
      final value = entry.value?.trim();
      if (value != null && value.isNotEmpty) {
        filtered[entry.key] = value;
      }
    }
    if (filtered.isEmpty) return uri;
    return uri.replace(queryParameters: filtered);
  }

  void _applyHeaders(
    HttpClientRequest request, {
    bool json = true,
    String accept = 'application/json',
  }) {
    request.headers.set(HttpHeaders.acceptHeader, accept);
    if (json) {
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
    }
    final tok = baseClient.token?.trim();
    if (tok != null && tok.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $tok');
    }
  }

  dynamic _tryDecode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  ApiException _parseError(int statusCode, dynamic decoded, String raw) {
    if (decoded is Map<String, dynamic>) {
      final errorObj = decoded['error'];
      if (errorObj is Map<String, dynamic>) {
        return ApiException(
          statusCode,
          (errorObj['code'] ?? 'HTTP_$statusCode').toString(),
          (errorObj['message'] ?? 'Erro HTTP $statusCode.').toString(),
          retryable: errorObj['retryable'] == true,
          requestId: errorObj['request_id']?.toString(),
        );
      }
      final detail = decoded['detail']?.toString();
      if (detail != null && detail.isNotEmpty) {
        return ApiException(statusCode, 'HTTP_$statusCode', detail);
      }
    }
    final fallback =
        raw.trim().isNotEmpty ? raw.trim() : 'Erro HTTP $statusCode.';
    return ApiException(statusCode, 'HTTP_$statusCode', fallback);
  }

  Future<dynamic> _sendJson(
    String method,
    String path, {
    Map<String, String?>? query,
    Map<String, dynamic>? body,
  }) async {
    HttpClientResponse response;
    try {
      final uri = _buildUri(path, query);
      final request =
          await _httpClient.openUrl(method, uri).timeout(baseClient.timeout);
      _applyHeaders(request, json: body != null);
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      response = await request.close().timeout(baseClient.timeout);
    } on SocketException catch (e) {
      throw ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local: ${e.message}',
        retryable: true,
      );
    } on HttpException catch (e) {
      throw ApiException(
        0,
        'HTTP_ERROR',
        'Falha de comunicação com o motor local: ${e.message}',
        retryable: true,
      );
    } on Exception catch (e) {
      throw ApiException(
        0,
        'NETWORK_ERROR',
        'Não foi possível contatar o motor local: $e',
        retryable: true,
      );
    }

    final raw = await response
        .transform(utf8.decoder)
        .join()
        .timeout(baseClient.timeout);
    final decoded = _tryDecode(raw);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }
    throw _parseError(response.statusCode, decoded, raw);
  }

  Future<List<int>> _sendBytes(String method, String path) async {
    HttpClientResponse response;
    try {
      final uri = _buildUri(path);
      final request =
          await _httpClient.openUrl(method, uri).timeout(baseClient.timeout);
      _applyHeaders(request, json: false, accept: '*/*');
      response = await request.close().timeout(baseClient.timeout);
    } on SocketException catch (e) {
      throw ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local: ${e.message}',
        retryable: true,
      );
    } on HttpException catch (e) {
      throw ApiException(
        0,
        'HTTP_ERROR',
        'Falha de comunicação com o motor local: ${e.message}',
        retryable: true,
      );
    } on Exception catch (e) {
      throw ApiException(
        0,
        'NETWORK_ERROR',
        'Não foi possível contatar o motor local: $e',
        retryable: true,
      );
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(baseClient.timeout)) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return bytes;
    }
    final raw = utf8.decode(bytes, allowMalformed: true);
    throw _parseError(response.statusCode, _tryDecode(raw), raw);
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
      query: <String, String?>{
        'lens_id': lensId,
        'kind': kind,
      },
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
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(TranscriptInfo.fromJson)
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
          (res['items'] as List)
              .whereType<Map<String, dynamic>>()
              .map(SegmentItem.fromJson),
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
  Future<void> deleteHighlight(String highlightId) async {
    await _sendJson('DELETE', '/v1/highlights/$highlightId');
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
  Future<ExportResult> createExport({
    String? sourceId,
    List<String>? scopeSourceIds,
    String format = 'md',
    bool includeTranscript = false,
    bool includeTimestamps = true,
    bool includeInsights = true,
    String? markdownPreset,
    bool? includeFrontmatter,
    String? filenamePattern,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/exports',
      body: <String, dynamic>{
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'source_id': sourceId.trim(),
        'scope_source_ids': ?scopeSourceIds,
        'format': format,
        'include_transcript': includeTranscript,
        'include_timestamps': includeTimestamps,
        'include_insights': includeInsights,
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
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/providers/test',
      body: <String, dynamic>{
        'profile': profile,
        if (baseUrl != null && baseUrl.trim().isNotEmpty)
          'base_url': baseUrl.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return ProviderTestResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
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
    _httpClient.close(force: true);
  }
}
