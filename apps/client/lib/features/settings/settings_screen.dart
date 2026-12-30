import 'dart:io';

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

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _providerApiKeyController =
      TextEditingController();

  String _selectedProvider = 'local_ollama';
  bool _remoteEnabled = false;

  bool _loading = true;
  bool _testingProvider = false;
  bool _creatingBackup = false;
  bool _restoringBackup = false;
  bool _generatingPairing = false;
  String? _revokingSessionId;

  ProviderTestResult? _providerTestResult;
  BackupInfo? _lastBackup;
  List<BackupInfo> _backups = const <BackupInfo>[];
  PairingCodeInfo? _pairingCode;
  List<SessionRecord> _sessions = const <SessionRecord>[];
  String? _statusMessage;
  String? _errorMessage;
  String? _baseUrlFieldError;
  String? _backupsError;
  bool _hasLoadError = false;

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
    await _loadBackups();

    if (mounted) {
      setState(() => _loading = false);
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
    if (_isMobileCompanion) return;
    if (mounted) {
      setState(() => _backupsError = null);
    }
    try {
      final items = await widget.readingApi.listBackups();
      if (!mounted) return;
      setState(() {
        _backups = items;
        _backupsError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _backupsError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _backupsError = 'Erro ao listar backups: $e');
    }
  }

  Future<void> _disconnectLocalDevice() async {
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Desconectar deste dispositivo?',
      itemLabel: formatHostSummary(_baseUrlController.text),
      message:
          'O token de acesso local será removido deste dispositivo. '
          'Você precisará parear novamente para reconectar ao computador.',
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
    final parsed = Uri.tryParse(url);
    final isValid =
        parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.host.trim().isNotEmpty;
    if (!isValid) {
      setState(() {
        _baseUrlFieldError = 'Informe um endereço http:// ou https:// válido (ex.: http://127.0.0.1:8765).';
        _errorMessage = 'Informe uma URL válida para o motor.';
      });
      return;
    }
    await widget.stateStore.saveBaseUrl(url);
    final client = widget.apiClient;
    if (client is HttpDestiladorApiClient) {
      client.setBaseUrl(url);
    }
    if (!mounted) return;
    setState(() {
      _baseUrlFieldError = null;
      _errorMessage = null;
      _statusMessage = 'URL do motor salva.';
    });
    widget.onAuthUpdated?.call();
    await _loadInitial();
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
      setState(() {
        _providerTestResult = res;
        _testingProvider = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _testingProvider = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao testar provedor: $e';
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
    final controller = TextEditingController(text: initialFilename);
    final palette = DestiladorThemeColors.of(context);
    String? dialogError;
    final filename = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final currentValue = controller.text.trim();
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
                    if (availableBackups.isNotEmpty) ...[
                      const SizedBox(height: DestiladorTokens.space3),
                      Text(
                        'Backups disponíveis',
                        style: Theme.of(dialogContext).textTheme.labelLarge,
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      for (final b in availableBackups)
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
                            selected: currentValue == b.filename,
                            onSelected: (_) {
                              setDialogState(() {
                                controller.text = b.filename;
                                dialogError = null;
                              });
                            },
                          ),
                        ),
                    ],
                    const SizedBox(height: DestiladorTokens.space3),
                    TextField(
                      key: const Key('settings_restore_filename_field'),
                      controller: controller,
                      onChanged: (_) {
                        setDialogState(() {
                          dialogError = null;
                        });
                      },
                      decoration: InputDecoration(
                        labelText: 'Arquivo de backup',
                        hintText: 'destilador-backup.sqlite3',
                        errorText: dialogError,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                key: const Key('settings_restore_confirm_button'),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.danger,
                  foregroundColor: palette.onDanger,
                ),
                onPressed: currentValue.isEmpty
                    ? null
                    : () {
                        final value = controller.text.trim();
                        if (value.isEmpty) {
                          setDialogState(() {
                            dialogError =
                                'Informe o nome do arquivo de backup.';
                          });
                          return;
                        }
                        Navigator.of(dialogContext).pop(value);
                      },
                child: const Text('Confirmar restauração'),
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();

    if (filename == null || filename.isEmpty || !mounted) return;

    setState(() {
      _restoringBackup = true;
      _errorMessage = null;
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
      if (!mounted) return;
      await _loadInitial();
      if (!mounted) return;
      widget.onAuthUpdated?.call();
      setState(() {
        _restoringBackup = false;
        _statusMessage = 'Backup restaurado: $filename';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _restoringBackup = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Erro ao restaurar backup: $e';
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

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);

    if (_loading) {
      return Center(child: CircularProgressIndicator(color: palette.action));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_errorMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DestiladorTokens.space4,
              DestiladorTokens.space3,
              DestiladorTokens.space4,
              0,
            ),
            child: InlineErrorBanner(
              key: const Key('settings_error_banner'),
              message: _errorMessage!,
              onRetry: _hasLoadError ? _retryLoadInitial : null,
              retryButtonKey: const Key('settings_error_retry_button'),
            ),
          ),
        if (_statusMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DestiladorTokens.space4,
              DestiladorTokens.space3,
              DestiladorTokens.space4,
              0,
            ),
            child: Semantics(
              liveRegion: true,
              child: Container(
                key: const Key('settings_status_banner'),
                padding: const EdgeInsets.symmetric(
                  horizontal: DestiladorTokens.space3,
                  vertical: DestiladorTokens.space2,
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
                      size: 18,
                      color: palette.action,
                    ),
                    const SizedBox(width: DestiladorTokens.space2),
                    Expanded(
                      child: Text(
                        _statusMessage!,
                        style: textTheme.bodyMedium?.copyWith(
                          color: palette.text,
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
                        size: 18,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(DestiladorTokens.space4),
            children: [
              Text('Ajustes', style: textTheme.headlineMedium),
              const SizedBox(height: DestiladorTokens.space4),

              if (_isMobileCompanion) ...[
                _SettingsSectionCard(
                  title: 'Pareamento com o computador',
                  icon: Icons.devices_outlined,
                  children: [
                    Text(
                      'Computador conectado: ${formatHostSummary(_baseUrlController.text)}',
                      style: textTheme.bodyMedium,
                    ),
                    const SizedBox(height: DestiladorTokens.space3),
                    Wrap(
                      spacing: DestiladorTokens.space2,
                      runSpacing: DestiladorTokens.space2,
                      children: [
                        if (widget.onConnectOrPair != null)
                          FilledButton.icon(
                            key: const Key('settings_connect_pair_button'),
                            onPressed: widget.onConnectOrPair,
                            icon: const Icon(Icons.vpn_key_outlined),
                            label: const Text('Conectar / Parear'),
                          ),
                        OutlinedButton.icon(
                          key: const Key('settings_disconnect_local_button'),
                          onPressed: _disconnectLocalDevice,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: palette.danger,
                            side: BorderSide(color: palette.danger),
                          ),
                          icon: const Icon(Icons.logout),
                          label: const Text('Desconectar deste dispositivo'),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space4),
                _SettingsSectionCard(
                  key: const Key('settings_companion_host_card'),
                  title: 'Motor pareado',
                  icon: Icons.dns_outlined,
                  children: [
                    Text(
                      'Host: ${formatHostSummary(_baseUrlController.text)}',
                      style: textTheme.bodyMedium,
                    ),
                    const SizedBox(height: DestiladorTokens.space1),
                    Text(
                      'Provedor ativo: ${formatProviderProfileLabel(_selectedProvider)}',
                      style: textTheme.bodySmall?.copyWith(
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: DestiladorTokens.space2),
                    Text(
                      'Configurações do motor, provedores e backups são gerenciadas no aplicativo do computador.',
                      style: textTheme.bodySmall?.copyWith(
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space4),
              ] else ...[
                // Seção 1 — Motor e Provedor
                _SettingsSectionCard(
                  title: 'Motor e Provedor',
                  icon: Icons.dns_outlined,
                  children: [
                    TextField(
                      key: const Key('settings_base_url_field'),
                      controller: _baseUrlController,
                      onChanged: (_) {
                        if (_baseUrlFieldError != null) {
                          setState(() => _baseUrlFieldError = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: 'URL do motor',
                        hintText: 'http://127.0.0.1:8765',
                        errorText: _baseUrlFieldError,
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
                          hintText:
                              'Usada apenas neste teste; nunca salva em disco',
                          helperText: 'Deixe em branco para testar a chave já configurada no motor.',
                        ),
                      ),
                    ],
                    const SizedBox(height: DestiladorTokens.space3),
                    FilledButton.icon(
                      key: const Key('settings_test_provider_button'),
                      onPressed: _testingProvider ? null : _testProvider,
                      icon: const Icon(Icons.network_check),
                      label: Text(
                        _testingProvider ? 'Testando…' : 'Testar conexão',
                      ),
                    ),
                    if (_providerTestResult != null) ...[
                      const SizedBox(height: DestiladorTokens.space3),
                      Container(
                        key: const Key('settings_provider_test_result'),
                        padding: const EdgeInsets.all(DestiladorTokens.space3),
                        decoration: BoxDecoration(
                          color: _providerTestResult!.available
                              ? palette.accentSurface
                              : palette.warningSurface,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(
                            color: _providerTestResult!.available
                                ? palette.action
                                : palette.warning,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${formatProviderProfileLabel(_providerTestResult!.profile)} — ${formatProviderStatusLabel(_providerTestResult!.status)}',
                              style: textTheme.labelLarge?.copyWith(
                                color: _providerTestResult!.available
                                    ? palette.action
                                    : palette.warning,
                              ),
                            ),
                            const SizedBox(height: DestiladorTokens.space1),
                            Text(
                              _providerTestResult!.message,
                              style: textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space4),
              ],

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
                title: _isMobileCompanion ? 'Sessões' : 'Dados e Pareamento',
                icon: _isMobileCompanion
                    ? Icons.devices_other_outlined
                    : Icons.backup_outlined,
                children: [
                  if (!_isMobileCompanion) ...[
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
                          label: Text(
                            _creatingBackup ? 'Criando…' : 'Criar backup',
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('settings_restore_backup_button'),
                          onPressed: _restoringBackup
                              ? null
                              : _confirmRestoreBackup,
                          icon: const Icon(Icons.restore),
                          label: Text(
                            _restoringBackup
                                ? 'Restaurando…'
                                : 'Restaurar backup',
                          ),
                        ),
                      ],
                    ),
                    if (_backupsError != null) ...[
                      const SizedBox(height: DestiladorTokens.space2),
                      InlineErrorBanner(
                        key: const Key('settings_backups_error_banner'),
                        message: _backupsError!,
                        onRetry: _loadBackups,
                        retryButtonKey: const Key(
                          'settings_backups_retry_button',
                        ),
                      ),
                    ],
                    if (_lastBackup != null) ...[
                      const SizedBox(height: DestiladorTokens.space3),
                      Container(
                        key: const Key('settings_last_backup_info'),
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
                              'Arquivo: ${_lastBackup!.filename}',
                              style: textTheme.bodyMedium,
                            ),
                            if (_lastBackup!.dbSha256.isNotEmpty)
                              Material(
                                type: MaterialType.transparency,
                                child: ExpansionTile(
                                  key: const Key(
                                    'settings_backup_technical_details',
                                  ),
                                  tilePadding: EdgeInsets.zero,
                                  childrenPadding: const EdgeInsets.only(
                                    bottom: DestiladorTokens.space1,
                                  ),
                                  shape: const Border(),
                                  collapsedShape: const Border(),
                                  initiallyExpanded: false,
                                  title: Text(
                                    'Detalhes técnicos',
                                    style: textTheme.bodySmall?.copyWith(
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  children: [
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: SelectableText(
                                        'SHA-256: ${_lastBackup!.dbSha256}',
                                        style: textTheme.bodySmall?.copyWith(
                                          fontFeatures:
                                              DestiladorTokens.tabularFigures,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (_backups.isNotEmpty) ...[
                      const SizedBox(height: DestiladorTokens.space3),
                      Text(
                        'Backups salvos (${_backups.length})',
                        style: textTheme.labelLarge,
                      ),
                      const SizedBox(height: DestiladorTokens.space1),
                      for (final backup in _backups)
                        Padding(
                          padding: const EdgeInsets.only(
                            bottom: DestiladorTokens.space1,
                          ),
                          child: Text(
                            backup.bytes > 0
                                ? '• ${backup.filename} (${formatByteSize(backup.bytes)})'
                                : '• ${backup.filename}',
                            key: Key('settings_backup_item_${backup.filename}'),
                            style: textTheme.bodySmall?.copyWith(
                              color: palette.textSecondary,
                              fontFeatures: DestiladorTokens.tabularFigures,
                            ),
                          ),
                        ),
                    ],
                    const Divider(height: DestiladorTokens.space6),
                    Text(
                      'Pareamento de dispositivos',
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: DestiladorTokens.space2),
                    OutlinedButton.icon(
                      key: const Key('settings_generate_pairing_button'),
                      onPressed: _generatingPairing
                          ? null
                          : _generatePairingCode,
                      icon: const Icon(Icons.qr_code_2),
                      label: Text(
                        _generatingPairing
                            ? 'Gerando…'
                            : 'Gerar código de pareamento',
                      ),
                    ),
                    if (_pairingCode != null) ...[
                      const SizedBox(height: DestiladorTokens.space3),
                      Container(
                        key: const Key('settings_pairing_code_info'),
                        padding: const EdgeInsets.all(DestiladorTokens.space3),
                        decoration: BoxDecoration(
                          color: palette.accentSurface,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(color: palette.action),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: DestiladorTokens.space2,
                              runSpacing: DestiladorTokens.space2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                SelectableText(
                                  'Código: ${_pairingCode!.code}',
                                  style: textTheme.titleLarge?.copyWith(
                                    color: palette.action,
                                    fontFeatures:
                                        DestiladorTokens.tabularFigures,
                                  ),
                                ),
                                OutlinedButton.icon(
                                  key: const Key(
                                    'settings_copy_pairing_code_button',
                                  ),
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: _pairingCode!.code),
                                    );
                                    if (!mounted) return;
                                    setState(() {
                                      _statusMessage =
                                          'Código de pareamento copiado.';
                                    });
                                  },
                                  icon: const Icon(Icons.copy, size: 16),
                                  label: const Text('Copiar código'),
                                ),
                              ],
                            ),
                            if (_pairingCode!.expiresAt.isNotEmpty) ...[
                              const SizedBox(height: DestiladorTokens.space1),
                              Text(
                                'Expira em: ${_pairingCode!.expiresAt}',
                                style: textTheme.bodySmall,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: DestiladorTokens.space4),
                    Text('Sessões', style: textTheme.titleMedium),
                    const SizedBox(height: DestiladorTokens.space2),
                  ],
                  if (_sessions.isEmpty)
                    Text('Nenhuma sessão listada.', style: textTheme.bodySmall)
                  else
                    ...List<Widget>.generate(_sessions.length, (i) {
                      final session = _sessions[i];
                      final isRevoking = _revokingSessionId == session.id;
                      final isRevoked =
                          session.revokedAt != null &&
                          session.revokedAt!.isNotEmpty;
                      return Padding(
                        padding: const EdgeInsets.only(
                          bottom: DestiladorTokens.space2,
                        ),
                        child: Container(
                          key: Key('settings_session_${session.id}'),
                          padding: const EdgeInsets.all(
                            DestiladorTokens.space3,
                          ),
                          decoration: BoxDecoration(
                            color: palette.surfaceLow,
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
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
                                  key: Key(
                                    'settings_session_revoked_${session.id}',
                                  ),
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
                                  key: Key(
                                    'settings_revoke_session_${session.id}',
                                  ),
                                  onPressed: isRevoking
                                      ? null
                                      : () => _revokeSession(session),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: palette.danger,
                                    side: BorderSide(color: palette.danger),
                                  ),
                                  child: Text(
                                    isRevoking ? 'Revogando…' : 'Revogar',
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ],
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
