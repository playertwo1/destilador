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
}

/// Implementação em memória para testes e sessões efêmeras.
class MemoryClientStateStore implements ClientStateStore {
  MemoryClientStateStore({
    String? activeJobId,
    String? baseUrl,
    String? token,
    String? qaSessionId,
  }) : _activeJobId = activeJobId, // ignore: prefer_initializing_formals
       _baseUrl = baseUrl, // ignore: prefer_initializing_formals
       _token = token, // ignore: prefer_initializing_formals
       _qaSessionId = qaSessionId; // ignore: prefer_initializing_formals

  String? _activeJobId;
  String? _baseUrl;
  String? _token;
  String? _qaSessionId;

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
    try {
      if (!await _file.exists()) return <String, dynamic>{};
      final raw = await _file.readAsString();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Estado corrompido ou inacessível: retorna vazio com segurança.
    }
    return <String, dynamic>{};
  }

  Future<void> _writeMap(Map<String, dynamic> map) async {
    final parent = _file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final sanitized = Map<String, dynamic>.from(map)..remove('token');
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(sanitized), flush: true);
    await tmp.rename(_file.path);
  }

  @override
  Future<String?> loadActiveJobId() async {
    final map = await _readMap();
    final value = map['active_job_id']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveActiveJobId(String? jobId) async {
    final map = await _readMap();
    if (jobId == null || jobId.trim().isEmpty) {
      map.remove('active_job_id');
    } else {
      map['active_job_id'] = jobId.trim();
    }
    await _writeMap(map);
  }

  @override
  Future<String?> loadBaseUrl() async {
    final map = await _readMap();
    final value = map['base_url']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveBaseUrl(String url) async {
    final map = await _readMap();
    map['base_url'] = url.trim();
    await _writeMap(map);
  }

  @override
  Future<String?> loadQaSessionId() async {
    final map = await _readMap();
    final value = map['qa_session_id']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> saveQaSessionId(String? sessionId) async {
    final map = await _readMap();
    if (sessionId == null || sessionId.trim().isEmpty) {
      map.remove('qa_session_id');
    } else {
      map['qa_session_id'] = sessionId.trim();
    }
    await _writeMap(map);
  }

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
