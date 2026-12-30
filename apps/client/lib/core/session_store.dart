import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Armazenamento seguro de token de sessão (Keystore/Credential Manager/injetável).
abstract class TokenStore {
  Future<String?> read();
  Future<void> write(String? token);
}

/// Implementação em memória de [TokenStore] para testes.
class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this._token]);

  String? _token;

  @override
  Future<String?> read() async => _token;

  @override
  Future<void> write(String? token) async {
    final trimmed = token?.trim();
    _token = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}

/// Implementação de [TokenStore] apoiada no keystore seguro do sistema operacional.
class FlutterSecureStorageTokenStore implements TokenStore {
  FlutterSecureStorageTokenStore({
    FlutterSecureStorage? storage,
    this.key = 'destilador_session_token',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String key;

  @override
  Future<String?> read() async {
    try {
      final value = await _storage.read(key: key);
      final trimmed = value?.trim();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String? token) async {
    try {
      final trimmed = token?.trim();
      if (trimmed == null || trimmed.isEmpty) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: trimmed);
      }
    } on MissingPluginException {
      // Ambiente headless/testes sem canal nativo de keystore.
    } on PlatformException {
      // Ignora indisponibilidade temporária do keystore.
    } catch (_) {
      // Fallback seguro sem gravar segredos em texto puro.
    }
  }
}

/// Persistência leve de estado do cliente (`active_job_id`, `base_url` e token).
abstract class ClientStateStore {
  Future<String?> loadActiveJobId();
  Future<void> saveActiveJobId(String? jobId);

  Future<String?> loadBaseUrl();
  Future<void> saveBaseUrl(String url);

  Future<String?> loadToken();
  Future<void> saveToken(String? token);

  Future<String?> loadQaSessionId();
  Future<void> saveQaSessionId(String? sessionId);

  Future<List<String>> loadQueuedJobIds() async => const <String>[];
  Future<void> saveQueuedJobIds(List<String> jobIds) async {}

  Future<String?> loadThemeMode() async => null;
  Future<void> saveThemeMode(String? mode) async {}
}

/// Implementação em memória para testes e sessões efêmeras.
class MemoryClientStateStore implements ClientStateStore {
  MemoryClientStateStore({
    String? activeJobId,
    String? baseUrl,
    String? token,
    String? qaSessionId,
    List<String> queuedJobIds = const <String>[],
    String? themeMode,
  }) : _activeJobId = activeJobId, // ignore: prefer_initializing_formals
       _baseUrl = baseUrl, // ignore: prefer_initializing_formals
       _token = token, // ignore: prefer_initializing_formals
       _qaSessionId = qaSessionId, // ignore: prefer_initializing_formals
       _queuedJobIds = List<String>.from(queuedJobIds),
       _themeMode = themeMode; // ignore: prefer_initializing_formals

  String? _activeJobId;
  String? _baseUrl;
  String? _token;
  String? _qaSessionId;
  List<String> _queuedJobIds;
  String? _themeMode;

  @override
  Future<String?> loadActiveJobId() async => _activeJobId;

  @override
  Future<void> saveActiveJobId(String? jobId) async {
    _activeJobId = jobId;
  }

  @override
  Future<String?> loadBaseUrl() async => _baseUrl;

  @override
  Future<void> saveBaseUrl(String url) async {
    _baseUrl = url;
  }

  @override
  Future<String?> loadToken() async => _token;

  @override
  Future<void> saveToken(String? token) async {
    _token = token;
  }

  @override
  Future<String?> loadQaSessionId() async => _qaSessionId;

