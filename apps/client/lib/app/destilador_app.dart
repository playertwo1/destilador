import 'package:flutter/material.dart';

import '../core/api_client.dart';
import '../core/models.dart';
import '../core/session_store.dart';
import '../core/theme.dart';
import '../features/import/import_screen.dart';
import '../features/lenses/lenses_screen.dart';
import '../features/library/library_screen.dart';
import '../features/processing/processing_screen.dart';

enum DestiladorTab { library, search, ask, settings }

enum _ActivePanel { none, importSource, lenses, processing, sourceDetail }

/// Shell adaptativo do Destilador (`design.md` e §6).
///
/// - Desktop (`>= 1100 px`): `NavigationRail` lateral + lista + painel de
///   leitura/ação.
/// - Mobile/estreito (`< 1100 px`): `NavigationBar` inferior com 4 destinos
///   (`Biblioteca`, `Buscar`, `Consultar`, `Ajustes`).
class DestiladorApp extends StatelessWidget {
  const DestiladorApp({
    super.key,
    this.apiClient,
    this.stateStore,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient? apiClient;
  final ClientStateStore? stateStore;
  final Widget Function(
    BuildContext context,
    String sourceId,
    String sourceTitle,
    void Function(String jobId) onStarted,
  )? lensesBuilder;
  final Widget Function(
    BuildContext context,
    String jobId,
    VoidCallback onFinished,
  )? processingBuilder;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Destilador',
      debugShowCheckedModeBanner: false,
      theme: buildDestiladorTheme(),
      home: DestiladorShell(
        apiClient: apiClient ?? HttpDestiladorApiClient(),
        stateStore: stateStore ?? FileClientStateStore(),
        lensesBuilder: lensesBuilder,
        processingBuilder: processingBuilder,
      ),
    );
  }
}

