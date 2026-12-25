import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

/// Contrato do cliente HTTP v1 do Destilador.
abstract class DestiladorApiClient {
  Future<Map<String, dynamic>> health();

  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  });

  Future<void> deleteSource(String sourceId);

  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  });

  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  });

  Future<UploadResult> uploadFile({
    required String filePath,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    List<int>? bytes,
    String? filename,
  });

  Future<BatchImportResult> uploadFilesBatch({
    required List<String> filePaths,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  });

  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  });

  Future<BatchImportResult> createUrlSourcesBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    int maxEpisodes = 10,
    bool expandRss = true,
  });

  Future<List<LensItem>> listLenses();

  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  });

  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  });

  Future<BatchDistillResult> startDistillBatch({
    required List<String> sourceIds,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  });

  Future<JobStatus> getJob(String jobId);

  Future<JobStatus> cancelJob(String jobId);

  Future<JobStatus> retryJob(String jobId);

  Future<String> exchangePairingCode(String code, String deviceName);
}

/// Contrato opcional de coleções salvas e tags leves.
abstract class DestiladorCollectionsApi {
  Future<List<CollectionItem>> listCollections();

  Future<CollectionItem> createCollection({
    required String name,
    String description = '',
  });

  Future<CollectionItem> renameCollection(
    String collectionId, {
    required String name,
    String? description,
  });

  Future<void> deleteCollection(String collectionId);

  Future<void> attachSourcesToCollection(
    String collectionId,
    List<String> sourceIds,
  );

  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  );

  Future<List<TagItem>> listTags();

  Future<TagItem> createTag({required String name});

  Future<TagItem> renameTag(String tagId, {required String name});

  Future<void> deleteTag(String tagId);

  Future<void> attachSourcesToTag(String tagId, List<String> sourceIds);

  Future<void> detachSourcesFromTag(String tagId, List<String> sourceIds);
}

