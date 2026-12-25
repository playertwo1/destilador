import 'dart:convert';
import 'dart:io';

/// Persistência leve de estado do cliente (`active_job_id`, `base_url` e token).
abstract class ClientStateStore {
  Future<String?> loadActiveJobId();
  Future<void> saveActiveJobId(String? jobId);

  Future<String?> loadBaseUrl();
  Future<void> saveBaseUrl(String url);

  Future<String?> loadToken();
  Future<void> saveToken(String? token);
}

/// Implementação em memória para testes e sessões efêmeras.
class MemoryClientStateStore implements ClientStateStore {
  MemoryClientStateStore({
    String? activeJobId,
    String? baseUrl,
    String? token,
  })  : _activeJobId = activeJobId, // ignore: prefer_initializing_formals
        _baseUrl = baseUrl, // ignore: prefer_initializing_formals
        _token = token; // ignore: prefer_initializing_formals

  String? _activeJobId;
  String? _baseUrl;
  String? _token;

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
}

/// Persistência JSON local fora do repositório.
///
/// Grava `active_job_id` e `base_url` em disco; o token permanece apenas em
/// memória para evitar gravar segredos em texto puro.
class FileClientStateStore implements ClientStateStore {
  FileClientStateStore({
    File? file,
    File? bootstrapTokenFile,
    Map<String, String>? environment,
  })  : _file = file ?? _defaultStateFile(),
        _bootstrapTokenFile = bootstrapTokenFile, // ignore: prefer_initializing_formals
        _environment = environment; // ignore: prefer_initializing_formals

  final File _file;
  final File? _bootstrapTokenFile;
  final Map<String, String>? _environment;
  String? _sessionToken;

  static File _defaultStateFile() {
    final env = Platform.environment;
    final baseDir = Platform.isWindows
        ? (env['LOCALAPPDATA'] ?? env['APPDATA'] ?? Directory.systemTemp.path)
        : (env['XDG_STATE_HOME'] ??
            '${env['HOME'] ?? Directory.systemTemp.path}/.local/state');
    return File('$baseDir${Platform.pathSeparator}destilador'
        '${Platform.pathSeparator}client_state.json');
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
  Future<String?> loadToken() async {
    if (_sessionToken != null && _sessionToken!.isNotEmpty) {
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
  }
}