class DestiladorShell extends StatefulWidget {
  const DestiladorShell({
    super.key,
    required this.apiClient,
    required this.stateStore,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient apiClient;
  final ClientStateStore stateStore;
  final Widget Function(
    BuildContext context,
    String sourceId,
    String sourceTitle,
    void Function(String jobId) onStarted,
  )? lensesBuilder;
  final Widget Function(
    BuildContext context,
    String jobId,
    VoidCallback onFinished,
  )? processingBuilder;

  @override
  State<DestiladorShell> createState() => _DestiladorShellState();
}

class _DestiladorShellState extends State<DestiladorShell> {
  DestiladorTab _tab = DestiladorTab.library;
  _ActivePanel _panel = _ActivePanel.none;
  String? _activeJobId;
  String? _viewedJobId;
  String? _selectedSourceId;
  String? _selectedSourceTitle;
  SourceItem? _selectedSource;
  int _libraryRefreshToken = 0;
  bool _sessionReady = false;

  @override
  void initState() {
    super.initState();
    _bootstrapSession();
  }

  Future<void> _bootstrapSession() async {
    final savedBaseUrl = await widget.stateStore.loadBaseUrl();
    final savedToken = await widget.stateStore.loadToken();
    final savedJobId = await widget.stateStore.loadActiveJobId();

    if (widget.apiClient is HttpDestiladorApiClient) {
      final httpClient = widget.apiClient as HttpDestiladorApiClient;
      if (savedBaseUrl != null && savedBaseUrl.isNotEmpty) {
        httpClient.setBaseUrl(savedBaseUrl);
      }
      if (savedToken != null && savedToken.isNotEmpty) {
        httpClient.setToken(savedToken);
      }
    }

    if (!mounted) return;
    setState(() {
      _sessionReady = true;
      if (savedJobId != null && savedJobId.isNotEmpty) {
        _activeJobId = savedJobId;
        _viewedJobId = savedJobId;
        _panel = _ActivePanel.processing;
      }
    });
  }

  void _openImport() {
    setState(() {
      _tab = DestiladorTab.library;
      _panel = _ActivePanel.importSource;
    });
  }

  void _onImported(String sourceId, String title) {
    setState(() {
      _selectedSourceId = sourceId;
      _selectedSourceTitle = title;
      _libraryRefreshToken += 1;
      _panel = _ActivePanel.lenses;
    });
  }

  void _onOpenSource(SourceItem source) {
    setState(() {
      _selectedSource = source;
      _selectedSourceId = source.id;
      _selectedSourceTitle = source.title;
      _panel = _ActivePanel.sourceDetail;
    });
  }

  void _onOpenExistingSource(String sourceId) {
    setState(() {
      _selectedSourceId = sourceId;
      _selectedSourceTitle = sourceId;
      _panel = _ActivePanel.sourceDetail;
    });
  }

  Future<void> _onJobStarted(String jobId) async {
    await widget.stateStore.saveActiveJobId(jobId);
    if (!mounted) return;
    setState(() {
      _activeJobId = jobId;
      _viewedJobId = jobId;
      _panel = _ActivePanel.processing;
    });
  }

  Future<void> _onJobFinished() async {
    await widget.stateStore.saveActiveJobId(null);
    if (!mounted) return;
    setState(() {
      _activeJobId = null;
      _viewedJobId = null;
      _libraryRefreshToken += 1;
      _panel = _selectedSourceId != null
          ? _ActivePanel.sourceDetail
          : _ActivePanel.none;
    });
  }

  void _onOpenPartialTranscript([String? sourceId]) {
    setState(() {
      if (sourceId != null &&
          sourceId.isNotEmpty &&
          sourceId != _selectedSourceId) {
        _selectedSourceId = sourceId;
        _selectedSourceTitle = null;
        _selectedSource = null;
      }
      _libraryRefreshToken += 1;
      _panel = _ActivePanel.sourceDetail;
    });
  }

  void _onJobChanged(String newJobId) {
    if (!mounted) return;
    setState(() {
      _activeJobId = newJobId;
      _viewedJobId = newJobId;
      _libraryRefreshToken += 1;
    });
  }

  void _onJobUpdated(JobStatus job) {
    if (!mounted) return;
    final stateLower = job.state.toLowerCase();
    setState(() {
      if (job.sourceId.isNotEmpty &&
          (_selectedSourceId == null || _selectedSourceId!.isEmpty)) {
        _selectedSourceId = job.sourceId;
      }
      if (stateLower == 'canceled' ||
          stateLower == 'failed' ||
          stateLower == 'succeeded') {
        if (_activeJobId == job.jobId) {
          _activeJobId = null;
        }
        _libraryRefreshToken += 1;
      } else {
        if (_activeJobId != job.jobId) {
          _activeJobId = job.jobId;
        }
        if (_viewedJobId != job.jobId) {
          _viewedJobId = job.jobId;
        }
      }
    });
  }

  Future<void> _showConnectPairDialog() async {
    final initialBaseUrl = widget.apiClient is HttpDestiladorApiClient
        ? (widget.apiClient as HttpDestiladorApiClient).baseUrl
        : (await widget.stateStore.loadBaseUrl()) ?? 'http://127.0.0.1:8765';
    if (!mounted) return;

    final connected = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _ConnectPairDialog(
        apiClient: widget.apiClient,
        stateStore: widget.stateStore,
        initialBaseUrl: initialBaseUrl,
      ),
    );
    if (connected == true && mounted) {
      setState(() {
        _libraryRefreshToken += 1;
      });
    }
  }

  void _closePanel() {
    setState(() {
      _panel = _ActivePanel.none;
    });
  }

  Widget _buildPrimaryTab() {
    switch (_tab) {
      case DestiladorTab.library:
        return LibraryScreen(
          apiClient: widget.apiClient,
          onNewContent: _openImport,
          onOpenSource: _onOpenSource,
          onConnectOrPair: _showConnectPairDialog,
          activeJobId: _activeJobId,
          onOpenActiveJob: (jobId) {
            setState(() {
              _activeJobId = jobId;
              _viewedJobId = jobId;
              _panel = _ActivePanel.processing;
            });
          },
          refreshToken: _libraryRefreshToken,
        );
      case DestiladorTab.search:
        return const _PlaceholderPanel(
          title: 'Buscar',
          subtitle:
              'Busca textual com trechos e referências temporais (PR-08 / Tela 07).',
          icon: Icons.search,
        );
      case DestiladorTab.ask:
        return const _PlaceholderPanel(
          title: 'Consultar',
          subtitle:
              'Perguntas e respostas fundamentadas com citações verificáveis (PR-08 / Tela 08).',
          icon: Icons.chat_bubble_outline,
        );
      case DestiladorTab.settings:
        return const _PlaceholderPanel(
          title: 'Ajustes',
          subtitle:
              'Motor local, privacidade, backups e pareamento (PR-08 / Tela 10).',
          icon: Icons.settings_outlined,
        );
    }
  }

  Widget? _buildDetailPanel(BuildContext context) {
    switch (_panel) {
      case _ActivePanel.none:
        return null;
      case _ActivePanel.importSource:
        return ImportScreen(
          apiClient: widget.apiClient,
          onImported: _onImported,
          onOpenExistingSource: _onOpenExistingSource,
          onBack: _closePanel,
        );
      case _ActivePanel.lenses:
        final sourceId = _selectedSourceId ?? '';
        final title = _selectedSourceTitle ?? sourceId;
        if (widget.lensesBuilder != null) {
          return widget.lensesBuilder!(
            context,
            sourceId,
            title,
            _onJobStarted,
          );
        }
        return LensesScreen(
          api: widget.apiClient,
          stateStore: widget.stateStore,
          sourceId: sourceId.isEmpty ? null : sourceId,
          sourceTitle: title,
          onJobStarted: _onJobStarted,
          onBack: _closePanel,
        );
      case _ActivePanel.processing:
        final jobId = _viewedJobId ?? _activeJobId ?? '';
        if (widget.processingBuilder != null && jobId.isNotEmpty) {
          return widget.processingBuilder!(context, jobId, _onJobFinished);
        }
        if (jobId.isNotEmpty) {
          return ProcessingScreen(
            api: widget.apiClient,
            stateStore: widget.stateStore,
            jobId: jobId,
            onOpenResult: _onJobFinished,
            onOpenTranscript: _onOpenPartialTranscript,
            onOpenTranscriptForSource: _onOpenPartialTranscript,
            onBackToLibrary: _closePanel,
            onJobChanged: _onJobChanged,
            onJobUpdated: _onJobUpdated,
          );
        }
        return _PlaceholderPanel(
          title: 'Processamento',
          subtitle: 'Nenhum job ativo no momento.',
          icon: Icons.sync,
          onBack: _closePanel,
        );
      case _ActivePanel.sourceDetail:
        final title = _selectedSourceTitle ?? _selectedSource?.title ?? 'Fonte';
        return _PlaceholderPanel(
          title: title,
          subtitle:
              'Resultado, transcrição e exportação desta fonte serão exibidos aqui (PR-08 / Telas 05, 06 e 09).',
          icon: Icons.article_outlined,
          onBack: _closePanel,
          actionLabel: 'Escolher lentes',
          onAction: () => setState(() => _panel = _ActivePanel.lenses),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_sessionReady) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: DestiladorColors.action),
        ),
      );
    }

    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= DestiladorTokens.desktopBreakpoint;
    final detail = _buildDetailPanel(context);

    if (isDesktop) {
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: [
              NavigationRail(
                key: const Key('shell_navigation_rail'),
                selectedIndex: _tab.index,
                labelType: NavigationRailLabelType.all,
                minWidth: 96,
                onDestinationSelected: (index) {
                  setState(() {
                    _tab = DestiladorTab.values[index];
                    if (_tab != DestiladorTab.library) {
                      _panel = _ActivePanel.none;
                    }
                  });
                },
                leading: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: IconButton(
                    tooltip: 'Novo conteúdo',
                    onPressed: _openImport,
                    icon: const Icon(
                      Icons.add_circle_outline,
                      color: DestiladorColors.action,
                    ),
                  ),
                ),
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.library_books_outlined),
                    selectedIcon: Icon(Icons.library_books),
                    label: Text('Biblioteca'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.search),
                    selectedIcon: Icon(Icons.search),
                    label: Text('Buscar'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.chat_bubble_outline),
                    selectedIcon: Icon(Icons.chat_bubble),
                    label: Text('Consultar'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: Text('Ajustes'),
                  ),
                ],
              ),
              const VerticalDivider(width: 1),
              SizedBox(
                width: 360,
                child: _buildPrimaryTab(),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: detail ??
                    const _PlaceholderPanel(
                      title: 'Leitura com origem visível',
                      subtitle:
                          'Selecione uma fonte na Biblioteca ou importe um novo conteúdo.',
                      icon: Icons.menu_book_outlined,
                    ),
              ),
            ],
          ),
        ),
      );
    }

    return PopScope(
      canPop: _panel == _ActivePanel.none,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _panel != _ActivePanel.none) {
          _closePanel();
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: detail ?? _buildPrimaryTab(),
        ),
        bottomNavigationBar: detail != null
            ? null
            : NavigationBar(
                key: const Key('shell_navigation_bar'),
                selectedIndex: _tab.index,
                onDestinationSelected: (index) {
                  setState(() => _tab = DestiladorTab.values[index]);
                },
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.library_books_outlined),
                    selectedIcon: Icon(Icons.library_books),
                    label: 'Biblioteca',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.search),
                    selectedIcon: Icon(Icons.search),
                    label: 'Buscar',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.chat_bubble_outline),
                    selectedIcon: Icon(Icons.chat_bubble),
                    label: 'Consultar',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: 'Ajustes',
                  ),
                ],
              ),
      ),
    );
  }
}