/// Implementação usando `dart:io` `HttpClient` sem dependências extras.
///
/// Autenticação sempre no header `Authorization: Bearer <token>` (nunca em
/// query string).
class HttpDestiladorApiClient
    implements DestiladorApiClient, DestiladorCollectionsApi {
  HttpDestiladorApiClient({
    String baseUrl = 'http://127.0.0.1:8765',
    String? token,
    this.timeout = const Duration(seconds: 20),
    HttpClient? httpClient,
  })  : _baseUrl = baseUrl, // ignore: prefer_initializing_formals
        _token = token, // ignore: prefer_initializing_formals
        _httpClient = httpClient ?? HttpClient();

  String _baseUrl;
  String? _token;
  final Duration timeout;
  final HttpClient _httpClient;

  String get baseUrl => _baseUrl;
  String? get token => _token;

  void setBaseUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isNotEmpty) {
      _baseUrl = trimmed;
    }
  }

  void setToken(String? token) {
    final trimmed = token?.trim();
    _token = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  Uri _buildUri(String path, [Map<String, String?>? query]) {
    final normalizedBase = _baseUrl.endsWith('/')
        ? _baseUrl.substring(0, _baseUrl.length - 1)
        : _baseUrl;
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

  void _applyHeaders(HttpClientRequest request, {bool json = true}) {
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (json) {
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
    }
    final tok = _token?.trim();
    if (tok != null && tok.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $tok');
    }
  }

  Future<dynamic> _sendJson(
    String method,
    String path, {
    Map<String, String?>? query,
    Map<String, dynamic>? body,
    Map<String, String>? extraHeaders,
  }) async {
    HttpClientResponse response;
    try {
      final uri = _buildUri(path, query);
      final request = await _httpClient.openUrl(method, uri).timeout(timeout);
      _applyHeaders(request, json: body != null);
      extraHeaders?.forEach(request.headers.set);
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      response = await request.close().timeout(timeout);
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

    final raw = await response.transform(utf8.decoder).join().timeout(timeout);
    final decoded = _tryDecode(raw);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }
    throw _parseError(response.statusCode, decoded, raw);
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
      final existingSourceId = decoded['existing_source_id']?.toString();
      if (errorObj is Map<String, dynamic>) {
        return ApiException(
          statusCode,
          (errorObj['code'] ?? 'HTTP_$statusCode').toString(),
          (errorObj['message'] ?? 'Erro HTTP $statusCode.').toString(),
          retryable: errorObj['retryable'] == true,
          requestId: errorObj['request_id']?.toString(),
          existingSourceId: existingSourceId,
        );
      }
      final detail = decoded['detail']?.toString();
      if (detail != null && detail.isNotEmpty) {
        return ApiException(
          statusCode,
          'HTTP_$statusCode',
          detail,
          existingSourceId: existingSourceId,
        );
      }
    }
    final fallback = raw.trim().isNotEmpty ? raw.trim() : 'Erro HTTP $statusCode.';
    return ApiException(statusCode, 'HTTP_$statusCode', fallback);
  }

  @override
  Future<Map<String, dynamic>> health() async {
    final res = await _sendJson('GET', '/v1/health');
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async {
    const int maxPages = 25;
    const int maxSources = 500;
    final items = <SourceItem>[];
    String? cursor;

    for (var page = 0; page < maxPages; page++) {
      final res = await _sendJson(
        'GET',
        '/v1/sources',
        query: <String, String?>{
          'q': q,
          'language': language,
          'status': status,
          'lens': lens,
          'collection_id': collectionId,
          'tag': tag,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
      );
      if (res is Map<String, dynamic> && res['items'] is List) {
        final pageItems = (res['items'] as List)
            .whereType<Map<String, dynamic>>()
            .map(SourceItem.fromJson);
        for (final item in pageItems) {
          items.add(item);
          if (items.length >= maxSources) {
            return List<SourceItem>.unmodifiable(items);
          }
        }
        final next = res['next_cursor']?.toString().trim();
        if (next == null || next.isEmpty || next == cursor) {
          break;
        }
        cursor = next;
      } else if (res is List) {
        items.addAll(
          res.whereType<Map<String, dynamic>>().map(SourceItem.fromJson),
        );
        break;
      } else {
        break;
      }
    }
    return List<SourceItem>.unmodifiable(items);
  }

  @override
  Future<void> deleteSource(String sourceId) async {
    await _sendJson('DELETE', '/v1/sources/$sourceId');
  }

  @override
  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  }) async {
    final payload = <String, dynamic>{
      'kind': kind,
      'language': language,
      'permission_confirmed': permissionConfirmed,
    };
    if (filename != null && filename.isNotEmpty) {
      payload['filename'] = filename;
    }
    if (sizeBytes != null) {
      payload['size_bytes'] = sizeBytes;
    }
    if (url != null && url.isNotEmpty) {
      payload['url'] = url;
    }
    final res = await _sendJson('POST', '/v1/sources/preflight', body: payload);
    if (res is Map<String, dynamic>) {
      return PreflightResult.fromJson(res);
    }
    return const PreflightResult(supported: false, requiresAsr: false);
  }

  @override
  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/sources/preflight/batch',
      body: <String, dynamic>{
        'items': items,
        'language': language,
        'permission_confirmed': permissionConfirmed,
      },
    );
    if (res is Map<String, dynamic>) {
      return BatchPreflightResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<UploadResult> uploadFile({
    required String filePath,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    List<int>? bytes,
    String? filename,
  }) async {
    final resolvedBytes = bytes ?? await File(filePath).readAsBytes();
    final resolvedName =
        filename ?? filePath.split(RegExp(r'[/\\]')).last;
    final boundary = '----destilador-${DateTime.now().microsecondsSinceEpoch}';

    final uri = _buildUri('/v1/sources/upload');
    HttpClientResponse response;
    try {
      final request = await _httpClient.openUrl('POST', uri).timeout(timeout);
      _applyHeaders(request, json: false);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );

      final builder = BytesBuilder(copy: false);
      void addField(String name, String value) {
        builder.add(utf8.encode('--$boundary\r\n'));
        builder.add(
          utf8.encode('Content-Disposition: form-data; name="$name"\r\n\r\n'),
        );
        builder.add(utf8.encode('$value\r\n'));
      }

      addField('title', title);
      addField('language', language);
      addField('permission_basis', permissionBasis);
      addField('permission_confirmed', permissionConfirmed ? 'true' : 'false');

      builder.add(utf8.encode('--$boundary\r\n'));
      builder.add(utf8.encode(
        'Content-Disposition: form-data; name="file"; filename="$resolvedName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ));
      builder.add(resolvedBytes);
      builder.add(utf8.encode('\r\n--$boundary--\r\n'));

      final payloadBytes = builder.takeBytes();
      request.contentLength = payloadBytes.length;
      request.add(payloadBytes);
      response = await request.close().timeout(timeout);
    } on SocketException catch (e) {
      throw ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local: ${e.message}',
        retryable: true,
      );
    } on Exception catch (e) {
      throw ApiException(
        0,
        'NETWORK_ERROR',
        'Falha ao enviar arquivo: $e',
        retryable: true,
      );
    }

    final raw = await response.transform(utf8.decoder).join().timeout(timeout);
    final decoded = _tryDecode(raw);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (decoded is Map<String, dynamic>) {
        return UploadResult.fromJson(decoded);
      }
      throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
    }
    throw _parseError(response.statusCode, decoded, raw);
  }

  @override
  Future<BatchImportResult> uploadFilesBatch({
    required List<String> filePaths,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    final boundary = '----destilador-batch-${DateTime.now().microsecondsSinceEpoch}';
    final uri = _buildUri('/v1/sources/upload/batch');
    HttpClientResponse response;
    try {
      final request = await _httpClient.openUrl('POST', uri).timeout(timeout);
      _applyHeaders(request, json: false);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );

      final builder = BytesBuilder(copy: false);
      void addField(String name, String value) {
        builder.add(utf8.encode('--$boundary\r\n'));
        builder.add(
          utf8.encode('Content-Disposition: form-data; name="$name"\r\n\r\n'),
        );
        builder.add(utf8.encode('$value\r\n'));
      }

      addField('language', language);
      addField('permission_basis', permissionBasis);
      addField('permission_confirmed', permissionConfirmed ? 'true' : 'false');
      if (titles != null) {
        for (final t in titles) {
          addField('titles', t);
        }
      }

      for (final filePath in filePaths) {
        final resolvedBytes = await File(filePath).readAsBytes();
        final resolvedName = filePath.split(RegExp(r'[/\\]')).last;
        builder.add(utf8.encode('--$boundary\r\n'));
        builder.add(
          utf8.encode(
            'Content-Disposition: form-data; name="files"; filename="$resolvedName"\r\n'
            'Content-Type: application/octet-stream\r\n\r\n',
          ),
        );
        builder.add(resolvedBytes);
        builder.add(utf8.encode('\r\n'));
      }
      builder.add(utf8.encode('--$boundary--\r\n'));

      final payloadBytes = builder.takeBytes();
      request.contentLength = payloadBytes.length;
      request.add(payloadBytes);
      response = await request.close().timeout(timeout);
    } on SocketException catch (e) {
      throw ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local: ${e.message}',
        retryable: true,
      );
    } on Exception catch (e) {
      throw ApiException(
        0,
        'NETWORK_ERROR',
        'Falha ao enviar lote de arquivos: $e',
        retryable: true,
      );
    }

    final raw = await response.transform(utf8.decoder).join().timeout(timeout);
    final decoded = _tryDecode(raw);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (decoded is Map<String, dynamic>) {
        return BatchImportResult.fromJson(decoded);
      }
      throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
    }
    throw _parseError(response.statusCode, decoded, raw);
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/sources',
      body: <String, dynamic>{
        'kind': kind,
        'url': url,
        'title': title,
        'language': language,
        'permission_basis': permissionBasis,
        'permission_confirmed': permissionConfirmed,
      },
    );
    if (res is Map<String, dynamic>) {
      return SourceItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<BatchImportResult> createUrlSourcesBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    int maxEpisodes = 10,
    bool expandRss = true,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/sources/batch',
      body: <String, dynamic>{
        'items': items,
        'language': language,
        'permission_basis': permissionBasis,
        'permission_confirmed': permissionConfirmed,
        'max_episodes': maxEpisodes,
        'expand_rss': expandRss,
      },
    );
    if (res is Map<String, dynamic>) {
      return BatchImportResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<List<LensItem>> listLenses() async {
    final res = await _sendJson('GET', '/v1/lenses');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(LensItem.fromJson)
          .toList(growable: false);
    }
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(LensItem.fromJson)
          .toList(growable: false);
    }
    return const <LensItem>[];
  }

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/lenses',
      body: <String, dynamic>{
        'key': key,
        'title': title,
        'description': description,
        'prompt': prompt,
      },
    );
    if (res is Map<String, dynamic>) {
      return LensItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async {
    final body = <String, dynamic>{
      'lens_ids': lensIds,
      'model_profile': modelProfile,
      'reuse_transcript': reuseTranscript,
      if (objective != null && objective.trim().isNotEmpty)
        'objective': objective.trim(),
    };
    final res = await _sendJson(
      'POST',
      '/v1/sources/$sourceId/distill',
      body: body,
      extraHeaders: idempotencyKey != null
          ? <String, String>{'Idempotency-Key': idempotencyKey}
          : null,
    );
    if (res is Map<String, dynamic>) {
      final merged = Map<String, dynamic>.from(res);
      merged.putIfAbsent('source_id', () => sourceId);
      return JobStatus.fromJson(merged);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<BatchDistillResult> startDistillBatch({
    required List<String> sourceIds,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async {
    final body = <String, dynamic>{
      'source_ids': sourceIds,
      'lens_ids': lensIds,
      'model_profile': modelProfile,
      'reuse_transcript': reuseTranscript,
      if (objective != null && objective.trim().isNotEmpty)
        'objective': objective.trim(),
    };
    final res = await _sendJson(
      'POST',
      '/v1/sources/distill/batch',
      body: body,
      extraHeaders: idempotencyKey != null
          ? <String, String>{'Idempotency-Key': idempotencyKey}
          : null,
    );
    if (res is Map<String, dynamic>) {
      return BatchDistillResult.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<JobStatus> getJob(String jobId) async {
    final res = await _sendJson('GET', '/v1/jobs/$jobId');
    if (res is Map<String, dynamic>) {
      return JobStatus.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async {
    final res = await _sendJson('POST', '/v1/jobs/$jobId/cancel');
    if (res is Map<String, dynamic>) {
      return JobStatus.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<JobStatus> retryJob(String jobId) async {
    final res = await _sendJson('POST', '/v1/jobs/$jobId/retry');
    if (res is Map<String, dynamic>) {
      return JobStatus.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async {
    final res = await _sendJson(
      'POST',
      '/v1/auth/pairing/exchange',
      body: <String, dynamic>{
        'code': code.trim(),
        'device_name': deviceName.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      final tok =
          (res['token'] ?? res['access_token'] ?? res['session_token'])
              ?.toString()
              .trim();
      if (tok != null && tok.isNotEmpty) {
        setToken(tok);
        return tok;
      }
    }
    throw const ApiException(
      500,
      'INVALID_RESPONSE',
      'Token de sessão não retornado pelo motor local.',
    );
  }

  @override
  Future<List<CollectionItem>> listCollections() async {
    final res = await _sendJson('GET', '/v1/collections');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(CollectionItem.fromJson)
          .toList(growable: false);
    }
    return const <CollectionItem>[];
  }

  @override
  Future<CollectionItem> createCollection({
    required String name,
    String description = '',
  }) async {
    final res = await _sendJson(
      'POST',
      '/v1/collections',
      body: <String, dynamic>{
        'name': name.trim(),
        'description': description.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return CollectionItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<CollectionItem> renameCollection(
    String collectionId, {
    required String name,
    String? description,
  }) async {
    final res = await _sendJson(
      'PATCH',
      '/v1/collections/$collectionId',
      body: <String, dynamic>{
        'name': name.trim(),
        if (description != null) 'description': description.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return CollectionItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<void> deleteCollection(String collectionId) async {
    await _sendJson('DELETE', '/v1/collections/$collectionId');
  }

  @override
  Future<void> attachSourcesToCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {
    if (sourceIds.isEmpty) return;
    await _sendJson(
      'POST',
      '/v1/collections/$collectionId/sources',
      body: <String, dynamic>{'source_ids': sourceIds},
    );
  }

  @override
  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {
    if (sourceIds.isEmpty) return;
    await _sendJson(
      'POST',
      '/v1/collections/$collectionId/sources/detach',
      body: <String, dynamic>{'source_ids': sourceIds},
    );
  }

  @override
  Future<List<TagItem>> listTags() async {
    final res = await _sendJson('GET', '/v1/tags');
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(TagItem.fromJson)
          .toList(growable: false);
    }
    return const <TagItem>[];
  }

  @override
  Future<TagItem> createTag({required String name}) async {
    final res = await _sendJson(
      'POST',
      '/v1/tags',
      body: <String, dynamic>{'name': name.trim()},
    );
    if (res is Map<String, dynamic>) {
      return TagItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<TagItem> renameTag(String tagId, {required String name}) async {
    final res = await _sendJson(
      'PATCH',
      '/v1/tags/$tagId',
      body: <String, dynamic>{'name': name.trim()},
    );
    if (res is Map<String, dynamic>) {
      return TagItem.fromJson(res);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<void> deleteTag(String tagId) async {
    await _sendJson('DELETE', '/v1/tags/$tagId');
  }

  @override
  Future<void> attachSourcesToTag(String tagId, List<String> sourceIds) async {
    if (sourceIds.isEmpty) return;
    await _sendJson(
      'POST',
      '/v1/tags/$tagId/sources',
      body: <String, dynamic>{'source_ids': sourceIds},
    );
  }

  @override
  Future<void> detachSourcesFromTag(
    String tagId,
    List<String> sourceIds,
  ) async {
    if (sourceIds.isEmpty) return;
    await _sendJson(
      'POST',
      '/v1/tags/$tagId/sources/detach',
      body: <String, dynamic>{'source_ids': sourceIds},
    );
  }

  void close() {
    _httpClient.close(force: true);
  }
}
