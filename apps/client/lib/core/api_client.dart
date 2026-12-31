import 'dart:convert';
import 'dart:io';

import 'http_transport.dart';
import 'models.dart';
import 'platform_file_service.dart';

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
    String? title,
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

  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];

  Future<JobStatus> getJob(String jobId);

  Future<JobStatus> cancelJob(String jobId);

  Future<JobStatus> retryJob(String jobId);

  Future<String> exchangePairingCode(String code, String deviceName);
}

/// Contrato opcional de streaming SSE de eventos de job (`GET /v1/jobs/{id}/events`).
abstract class DestiladorJobEventsApi {
  Stream<JobStatus> watchJobEvents(
    String jobId, {
    String? lastEventId,
    bool follow = true,
  });
}

/// Contrato opcional de edição e exclusão de lentes customizadas.
abstract class DestiladorCustomLensesApi {
  Future<LensItem> updateCustomLens(
    String lensId, {
    required String title,
    required String description,
    required String prompt,
  });

  Future<void> deleteCustomLens(String lensId);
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
    implements
        DestiladorApiClient,
        DestiladorCollectionsApi,
        DestiladorJobEventsApi,
        DestiladorCustomLensesApi {
  HttpDestiladorApiClient({
    this._baseUrl = 'http://127.0.0.1:8765',
    this._token,
    this.timeout = const Duration(seconds: 20),
    HttpClient? httpClient,
  }) {
    _transport = DestiladorHttpTransport(
      baseUrlProvider: () => _baseUrl,
      tokenProvider: () => _token,
      timeout: timeout,
      httpClient: httpClient,
    );
  }

  String _baseUrl;
  String? _token;
  final Duration timeout;
  late final DestiladorHttpTransport _transport;

  String get baseUrl => _baseUrl;
  String? get token => _token;
  DestiladorHttpTransport get transport => _transport;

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

  Future<dynamic> _sendJson(
    String method,
    String path, {
    Map<String, String?>? query,
    Map<String, dynamic>? body,
    Map<String, String>? extraHeaders,
  }) {
    return _transport.sendJson(
      method,
      path,
      query: query,
      body: body,
      extraHeaders: extraHeaders,
    );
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
    final resolvedName = filename ?? filePath.split(RegExp(r'[/\\]')).last;
    final spec = bytes != null
        ? MultipartFileSpec(
            fieldName: 'file',
            filename: resolvedName,
            bytes: bytes,
          )
        : MultipartFileSpec(
            fieldName: 'file',
            filename: resolvedName,
            file: File(filePath),
          );
    final decoded = await _transport.sendMultipart(
      '/v1/sources/upload',
      fields: <MapEntry<String, String>>[
        MapEntry<String, String>('title', title),
        MapEntry<String, String>('language', language),
        MapEntry<String, String>('permission_basis', permissionBasis),
        MapEntry<String, String>(
          'permission_confirmed',
          permissionConfirmed ? 'true' : 'false',
        ),
      ],
      files: <MultipartFileSpec>[spec],
    );
    if (decoded is Map<String, dynamic>) {
      return UploadResult.fromJson(decoded);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<BatchImportResult> uploadFilesBatch({
    required List<String> filePaths,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) {
    final specs = <MultipartFileSpec>[
      for (final filePath in filePaths)
        MultipartFileSpec(
          fieldName: 'files',
          filename: filePath.split(RegExp(r'[/\\]')).last,
          file: File(filePath),
        ),
    ];
    return _uploadSpecsBatch(
      specs: specs,
      titles: titles,
      language: language,
      permissionConfirmed: permissionConfirmed,
      permissionBasis: permissionBasis,
    );
  }

  Future<BatchImportResult> uploadPickedFilesBatch({
    required List<PickedLocalFile> pickedFiles,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) {
    final specs = <MultipartFileSpec>[
      for (final picked in pickedFiles)
        if (picked.bytes != null)
          MultipartFileSpec(
            fieldName: 'files',
            filename: picked.name,
            bytes: picked.bytes,
          )
        else if (picked.hasLocalPath)
          MultipartFileSpec(
            fieldName: 'files',
            filename: picked.name,
            file: File(picked.path!),
          ),
    ];
    return _uploadSpecsBatch(
      specs: specs,
      titles: titles,
      language: language,
      permissionConfirmed: permissionConfirmed,
      permissionBasis: permissionBasis,
    );
  }

  Future<BatchImportResult> _uploadSpecsBatch({
    required List<MultipartFileSpec> specs,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    final fields = <MapEntry<String, String>>[
      MapEntry<String, String>('language', language),
      MapEntry<String, String>('permission_basis', permissionBasis),
      MapEntry<String, String>(
        'permission_confirmed',
        permissionConfirmed ? 'true' : 'false',
      ),
      if (titles != null)
        for (final t in titles) MapEntry<String, String>('titles', t),
    ];

    final decoded = await _transport.sendMultipart(
      '/v1/sources/upload/batch',
      fields: fields,
      files: specs,
      boundaryPrefix: '----destilador-batch',
    );
    if (decoded is Map<String, dynamic>) {
      return BatchImportResult.fromJson(decoded);
    }
    throw const ApiException(500, 'INVALID_RESPONSE', 'Resposta inválida.');
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    String? title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    final trimmedTitle = title?.trim();
    final res = await _sendJson(
      'POST',
      '/v1/sources',
      body: <String, dynamic>{
        'kind': kind,
        'url': url,
        if (trimmedTitle != null && trimmedTitle.isNotEmpty)
          'title': trimmedTitle,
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
  Future<LensItem> updateCustomLens(
    String lensId, {
    required String title,
    required String description,
    required String prompt,
  }) async {
    final res = await _sendJson(
      'PATCH',
      '/v1/lenses/$lensId',
      body: <String, dynamic>{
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
  Future<void> deleteCustomLens(String lensId) async {
    await _sendJson('DELETE', '/v1/lenses/$lensId');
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
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async {
    final res = await _sendJson(
      'GET',
      '/v1/jobs',
      query: <String, String?>{
        if (activeOnly) 'active_only': 'true',
        'limit': limit.toString(),
      },
    );
    if (res is Map<String, dynamic> && res['items'] is List) {
      return (res['items'] as List)
          .whereType<Map<String, dynamic>>()
          .map(JobStatus.fromJson)
          .toList(growable: false);
    }
    if (res is List) {
      return res
          .whereType<Map<String, dynamic>>()
          .map(JobStatus.fromJson)
          .toList(growable: false);
    }
    return const <JobStatus>[];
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
      final tok = (res['token'] ?? res['access_token'] ?? res['session_token'])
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

  @override
  Stream<JobStatus> watchJobEvents(
    String jobId, {
    String? lastEventId,
    bool follow = true,
  }) async* {
    await for (final event in _transport.openSse(
      '/v1/jobs/$jobId/events',
      query: <String, String?>{'follow': follow ? 'true' : 'false'},
      lastEventId: lastEventId,
    )) {
      final decoded = _transport.tryDecode(event.data);
      if (decoded is Map<String, dynamic>) {
        yield JobStatus.fromJson(decoded, eventId: event.id);
      } else {
        final parsed = jsonDecode(event.data);
        if (parsed is Map<String, dynamic>) {
          yield JobStatus.fromJson(parsed, eventId: event.id);
        }
      }
    }
  }

  void close() {
    _transport.close(force: true);
  }
}
