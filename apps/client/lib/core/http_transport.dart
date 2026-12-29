import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

/// Evento Server-Sent Events (SSE) recebido do motor local.
class SseEvent {
  const SseEvent({this.id, this.event, required this.data});

  final String? id;
  final String? event;
  final String data;
}

/// Especificação de arquivo para envio multipart streaming ou por bytes.
class MultipartFileSpec {
  const MultipartFileSpec({
    required this.fieldName,
    required this.filename,
    this.file,
    this.bytes,
    this.contentType = 'application/octet-stream',
  }) : assert(
         file != null || bytes != null,
         'Informe file ou bytes para MultipartFileSpec.',
       );

  final String fieldName;
  final String filename;
  final File? file;
  final List<int>? bytes;
  final String contentType;
}

/// Transporte HTTP compartilhado por [HttpDestiladorApiClient] e
/// [HttpDestiladorReadingApi].
///
/// Centraliza resolução de URI, headers (`Authorization: Bearer`), parsing
/// canônico de erros (incluindo `existing_source_id`), streaming multipart sem
/// carregar arquivos inteiros em RAM, sondagem `HEAD` e download em streaming
/// para arquivo em disco.
class DestiladorHttpTransport {
  DestiladorHttpTransport({
    required this.baseUrlProvider,
    required this.tokenProvider,
    this.timeout = const Duration(seconds: 20),
    this.transferTimeout = const Duration(minutes: 10),
    HttpClient? httpClient,
  }) : _httpClient = httpClient ?? HttpClient();

  final String Function() baseUrlProvider;
  final String? Function() tokenProvider;
  final Duration timeout;
  final Duration transferTimeout;
  final HttpClient _httpClient;

  HttpClient get httpClient => _httpClient;

  Uri buildUri(String path, [Map<String, Object?>? query]) {
    final base = baseUrlProvider();
    final normalizedBase = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$normalizedBase$cleanPath');
    if (query == null) return uri;
    final filtered = <String, dynamic>{};
    for (final entry in query.entries) {
      final raw = entry.value;
      if (raw == null) continue;
      if (raw is Iterable) {
        final values = raw
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        if (values.isNotEmpty) {
          filtered[entry.key] = values;
        }
      } else {
        final value = raw.toString().trim();
        if (value.isNotEmpty) {
          filtered[entry.key] = value;
        }
      }
    }
    if (filtered.isEmpty) return uri;
    return uri.replace(queryParameters: filtered);
  }

  void applyHeaders(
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
    final tok = tokenProvider()?.trim();
    if (tok != null && tok.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $tok');
    }
  }

  dynamic tryDecode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  ApiException parseError(int statusCode, dynamic decoded, String raw) {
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
    final fallback = raw.trim().isNotEmpty
        ? raw.trim()
        : 'Erro HTTP $statusCode.';
    return ApiException(statusCode, 'HTTP_$statusCode', fallback);
  }

