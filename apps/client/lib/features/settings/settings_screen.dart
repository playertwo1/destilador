import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/session_store.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';
import '../../shared/destructive_confirm_dialog.dart';
import '../../shared/inline_error_banner.dart';

List<({String id, String label})> _availableProviderOptions() =>
    <({String id, String label})>[
      const (id: 'local_ollama', label: 'Local no computador (Ollama)'),
      if (!kReleaseMode)
        const (id: 'mock', label: 'Simulação (desenvolvimento)'),
      const (id: 'remote_openai', label: 'OpenAI (remoto opcional)'),
      const (id: 'remote_gemini', label: 'Gemini (remoto opcional)'),
    ];

/// Tela 10 — Ajustes, Privacidade, Backup e Pareamento (`design.md` e §6).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.apiClient,
    required this.readingApi,
    required this.stateStore,
    this.onAuthUpdated,
    this.onConnectOrPair,
    this.isMobileCompanion,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi readingApi;
  final ClientStateStore stateStore;
  final VoidCallback? onAuthUpdated;
  final VoidCallback? onConnectOrPair;
  final bool? isMobileCompanion;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// Estado do motor pareado exibido no celular, independente dos avisos da tela.
enum _HostStatus { online, offline, unpaired }

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _providerApiKeyController =
      TextEditingController();

  String _selectedProvider = 'local_ollama';
  bool _remoteEnabled = false;

  bool _loading = true;
  bool _loadingBackups = false;
  bool _testingProvider = false;
  bool _creatingBackup = false;
  bool _restoringBackup = false;
  bool _generatingPairing = false;
  String? _revokingSessionId;

  ProviderTestResult? _providerTestResult;
  BackupInfo? _lastBackup;
  List<BackupInfo> _backups = const <BackupInfo>[];
  String? _backupsError;
  PairingCodeInfo? _pairingCode;
  List<SessionRecord> _sessions = const <SessionRecord>[];
  String? _baseUrlError;
  String? _statusMessage;
  String? _errorMessage;
  bool _hasLoadError = false;
  _HostStatus _hostStatus = _HostStatus.offline;

  bool get _isMobileCompanion =>
      widget.isMobileCompanion ?? (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _providerApiKeyController.clear();
    _providerApiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    if (mounted) {
      setState(() {
        _errorMessage = null;
        _hasLoadError = false;
      });
    }
    final storedUrl = await widget.stateStore.loadBaseUrl();
    if (mounted) {
      _baseUrlController.text = storedUrl ?? 'http://127.0.0.1:8765';
    }

    try {
      final settings = await widget.readingApi.getSettings();
      if (mounted) {
        final provider = (settings['provider_profile'] ?? _selectedProvider)
            .toString();
        final options = _availableProviderOptions();
        setState(() {
          if (options.any((p) => p.id == provider)) {
            _selectedProvider = provider;
          }
          _remoteEnabled = settings['remote_enabled'] == true;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = e.message;
          _hasLoadError = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Erro ao carregar ajustes: $e';
          _hasLoadError = true;
        });
      }
    }

    await _loadSessions();
    if (!_isMobileCompanion) {
      await _loadBackups();
    }
    final hasToken = (await widget.stateStore.loadToken())?.isNotEmpty ?? false;

    if (mounted) {
      setState(() {
        _loading = false;
        _hostStatus = !_hasLoadError
            ? _HostStatus.online
            : (hasToken ? _HostStatus.offline : _HostStatus.unpaired);
      });
    }
  }

  Future<void> _retryLoadInitial() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
      _hasLoadError = false;
    });
    await _loadInitial();
  }

  Future<void> _loadBackups() async {
    if (mounted) {
      setState(() {
        _loadingBackups = true;
        _backupsError = null;
      });
    }
    try {
      final items = await widget.readingApi.listBackups();
      if (!mounted) return;
      setState(() {
        _backups = items;
        _backupsError = null;
        _loadingBackups = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _backupsError = e.message;
        _loadingBackups = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _backupsError = 'Erro ao listar backups: $e';
        _loadingBackups = false;
      });
    }
  }

  Future<void> _disconnectLocalDevice() async {
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Desconectar deste dispositivo?',
      itemLabel: formatHostSummary(_baseUrlController.text),
      message:
          'O token de pareamento salvo neste aparelho será removido. Você '
          'precisará parear novamente para acessar o motor.',
      confirmLabel: 'Desconectar',
    );
    if (!confirmed || !mounted) return;

    await widget.stateStore.saveToken(null);
    final client = widget.apiClient;
    if (client is HttpDestiladorApiClient) {
      client.setToken(null);
    }
    if (!mounted) return;
    setState(() {
      _errorMessage = null;
      _hasLoadError = false;
      _hostStatus = _HostStatus.unpaired;
      _sessions = const <SessionRecord>[];
      _providerTestResult = null;
      _statusMessage = 'Dispositivo desconectado localmente.';
    });
    widget.onAuthUpdated?.call();
  }

  Future<void> _loadSessions() async {
    try {
      final items = await widget.readingApi.listSessions();
      if (!mounted) return;
      setState(() => _sessions = items);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage ??= e.message;
        _hasLoadError = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage ??= 'Erro ao carregar sessões: $e';
        _hasLoadError = true;
      });
    }
  }

  Future<void> _saveBaseUrl() async {
    final url = _baseUrlController.text.trim();
    final uri = Uri.tryParse(url);
    final hasValidScheme =
        uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
    final hasValidHost = uri != null && uri.host.trim().isNotEmpty;
    if (url.isEmpty || !hasValidScheme || !hasValidHost) {
      setState(() {
        _baseUrlError =
            'Informe uma URL válida com http:// ou https:// e host.';
        _errorMessage = 'Informe uma URL válida para o motor.';
        _hasLoadError = false;
        _statusMessage = null;
      });
      return;
    }
    setState(() {
      _baseUrlError = null;
      _errorMessage = null;
      _statusMessage = null;
    });
    await widget.stateStore.saveBaseUrl(url);
    final client = widget.apiClient;
    if (client is HttpDestiladorApiClient) {
      client.setBaseUrl(url);
    }
    await _loadInitial();
    if (!mounted) return;
    if (!_hasLoadError) {
      setState(() {
        _statusMessage = 'URL do motor salva.';
      });
    }
    widget.onAuthUpdated?.call();
  }

  Future<bool> _patchSettings(Map<String, dynamic> patch) async {
    setState(() {
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      await widget.readingApi.patchSettings(patch);
      if (!mounted) return true;
      setState(() => _statusMessage = 'Preferências atualizadas.');
      return true;
    } on ApiException catch (e) {
      if (!mounted) return false;
      setState(() => _errorMessage = e.message);
      return false;
    } catch (e) {
      if (!mounted) return false;
      setState(() => _errorMessage = 'Erro ao salvar ajustes: $e');
      return false;
    }
  }

  Future<void> _selectProvider(String providerId) async {
    if (providerId == _selectedProvider) return;
    final previous = _selectedProvider;
    final previousRemote = _remoteEnabled;

    if (isRemoteProviderProfile(providerId) && !_remoteEnabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          key: const Key('settings_remote_consent_dialog'),
          title: const Text('Permitir provedor remoto?'),
          content: Text(
            'Selecionar ${formatProviderProfileLabel(providerId)} ativa o envio '
            'de trechos de transcrição para fora do seu computador. Deseja '
            'ativar provedores remotos e definir este perfil como padrão?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              key: const Key('settings_remote_consent_confirm_button'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Permitir e selecionar'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      _providerApiKeyController.clear();
      setState(() {
        _remoteEnabled = true;
        _selectedProvider = providerId;
        _providerTestResult = null;
      });
      final ok = await _patchSettings(<String, dynamic>{
        'remote_enabled': true,
        'provider_profile': providerId,
      });
      if (!ok && mounted) {
        setState(() {
          _remoteEnabled = previousRemote;
          _selectedProvider = previous;
        });
      }
      return;
    }

    _providerApiKeyController.clear();
    setState(() {
      _selectedProvider = providerId;
      _providerTestResult = null;
    });
    final ok = await _patchSettings(<String, dynamic>{
      'provider_profile': providerId,
    });
    if (!ok && mounted) {
      setState(() => _selectedProvider = previous);
    }
  }

  Future<void> _toggleRemote(bool value) async {
    final previousRemote = _remoteEnabled;
    final previousProvider = _selectedProvider;
    setState(() {
      _remoteEnabled = value;
      if (!value && isRemoteProviderProfile(_selectedProvider)) {
        _selectedProvider = 'local_ollama';
        _providerApiKeyController.clear();
        _providerTestResult = null;
      }
    });
    final ok = await _patchSettings(<String, dynamic>{'remote_enabled': value});
    if (!ok && mounted) {
      setState(() {
        _remoteEnabled = previousRemote;
        _selectedProvider = previousProvider;
      });
    }
  }

  /// Respostas 4xx vêm do próprio motor, então não significam que ele está fora do ar.
  void _markHostUnreachable(int statusCode) {
    final answered = statusCode >= 400 && statusCode < 500;
    if (!answered && _hostStatus == _HostStatus.online) {
      _hostStatus = _HostStatus.offline;
    }
  }

  Future<void> _testProvider() async {
    setState(() {
      _testingProvider = true;
      _providerTestResult = null;
      _errorMessage = null;
    });
    try {
      final testProfile = _selectedProvider == 'local_ollama'
          ? 'ollama'
          : _selectedProvider;
      final transientKey = _providerApiKeyController.text.trim();
      final res = await widget.readingApi.testProvider(
        profile: testProfile,
        apiKey:
            isRemoteProviderProfile(_selectedProvider) &&
                transientKey.isNotEmpty
            ? transientKey
            : null,
      );
      if (!mounted) return;
      if (_isMobileCompanion && _hostStatus != _HostStatus.online) {
        // O motor voltou a responder: atualiza os dados e o estado exibidos.
        await _loadInitial();
        if (!mounted) return;
      }
      setState(() {
        _providerTestResult = res;
        _testingProvider = false;
        if (_isMobileCompanion && res.available && !_hasLoadError) {
          _statusMessage = 'Conexão com o motor confirmada.';
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _hasLoadError = false;
        _markHostUnreachable(e.statusCode);
        _statusMessage = null;
        _testingProvider = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao testar provedor: $e';
        _hasLoadError = false;
        _markHostUnreachable(0);
        _statusMessage = null;
        _testingProvider = false;
      });
    }
  }

  Future<void> _createBackup() async {
    setState(() {
      _creatingBackup = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final info = await widget.readingApi.createBackup();
      if (!mounted) return;
      setState(() {
        _lastBackup = info;
        _backups = <BackupInfo>[
          info,
          ..._backups.where((b) => b.filename != info.filename),
        ];
        _creatingBackup = false;
        _statusMessage = 'Backup criado com sucesso.';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _creatingBackup = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao criar backup: $e';
        _creatingBackup = false;
      });
    }
  }

  Future<void> _confirmRestoreBackup() async {
    final availableBackups = <BackupInfo>[
      ..._backups,
      if (_lastBackup != null &&
          !_backups.any((b) => b.filename == _lastBackup!.filename))
        _lastBackup!,
    ];
    final initialFilename =
        _lastBackup?.filename ??
        (availableBackups.isNotEmpty ? availableBackups.first.filename : '');
    final filename = await showDialog<String>(
      context: context,
      builder: (_) => _RestoreBackupDialog(
        availableBackups: availableBackups,
        initialFilename: initialFilename,
      ),
    );

    if (filename == null || filename.isEmpty || !mounted) return;

    setState(() {
      _restoringBackup = true;
      _errorMessage = null;
      _hasLoadError = false;
      _statusMessage = null;
    });
    try {
      BackupInfo? matchedBackup;
      for (final b in availableBackups) {
        if (b.filename == filename) {
          matchedBackup = b;
          break;
        }
      }
      final expectedSha = matchedBackup?.dbSha256.trim().isNotEmpty == true
          ? matchedBackup!.dbSha256
          : null;
      await widget.readingApi.restoreBackup(
        filename,
        expectedSha256: expectedSha,
      );
      await _loadInitial();
      if (!mounted) return;
      setState(() {
        _restoringBackup = false;
        // A restauração já foi concluída, mesmo que a tela não tenha recarregado.
        _statusMessage = 'Backup restaurado: $filename';
      });
      widget.onAuthUpdated?.call();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _hasLoadError = false;
        _restoringBackup = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao restaurar backup: $e';
        _hasLoadError = false;
        _restoringBackup = false;
      });
    }
  }

  Future<void> _generatePairingCode() async {
    setState(() {
      _generatingPairing = true;
      _errorMessage = null;
    });
    try {
      final info = await widget.readingApi.createPairingCode();
      if (!mounted) return;
      setState(() {
        _pairingCode = info;
        _generatingPairing = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _generatingPairing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao gerar código de pareamento: $e';
        _generatingPairing = false;
      });
    }
  }

  Future<void> _revokeSession(SessionRecord session) async {
    if (_revokingSessionId != null) return;
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Revogar sessão pareada?',
      itemLabel: session.label,
      message:
          'O dispositivo perderá acesso imediato ao motor local e precisará '
          'ser pareado novamente.',
      confirmLabel: 'Revogar',
    );
    if (!confirmed || !mounted || _revokingSessionId != null) return;
    setState(() {
      _revokingSessionId = session.id;
      _errorMessage = null;
    });
    try {
      await widget.readingApi.revokeSession(session.id);
      if (!mounted) return;
      setState(() {
        _sessions = _sessions.where((s) => s.id != session.id).toList();
        _revokingSessionId = null;
        _statusMessage = 'Sessão revogada.';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _revokingSessionId = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao revogar sessão: $e';
        _revokingSessionId = null;
      });
    }
  }

  Future<void> _copyPairingCode() async {
    final code = _pairingCode?.code;
    if (code == null || code.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() {
      _errorMessage = null;
      _statusMessage = 'Código de pareamento copiado.';
    });
  }

  Widget _buildPinnedHeader(
    TextTheme textTheme,
    DestiladorThemeColors palette, {
    bool showTitle = true,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DestiladorTokens.space4,
        DestiladorTokens.space4,
        DestiladorTokens.space4,
        DestiladorTokens.space2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showTitle) Text('Ajustes', style: textTheme.headlineMedium),
          if (_errorMessage != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            if (_hasLoadError)
              InlineErrorBanner(
                key: const Key('settings_error_banner'),
                message: _errorMessage!,
                onRetry: _retryLoadInitial,
                retryButtonKey: const Key('settings_error_retry_button'),
              )
            else
              Semantics(
                liveRegion: true,
                child: Container(
                  key: const Key('settings_error_banner'),
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(
                    DestiladorTokens.space3,
                    DestiladorTokens.space1,
                    DestiladorTokens.space1,
                    DestiladorTokens.space1,
                  ),
                  decoration: BoxDecoration(
                    color: palette.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: palette.danger),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline,
                        color: palette.danger,
                        size: 20,
                      ),
                      const SizedBox(width: DestiladorTokens.space2),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: DestiladorTokens.space2,
                          ),
                          child: Text(
                            _errorMessage!,
                            style: textTheme.bodyMedium?.copyWith(
                              color: palette.danger,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('settings_error_dismiss_button'),
                        tooltip: 'Fechar aviso',
                        constraints: const BoxConstraints(
                          minWidth: DestiladorTokens.minTouchTarget,
                          minHeight: DestiladorTokens.minTouchTarget,
                        ),
                        onPressed: () => setState(() => _errorMessage = null),
                        icon: Icon(
                          Icons.close,
                          size: 20,
                          color: palette.danger,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          if (_statusMessage != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            Semantics(
              liveRegion: true,
              child: Container(
                key: const Key('settings_status_banner'),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(
                  DestiladorTokens.space3,
                  DestiladorTokens.space1,
                  DestiladorTokens.space1,
                  DestiladorTokens.space1,
                ),
                decoration: BoxDecoration(
                  color: palette.accentSurface,
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusSm,
                  ),
                  border: Border.all(color: palette.action),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      color: palette.action,
                      size: 20,
                    ),
                    const SizedBox(width: DestiladorTokens.space2),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: DestiladorTokens.space2,
                        ),
                        child: Text(
                          _statusMessage!,
                          style: textTheme.bodyMedium?.copyWith(
                            color: palette.action,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('settings_status_dismiss_button'),
                      tooltip: 'Fechar aviso',
                      constraints: const BoxConstraints(
                        minWidth: DestiladorTokens.minTouchTarget,
                        minHeight: DestiladorTokens.minTouchTarget,
                      ),
                      onPressed: () => setState(() => _statusMessage = null),
                      icon: Icon(
                        Icons.close,
                        size: 20,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProviderTestResult(
    TextTheme textTheme,
    DestiladorThemeColors palette,
  ) {
    final result = _providerTestResult!;
    return Container(
      key: const Key('settings_provider_test_result'),
      width: double.infinity,
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: result.available
            ? palette.accentSurface
            : palette.warningSurface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(
          color: result.available ? palette.action : palette.warning,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${formatProviderProfileLabel(result.profile)} — '
            '${formatProviderStatusLabel(result.status)}',
            style: textTheme.labelLarge?.copyWith(
              color: result.available ? palette.action : palette.warning,
            ),
          ),
          const SizedBox(height: DestiladorTokens.space1),
          Text(result.message, style: textTheme.bodySmall),
        ],
      ),
    );
  }

  List<Widget> _buildSessionsList(
    TextTheme textTheme,
    DestiladorThemeColors palette,
  ) {
    if (_sessions.isEmpty) {
      return <Widget>[
        Text('Nenhuma sessão listada.', style: textTheme.bodySmall),
      ];
    }
    return List<Widget>.generate(_sessions.length, (i) {
      final session = _sessions[i];
      final isRevoking = _revokingSessionId == session.id;
      final isRevoked =
          session.revokedAt != null && session.revokedAt!.isNotEmpty;
      return Padding(
        padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
        child: Container(
          key: Key('settings_session_${session.id}'),
          width: double.infinity,
          padding: const EdgeInsets.all(DestiladorTokens.space3),
          decoration: BoxDecoration(
            color: palette.surfaceLow,
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
            border: Border.all(color: palette.border),
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    session.label,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (session.createdAt.isNotEmpty)
                    Text(
                      'Criada: ${session.createdAt}',
                      style: textTheme.bodySmall,
                    ),
                  if (isRevoked)
                    Text(
                      'Revogada em: ${session.revokedAt}',
                      style: textTheme.bodySmall?.copyWith(
                        color: palette.textSecondary,
                      ),
                    ),
                ],
              ),
              if (isRevoked)
                Container(
                  key: Key('settings_session_revoked_${session.id}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DestiladorTokens.space2,
                    vertical: DestiladorTokens.space1,
                  ),
                  decoration: BoxDecoration(
                    color: palette.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: palette.border),
                  ),
                  child: Text(
                    'Revogada',
                    style: textTheme.labelMedium?.copyWith(
                      color: palette.textSecondary,
                    ),
                  ),
                )
              else
                OutlinedButton(
                  key: Key('settings_revoke_session_${session.id}'),
                  onPressed: isRevoking ? null : () => _revokeSession(session),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: palette.danger,
                    side: BorderSide(color: palette.danger),
                  ),
                  child: Text(isRevoking ? 'Revogando…' : 'Revogar'),
                ),
            ],
          ),
        ),
      );
    });
  }

  List<Widget> _buildMobileCompanionCards(
    BuildContext context,
    TextTheme textTheme,
    DestiladorThemeColors palette,
  ) {
    final hostSummary = formatHostSummary(_baseUrlController.text);
    final isOnline = _hostStatus == _HostStatus.online;
    final isUnpaired = _hostStatus == _HostStatus.unpaired;
    return <Widget>[
      _SettingsSectionCard(
        title: 'Pareamento com o computador',
        icon: Icons.devices_outlined,
        children: [
          Text(
            isUnpaired
                ? 'Nenhum computador pareado'
                : 'Computador conectado: $hostSummary',
            style: textTheme.bodyLarge,
          ),
          const SizedBox(height: DestiladorTokens.space1),
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isOnline ? palette.action : palette.warning,
                ),
              ),
              const SizedBox(width: DestiladorTokens.space2),
              Expanded(
                child: Text(
                  switch (_hostStatus) {
                    _HostStatus.online => 'Rede privada · Online',
                    _HostStatus.offline => 'Rede privada · Offline',
                    _HostStatus.unpaired => 'Não pareado',
                  },
                  style: textTheme.bodyMedium?.copyWith(
                    color: palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space3),
          if (widget.onConnectOrPair != null) ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('settings_connect_pair_button'),
                onPressed: widget.onConnectOrPair,
                icon: const Icon(Icons.vpn_key_outlined),
                label: const Text('Conectar / Parear'),
              ),
            ),
            const SizedBox(height: DestiladorTokens.space2),
          ],
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('settings_test_provider_button'),
              onPressed: _testingProvider ? null : _testProvider,
              icon: const Icon(Icons.network_check),
              label: Text(_testingProvider ? 'Testando…' : 'Testar conexão'),
            ),
          ),
          const SizedBox(height: DestiladorTokens.space2),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('settings_disconnect_local_button'),
              onPressed: _disconnectLocalDevice,
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.danger,
                side: BorderSide(color: palette.danger),
              ),
              icon: const Icon(Icons.logout),
              label: const Text('Desconectar deste dispositivo'),
            ),
          ),
          if (_providerTestResult != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            _buildProviderTestResult(textTheme, palette),
          ],
        ],
      ),
      const SizedBox(height: DestiladorTokens.space4),
      _SettingsSectionCard(
        key: const Key('settings_paired_host_details_card'),
        title: 'Detalhes do motor pareado',
        icon: Icons.dns_outlined,
        children: [
          _PairedHostDetailRow(label: 'Host', value: hostSummary),
          const Divider(height: DestiladorTokens.space4),
          _PairedHostDetailRow(
            label: 'Provedor ativo',
            value: formatProviderProfileLabel(_selectedProvider),
          ),
          const Divider(height: DestiladorTokens.space4),
          _PairedHostDetailRow(
            label: 'Provedores remotos',
            value: _remoteEnabled ? 'Ativado' : 'Desativado',
          ),
          const SizedBox(height: DestiladorTokens.space3),
          Text(
            'Alterações de motor, provedor e backup são feitas no computador.',
            style: textTheme.bodySmall,
          ),
        ],
      ),
      const SizedBox(height: DestiladorTokens.space4),
      _SettingsSectionCard(
        title: 'Sessões',
        icon: Icons.shield_outlined,
        children: _buildSessionsList(textTheme, palette),
      ),
    ];
  }

  List<Widget> _buildDesktopCards(
    TextTheme textTheme,
    DestiladorThemeColors palette,
  ) {
    final listedBackups = <BackupInfo>[
      ?_lastBackup,
      ..._backups.where((b) => b.filename != _lastBackup?.filename),
    ];
    return <Widget>[
      // Seção 1 — Motor e Provedor
      _SettingsSectionCard(
        title: 'Motor e Provedor',
        icon: Icons.dns_outlined,
        children: [
          TextField(
            key: const Key('settings_base_url_field'),
            controller: _baseUrlController,
            onChanged: (_) {
              if (_baseUrlError != null) {
                setState(() => _baseUrlError = null);
              }
            },
            decoration: InputDecoration(
              labelText: 'URL do motor',
              hintText: 'http://127.0.0.1:8765',
              errorText: _baseUrlError,
            ),
          ),
          const SizedBox(height: DestiladorTokens.space3),
          OutlinedButton.icon(
            key: const Key('settings_save_url_button'),
            onPressed: _saveBaseUrl,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Salvar URL'),
          ),
          const SizedBox(height: DestiladorTokens.space4),
          Text('Provedor padrão', style: textTheme.labelLarge),
          const SizedBox(height: DestiladorTokens.space2),
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: _availableProviderOptions()
                .map((option) {
                  final selected = _selectedProvider == option.id;
                  return ChoiceChip(
                    key: Key('settings_provider_${option.id}'),
                    label: Text(option.label),
                    selected: selected,
                    onSelected: (_) => _selectProvider(option.id),
                  );
                })
                .toList(growable: false),
          ),
          if (isRemoteProviderProfile(_selectedProvider)) ...[
            const SizedBox(height: DestiladorTokens.space3),
            TextField(
              key: const Key('settings_provider_api_key_field'),
              controller: _providerApiKeyController,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Chave de API para teste (opcional)',
                hintText: 'Usada apenas neste teste; nunca salva em disco',
                helperText: 'Deixe em branco para testar a chave já configurada no motor.',
              ),
            ),
          ],
          const SizedBox(height: DestiladorTokens.space3),
          FilledButton.icon(
            key: const Key('settings_test_provider_button'),
            onPressed: _testingProvider ? null : _testProvider,
            icon: const Icon(Icons.network_check),
            label: Text(_testingProvider ? 'Testando…' : 'Testar conexão'),
          ),
          if (_providerTestResult != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            _buildProviderTestResult(textTheme, palette),
          ],
        ],
      ),
      const SizedBox(height: DestiladorTokens.space4),

      // Seção 2 — Privacidade e Integrações
      _SettingsSectionCard(
        title: 'Privacidade e Integrações',
        icon: Icons.privacy_tip_outlined,
        children: [
          SwitchListTile(
            key: const Key('settings_remote_toggle'),
            contentPadding: EdgeInsets.zero,
            value: _remoteEnabled,
            title: const Text('Permitir provedores remotos'),
            subtitle: const Text(
              'Desligado por padrão. Ao ativar, trechos de transcrição podem '
              'ser enviados a provedores externos selecionados.',
            ),
            onChanged: _toggleRemote,
          ),
          const Divider(height: DestiladorTokens.space4),
          SwitchListTile(
            key: const Key('settings_integrations_toggle'),
            contentPadding: EdgeInsets.zero,
            value: false,
            title: const Text('Integrações Lúmen / Segundamente'),
            subtitle: const Text(
              'Indisponível nesta versão. A entrega externa ainda não foi '
              'implementada; use Exportação em Markdown/JSON.',
            ),
            onChanged: null,
          ),
        ],
      ),
      const SizedBox(height: DestiladorTokens.space4),

      // Seção 3 — Dados e Pareamento
      _SettingsSectionCard(
        title: 'Dados e Pareamento',
        icon: Icons.backup_outlined,
        children: [
          Text('Backup da biblioteca', style: textTheme.titleMedium),
          const SizedBox(height: DestiladorTokens.space2),
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: [
              FilledButton.icon(
                key: const Key('settings_create_backup_button'),
                onPressed: _creatingBackup ? null : _createBackup,
                icon: const Icon(Icons.archive_outlined),
                label: Text(_creatingBackup ? 'Criando…' : 'Criar backup'),
              ),
              OutlinedButton.icon(
                key: const Key('settings_restore_backup_button'),
                onPressed: _restoringBackup ? null : _confirmRestoreBackup,
                icon: const Icon(Icons.restore),
                label: Text(
                  _restoringBackup ? 'Restaurando…' : 'Restaurar backup',
                ),
              ),
            ],
          ),
          if (_backupsError != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            InlineErrorBanner(
              key: const Key('settings_backups_error'),
              message: _backupsError!,
              onRetry: _loadingBackups ? null : _loadBackups,
              retryButtonKey: const Key('settings_backups_retry_button'),
            ),
          ],
          if (listedBackups.isNotEmpty) ...[
            const SizedBox(height: DestiladorTokens.space3),
            for (final backup in listedBackups)
              Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
                child: Container(
                  key: backup.filename == _lastBackup?.filename
                      ? const Key('settings_last_backup_info')
                      : Key('settings_backup_item_${backup.filename}'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: palette.surfaceLow,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Arquivo: ${backup.filename}',
                        style: textTheme.bodyMedium,
                      ),
                      if (backup.bytes > 0 || backup.createdAt.isNotEmpty) ...[
                        const SizedBox(height: DestiladorTokens.space1),
                        Text(
                          <String>[
                            if (backup.bytes > 0) formatByteSize(backup.bytes),
                            if (backup.createdAt.isNotEmpty) backup.createdAt,
                          ].join(' · '),
                          style: textTheme.bodySmall,
                        ),
                      ],
                      if (backup.dbSha256.isNotEmpty)
                        ExpansionTile(
                          key: backup.filename == _lastBackup?.filename
                              ? const Key('settings_backup_technical_details')
                              : Key(
                                  'settings_backup_technical_details_${backup.filename}',
                                ),
                          tilePadding: EdgeInsets.zero,
                          childrenPadding: const EdgeInsets.only(
                            top: DestiladorTokens.space1,
                          ),
                          shape: const Border(),
                          collapsedShape: const Border(),
                          initiallyExpanded: false,
                          title: Text(
                            'Detalhes técnicos',
                            style: textTheme.bodySmall,
                          ),
                          children: [
                            Align(
                              alignment: Alignment.centerLeft,
                              child: SelectableText(
                                'SHA-256: ${backup.dbSha256}',
                                style: textTheme.bodySmall?.copyWith(
                                  fontFeatures: DestiladorTokens.tabularFigures,
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
          ],
          const Divider(height: DestiladorTokens.space6),
          Text('Pareamento de dispositivos', style: textTheme.titleMedium),
          const SizedBox(height: DestiladorTokens.space2),
          OutlinedButton.icon(
            key: const Key('settings_generate_pairing_button'),
            onPressed: _generatingPairing ? null : _generatePairingCode,
            icon: const Icon(Icons.qr_code_2),
            label: Text(
              _generatingPairing ? 'Gerando…' : 'Gerar código de pareamento',
            ),
          ),
          if (_pairingCode != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            Container(
              key: const Key('settings_pairing_code_info'),
              width: double.infinity,
              padding: const EdgeInsets.all(DestiladorTokens.space3),
              decoration: BoxDecoration(
                color: palette.accentSurface,
                borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
                border: Border.all(color: palette.action),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    'Código: ${_pairingCode!.code}',
                    key: const Key('settings_pairing_code_value'),
                    style: textTheme.titleLarge?.copyWith(
                      color: palette.action,
                      fontFeatures: DestiladorTokens.tabularFigures,
                    ),
                  ),
                  if (_pairingCode!.expiresAt.isNotEmpty) ...[
                    const SizedBox(height: DestiladorTokens.space1),
                    Text(
                      'Expira em: ${_pairingCode!.expiresAt}',
                      style: textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: DestiladorTokens.space2),
                  OutlinedButton.icon(
                    key: const Key('settings_copy_pairing_code_button'),
                    onPressed: _copyPairingCode,
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: const Text('Copiar código'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: DestiladorTokens.space4),
          Text('Sessões', style: textTheme.titleMedium),
          const SizedBox(height: DestiladorTokens.space2),
          ..._buildSessionsList(textTheme, palette),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);

    if (_loading) {
      return Center(child: CircularProgressIndicator(color: palette.action));
    }

    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Pouca altura (celular deitado ou texto grande): o título rola com o conteúdo e os
        // avisos fixos ocupam no máximo 40% da tela.
        final compact =
            constraints.maxHeight < math.max(480.0, 300.0 * textScale);
        final hasNotice = _errorMessage != null || _statusMessage != null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!compact)
              _buildPinnedHeader(textTheme, palette)
            else if (hasNotice)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * 0.4,
                ),
                child: SingleChildScrollView(
                  key: const Key('settings_compact_notices'),
                  child: _buildPinnedHeader(
                    textTheme,
                    palette,
                    showTitle: false,
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                key: const Key('settings_content_list'),
                padding: const EdgeInsets.fromLTRB(
                  DestiladorTokens.space4,
                  DestiladorTokens.space2,
                  DestiladorTokens.space4,
                  DestiladorTokens.space4,
                ),
                children: [
                  if (compact) ...[
                    Text('Ajustes', style: textTheme.headlineMedium),
                    const SizedBox(height: DestiladorTokens.space3),
                  ],
                  ...(_isMobileCompanion
                      ? _buildMobileCompanionCards(context, textTheme, palette)
                      : _buildDesktopCards(textTheme, palette)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RestoreBackupDialog extends StatefulWidget {
  const _RestoreBackupDialog({
    required this.availableBackups,
    required this.initialFilename,
  });

  final List<BackupInfo> availableBackups;
  final String initialFilename;

  @override
  State<_RestoreBackupDialog> createState() => _RestoreBackupDialogState();
}

class _RestoreBackupDialogState extends State<_RestoreBackupDialog> {
  late final TextEditingController _controller;
  String? _filenameError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialFilename);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    return AlertDialog(
      title: const Text('Restaurar backup?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'A restauração substitui os dados atuais após validação de integridade.',
              ),
              if (widget.availableBackups.isNotEmpty) ...[
                const SizedBox(height: DestiladorTokens.space3),
                Text(
                  'Backups disponíveis',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: DestiladorTokens.space2),
                for (final b in widget.availableBackups)
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space1,
                    ),
                    child: ChoiceChip(
                      key: Key('settings_backup_choice_${b.filename}'),
                      label: Text(
                        b.bytes > 0
                            ? '${b.filename} (${formatByteSize(b.bytes)})'
                            : b.filename,
                      ),
                      selected: _controller.text.trim() == b.filename,
                      onSelected: (_) {
                        setState(() {
                          _controller.text = b.filename;
                          _filenameError = null;
                        });
                      },
                    ),
                  ),
              ],
              const SizedBox(height: DestiladorTokens.space3),
              TextField(
                key: const Key('settings_restore_filename_field'),
                controller: _controller,
                onChanged: (_) {
                  setState(() {
                    _filenameError = null;
                  });
                },
                decoration: InputDecoration(
                  labelText: 'Arquivo de backup',
                  hintText: 'destilador-backup.sqlite3',
                  errorText: _filenameError,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('settings_restore_confirm_button'),
          style: FilledButton.styleFrom(
            backgroundColor: palette.danger,
            foregroundColor: palette.onDanger,
          ),
          onPressed: () {
            final value = _controller.text.trim();
            if (value.isEmpty) {
              setState(() {
                _filenameError = 'Informe o nome do arquivo de backup.';
              });
              return;
            }
            Navigator.of(context).pop(value);
          },
          child: const Text('Confirmar restauração'),
        ),
      ],
    );
  }
}

class _PairedHostDetailRow extends StatelessWidget {
  const _PairedHostDetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    if (textScale >= DestiladorTokens.autoCollapseTextScale) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: textTheme.bodyMedium?.copyWith(color: palette.textSecondary),
          ),
          const SizedBox(height: DestiladorTokens.space1),
          Text(value, style: textTheme.bodyMedium),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: Text(
            label,
            style: textTheme.bodyMedium?.copyWith(color: palette.textSecondary),
          ),
        ),
        const SizedBox(width: DestiladorTokens.space3),
        Expanded(
          flex: 3,
          child: Text(
            value,
            style: textTheme.bodyMedium,
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}

class _SettingsSectionCard extends StatelessWidget {
  const _SettingsSectionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    return Material(
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        side: BorderSide(color: palette.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: palette.action),
                const SizedBox(width: DestiladorTokens.space2),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: DestiladorTokens.space3),
            ...children,
          ],
        ),
      ),
    );
  }
}