  @override
  Future<void> saveQaSessionId(String? sessionId) async {
    final trimmed = sessionId?.trim();
    _qaSessionId = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  @override
  Future<List<String>> loadQueuedJobIds() async =>
      List<String>.unmodifiable(_queuedJobIds);

  @override
  Future<void> saveQueuedJobIds(List<String> jobIds) async {
    _queuedJobIds = jobIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  @override
  Future<String?> loadThemeMode() async => _themeMode;

  @override
  Future<void> saveThemeMode(String? mode) async {
    final trimmed = mode?.trim().toLowerCase();
    _themeMode = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}

/// Persistência JSON local fora do repositório.
///
/// Grava `active_job_id` e `base_url` em disco; o token é mantido no
/// [TokenStore] seguro do sistema operacional (nunca gravado em
/// `client_state.json`).
class FileClientStateStore implements ClientStateStore {
  FileClientStateStore({
    File? file,
    this._bootstrapTokenFile,
    this._environment,
    TokenStore? tokenStore,
  }) : _file = file ?? _defaultStateFile(),
       _tokenStore = tokenStore ?? FlutterSecureStorageTokenStore();

  final File _file;
  final File? _bootstrapTokenFile;
  final Map<String, String>? _environment;
  final TokenStore _tokenStore;
  String? _sessionToken;
  Map<String, dynamic>? _cachedMap;
  Future<void> _writeQueue = Future<void>.value();
  int _tempFileSeq = 0;

  Future<T> _enqueueWrite<T>(Future<T> Function() action) {
    final result = _writeQueue.then((_) => action());
    _writeQueue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static File _defaultStateFile() {
    final env = Platform.environment;
    final baseDir = Platform.isWindows
        ? (env['LOCALAPPDATA'] ?? env['APPDATA'] ?? Directory.systemTemp.path)
        : (env['XDG_STATE_HOME'] ??
              '${env['HOME'] ?? Directory.systemTemp.path}/.local/state');
    return File(
      '$baseDir${Platform.pathSeparator}destilador'
      '${Platform.pathSeparator}client_state.json',
    );
  }

  Future<Map<String, dynamic>> _readMap() async {
    if (_cachedMap != null) {
      return Map<String, dynamic>.from(_cachedMap!);
    }
    try {
      if (!await _file.exists()) {
        _cachedMap = <String, dynamic>{};
        return <String, dynamic>{};
      }
      final raw = await _file.readAsString();
      if (raw.trim().isEmpty) {
        _cachedMap = <String, dynamic>{};
        return <String, dynamic>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        _cachedMap = Map<String, dynamic>.from(decoded);
        return Map<String, dynamic>.from(_cachedMap!);
      }
    } catch (_) {
      // Estado corrompido ou inacessível: retorna vazio com segurança.
    }
    _cachedMap = <String, dynamic>{};
    return <String, dynamic>{};
  }

  Future<void> _writeMap(Map<String, dynamic> map) async {
    final sanitized = Map<String, dynamic>.from(map)..remove('token');
    if (_cachedMap != null && jsonEncode(_cachedMap) == jsonEncode(sanitized)) {
      return;
    }
    final parent = _file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tmp = File('${_file.path}.$pid.${++_tempFileSeq}.tmp');
    try {
      await tmp.writeAsString(jsonEncode(sanitized), flush: true);
      await tmp.rename(_file.path);
      _cachedMap = sanitized;
    } catch (_) {
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<String?> loadActiveJobId() async {
    final map = await _readMap();
    final value = map['active_job_id']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveActiveJobId(String? jobId) => _enqueueWrite(() async {
    final map = await _readMap();
    final normalized = (jobId == null || jobId.trim().isEmpty)
        ? null
        : jobId.trim();
    final current = map['active_job_id']?.toString().trim();
    if (current == normalized) return;
    if (normalized == null) {
      map.remove('active_job_id');
    } else {
      map['active_job_id'] = normalized;
    }
    await _writeMap(map);
  });

  @override
  Future<String?> loadBaseUrl() async {
    final map = await _readMap();
    final value = map['base_url']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveBaseUrl(String url) => _enqueueWrite(() async {
    final map = await _readMap();
    final normalized = url.trim();
    if (map['base_url']?.toString().trim() == normalized) return;
    map['base_url'] = normalized;
    await _writeMap(map);
  });

  @override
  Future<String?> loadQaSessionId() async {
    final map = await _readMap();
    final value = map['qa_session_id']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveQaSessionId(String? sessionId) => _enqueueWrite(() async {
    final map = await _readMap();
    final normalized = (sessionId == null || sessionId.trim().isEmpty)
        ? null
        : sessionId.trim();
    final current = map['qa_session_id']?.toString().trim();
    if (current == normalized) return;
    if (normalized == null) {
      map.remove('qa_session_id');
    } else {
      map['qa_session_id'] = normalized;
    }
    await _writeMap(map);
  });

  @override
  Future<List<String>> loadQueuedJobIds() async {
    final map = await _readMap();
    final raw = map['queued_job_ids'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  @override
  Future<void> saveQueuedJobIds(List<String> jobIds) => _enqueueWrite(() async {
    final map = await _readMap();
    final normalized = jobIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (normalized.isEmpty) {
      map.remove('queued_job_ids');
    } else {
      map['queued_job_ids'] = normalized;
    }
    await _writeMap(map);
  });

  @override
  Future<String?> loadThemeMode() async {
    final map = await _readMap();
    final value = map['theme_mode']?.toString().trim().toLowerCase();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveThemeMode(String? mode) => _enqueueWrite(() async {
    final map = await _readMap();
    final normalized = (mode == null || mode.trim().isEmpty)
        ? null
        : mode.trim().toLowerCase();
    final current = map['theme_mode']?.toString().trim().toLowerCase();
    if (current == normalized) return;
    if (normalized == null) {
      map.remove('theme_mode');
    } else {
      map['theme_mode'] = normalized;
    }
    await _writeMap(map);
  });

  @override
  Future<String?> loadToken() async {
    if (_sessionToken != null && _sessionToken!.isNotEmpty) {
      return _sessionToken;
    }
    final stored = (await _tokenStore.read())?.trim();
    if (stored != null && stored.isNotEmpty) {
      _sessionToken = stored;
      return _sessionToken;
    }
    final env = _environment ?? Platform.environment;
    final envToken = env['DESTILADOR_BOOTSTRAP_TOKEN']?.trim();
    if (envToken != null && envToken.isNotEmpty) {
      _sessionToken = envToken;
      return _sessionToken;
    }

    File? bootstrapFile = _bootstrapTokenFile;
    if (bootstrapFile == null) {
      final localAppData = env['LOCALAPPDATA']?.trim();
      if (localAppData != null && localAppData.isNotEmpty) {
        bootstrapFile = File(
          '$localAppData${Platform.pathSeparator}Destilador'
          '${Platform.pathSeparator}bootstrap.token',
        );
      }
    }
    if (bootstrapFile != null) {
      try {
        if (await bootstrapFile.exists()) {
          final fileToken = (await bootstrapFile.readAsString()).trim();
          if (fileToken.isNotEmpty) {
            _sessionToken = fileToken;
            return _sessionToken;
          }
        }
      } catch (_) {
        // Ignora erro de leitura do token de bootstrap.
      }
    }
    return null;
  }

  @override
  Future<void> saveToken(String? token) async {
    _sessionToken = (token == null || token.trim().isEmpty)
        ? null
        : token.trim();
    await _tokenStore.write(_sessionToken);
  }
}