  ApiException _mapTransportError(Object error, String fallbackMessage) {
    if (error is ApiException) return error;
    if (error is SocketException) {
      return ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local: ${error.message}',
        retryable: true,
      );
    }
    if (error is HttpException) {
      return ApiException(
        0,
        'HTTP_ERROR',
        'Falha de comunicação com o motor local: ${error.message}',
        retryable: true,
      );
    }
    return ApiException(
      0,
      'NETWORK_ERROR',
      '$fallbackMessage: $error',
      retryable: true,
    );
  }

  Future<dynamic> sendJson(
    String method,
    String path, {
    Map<String, Object?>? query,
    Map<String, dynamic>? body,
    Map<String, String>? extraHeaders,
  }) async {
    HttpClientResponse response;
    try {
      final uri = buildUri(path, query);
      final request = await _httpClient.openUrl(method, uri).timeout(timeout);
      applyHeaders(request, json: body != null);
      extraHeaders?.forEach(request.headers.set);
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      response = await request.close().timeout(timeout);
    } catch (e) {
      throw _mapTransportError(e, 'Não foi possível contatar o motor local');
    }

    final raw = await response.transform(utf8.decoder).join().timeout(timeout);
    final decoded = tryDecode(raw);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }
    throw parseError(response.statusCode, decoded, raw);
  }

  Future<List<int>> sendBytes(String method, String path) async {
    HttpClientResponse response;
    try {
      final uri = buildUri(path);
      final request = await _httpClient.openUrl(method, uri).timeout(timeout);
      applyHeaders(request, json: false, accept: '*/*');
      response = await request.close().timeout(transferTimeout);
    } catch (e) {
      throw _mapTransportError(e, 'Não foi possível contatar o motor local');
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(transferTimeout)) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return bytes;
    }
    final raw = utf8.decode(bytes, allowMalformed: true);
    throw parseError(response.statusCode, tryDecode(raw), raw);
  }

  Future<bool> sendHead(String path) async {
    HttpClientResponse response;
    try {
      final uri = buildUri(path);
      final request = await _httpClient.openUrl('HEAD', uri).timeout(timeout);
      applyHeaders(request, json: false, accept: '*/*');
      response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
    } catch (e) {
      throw _mapTransportError(e, 'Não foi possível verificar o recurso');
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return true;
    }
    if (response.statusCode == 404) {
      return false;
    }
    throw parseError(response.statusCode, null, '');
  }

  Future<File?> downloadToFile(String path, File destination) async {
    HttpClientResponse response;
    try {
      final uri = buildUri(path);
      final request = await _httpClient.openUrl('GET', uri).timeout(timeout);
      applyHeaders(request, json: false, accept: '*/*');
      response = await request.close().timeout(transferTimeout);
    } catch (e) {
      throw _mapTransportError(e, 'Não foi possível baixar o arquivo');
    }

    if (response.statusCode == 404) {
      await response.drain<void>().timeout(timeout);
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final raw = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      throw parseError(response.statusCode, tryDecode(raw), raw);
    }

    final parent = destination.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final sink = destination.openWrite();
    try {
      await for (final chunk in response.timeout(transferTimeout)) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      return destination;
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      if (await destination.exists()) {
        try {
          await destination.delete();
        } catch (_) {}
      }
      throw _mapTransportError(e, 'Falha ao salvar mídia em disco');
    }
  }

  Future<dynamic> sendMultipart(
    String path, {
    required List<MapEntry<String, String>> fields,
    required List<MultipartFileSpec> files,
    String boundaryPrefix = '----destilador',
  }) async {
    final boundary = '$boundaryPrefix-${DateTime.now().microsecondsSinceEpoch}';
    final fieldChunks = <List<int>>[];
    var totalLength = 0;

    for (final field in fields) {
      final headerBytes = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="${field.key}"\r\n\r\n'
        '${field.value}\r\n',
      );
      fieldChunks.add(headerBytes);
      totalLength += headerBytes.length;
    }

    final fileHeaders = <List<int>>[];
    final fileLengths = <int>[];
    final crlfBytes = utf8.encode('\r\n');
    for (final spec in files) {
      final safeName = spec.filename.replaceAll('"', '_');
      final headerBytes = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="${spec.fieldName}"; filename="$safeName"\r\n'
        'Content-Type: ${spec.contentType}\r\n\r\n',
      );
      final int payloadLen = spec.bytes != null
          ? spec.bytes!.length
          : await spec.file!.length();
      fileHeaders.add(headerBytes);
      fileLengths.add(payloadLen);
      totalLength += headerBytes.length + payloadLen + crlfBytes.length;
    }

    final closingBytes = utf8.encode('--$boundary--\r\n');
    totalLength += closingBytes.length;

    HttpClientResponse response;
    try {
      final uri = buildUri(path);
      final request = await _httpClient.openUrl('POST', uri).timeout(timeout);
      applyHeaders(request, json: false);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      request.contentLength = totalLength;

      for (final chunk in fieldChunks) {
        request.add(chunk);
      }
      for (var i = 0; i < files.length; i++) {
        request.add(fileHeaders[i]);
        final spec = files[i];
        if (spec.bytes != null) {
          request.add(spec.bytes!);
        } else {
          await request.addStream(spec.file!.openRead());
        }
        request.add(crlfBytes);
      }
      request.add(closingBytes);
      response = await request.close().timeout(transferTimeout);
    } catch (e) {
      throw _mapTransportError(e, 'Falha ao enviar arquivo');
    }

    final raw = await response.transform(utf8.decoder).join().timeout(timeout);
    final decoded = tryDecode(raw);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }
    throw parseError(response.statusCode, decoded, raw);
  }

  Stream<SseEvent> openSse(
    String path, {
    Map<String, Object?>? query,
    String? lastEventId,
  }) async* {
    HttpClientResponse response;
    try {
      final uri = buildUri(path, query);
      final request = await _httpClient.openUrl('GET', uri).timeout(timeout);
      applyHeaders(request, json: false, accept: 'text/event-stream');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final trimmedLastId = lastEventId?.trim();
      if (trimmedLastId != null && trimmedLastId.isNotEmpty) {
        request.headers.set('Last-Event-ID', trimmedLastId);
      }
      response = await request.close().timeout(timeout);
    } catch (e) {
      throw _mapTransportError(e, 'Não foi possível abrir stream SSE');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final raw = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      throw parseError(response.statusCode, tryDecode(raw), raw);
    }

    String? currentId;
    String? currentEvent;
    final dataLines = <String>[];

    SseEvent? flush() {
      if (dataLines.isEmpty) {
        currentId = null;
        currentEvent = null;
        return null;
      }
      final event = SseEvent(
        id: currentId,
        event: currentEvent,
        data: dataLines.join('\n'),
      );
      currentId = null;
      currentEvent = null;
      dataLines.clear();
      return event;
    }

    try {
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.isEmpty) {
          final event = flush();
          if (event != null) yield event;
          continue;
        }
        if (line.startsWith(':')) {
          continue;
        }
        final colonIdx = line.indexOf(':');
        final field = colonIdx == -1 ? line : line.substring(0, colonIdx);
        var value = colonIdx == -1 ? '' : line.substring(colonIdx + 1);
        if (value.startsWith(' ')) {
          value = value.substring(1);
        }
        switch (field) {
          case 'id':
            currentId = value;
          case 'event':
            currentEvent = value;
          case 'data':
            dataLines.add(value);
        }
      }
      final trailing = flush();
      if (trailing != null) yield trailing;
    } catch (e) {
      throw _mapTransportError(e, 'Stream SSE interrompido');
    }
  }

  void close({bool force = false}) {
    _httpClient.close(force: force);
  }
}