class _ConnectPairDialog extends StatefulWidget {
  const _ConnectPairDialog({
    required this.apiClient,
    required this.stateStore,
    required this.initialBaseUrl,
  });

  final DestiladorApiClient apiClient;
  final ClientStateStore stateStore;
  final String initialBaseUrl;

  @override
  State<_ConnectPairDialog> createState() => _ConnectPairDialogState();
}

class _ConnectPairDialogState extends State<_ConnectPairDialog> {
  late final TextEditingController _baseUrlController =
      TextEditingController(text: widget.initialBaseUrl);
  final TextEditingController _credentialController = TextEditingController();
  final TextEditingController _deviceNameController =
      TextEditingController(text: 'Destilador Flutter');

  bool _usePairingCode = true;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _baseUrlController.dispose();
    _credentialController.dispose();
    _deviceNameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final baseUrl = _baseUrlController.text.trim();
    final secret = _credentialController.text.trim();
    if (baseUrl.isEmpty || secret.isEmpty) {
      setState(() {
        _error = 'Informe a URL do motor local e o código ou token.';
      });
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await widget.stateStore.saveBaseUrl(baseUrl);
      if (widget.apiClient is HttpDestiladorApiClient) {
        (widget.apiClient as HttpDestiladorApiClient).setBaseUrl(baseUrl);
      }

      final String resolvedToken;
      if (_usePairingCode) {
        final deviceName = _deviceNameController.text.trim().isEmpty
            ? 'Destilador Flutter'
            : _deviceNameController.text.trim();
        resolvedToken =
            await widget.apiClient.exchangePairingCode(secret, deviceName);
      } else {
        resolvedToken = secret;
        if (widget.apiClient is HttpDestiladorApiClient) {
          (widget.apiClient as HttpDestiladorApiClient).setToken(resolvedToken);
        }
      }

      await widget.stateStore.saveToken(resolvedToken);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Falha ao conectar/parear: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('connect_pair_dialog'),
      title: const Text('Conectar / Parear'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('pair_base_url_field'),
              controller: _baseUrlController,
              enabled: !_submitting,
              decoration: const InputDecoration(
                labelText: 'URL do motor local',
                hintText: 'http://127.0.0.1:8765',
              ),
            ),
            const SizedBox(height: DestiladorTokens.space3),
            Wrap(
              spacing: DestiladorTokens.space2,
              runSpacing: DestiladorTokens.space2,
              children: [
                ChoiceChip(
                  key: const Key('pair_mode_code'),
                  label: const Text('Código de pareamento'),
                  selected: _usePairingCode,
                  onSelected: _submitting
                      ? null
                      : (_) => setState(() => _usePairingCode = true),
                ),
                ChoiceChip(
                  key: const Key('pair_mode_token'),
                  label: const Text('Token de sessão'),
                  selected: !_usePairingCode,
                  onSelected: _submitting
                      ? null
                      : (_) => setState(() => _usePairingCode = false),
                ),
              ],
            ),
            const SizedBox(height: DestiladorTokens.space3),
            TextField(
              key: const Key('pair_credential_field'),
              controller: _credentialController,
              enabled: !_submitting,
              decoration: InputDecoration(
                labelText: _usePairingCode
                    ? 'Código de pareamento'
                    : 'Token de sessão local',
                hintText: _usePairingCode
                    ? 'Cole o código exibido pelo servidor'
                    : 'Cole o token Bearer local',
              ),
            ),
            if (_usePairingCode) ...[
              const SizedBox(height: DestiladorTokens.space3),
              TextField(
                key: const Key('pair_device_name_field'),
                controller: _deviceNameController,
                enabled: !_submitting,
                decoration: const InputDecoration(
                  labelText: 'Nome do dispositivo',
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: DestiladorTokens.space3),
              Text(
                _error!,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: DestiladorColors.danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed:
              _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('pair_submit_button'),
          onPressed: _submitting ? null : _submit,
          child: Text(_submitting ? 'Conectando...' : 'Conectar'),
        ),
      ],
    );
  }
}

class _PlaceholderPanel extends StatelessWidget {
  const _PlaceholderPanel({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.onBack,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback? onBack;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(DestiladorTokens.space6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onBack != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: 'Voltar',
                    onPressed: onBack,
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
              Icon(icon, size: 42, color: DestiladorColors.textSecondary),
              const SizedBox(height: DestiladorTokens.space3),
              Text(
                title,
                style: textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                subtitle,
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: DestiladorTokens.space4),
                FilledButton(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
