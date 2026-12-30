import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api_client.dart';
import '../core/api_client_pr08.dart';
import '../core/models.dart';
import '../core/platform_file_service.dart';
import '../core/session_store.dart';
import '../core/theme.dart';
import '../core/ui_labels.dart';
import '../features/export/export_screen.dart';
import '../features/import/import_screen.dart';
import '../features/lenses/lenses_screen.dart';
import '../features/library/library_screen.dart';
import '../features/processing/processing_screen.dart';
import '../features/qa/qa_screen.dart';
import '../features/result/result_screen.dart';
import '../features/search/search_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/transcript/transcript_screen.dart';

enum DestiladorTab { library, search, ask, settings }

enum _ActivePanel {
  none,
  importSource,
  lenses,
  processing,
  sourceDetail,
  transcript,
  exportSource,
}

enum _HostReachability { checking, online, offline, revoked }

/// Shell adaptativo em três níveis do Destilador (`design.md` e §6).
///
/// - Desktop (`>= 1100 px`): `NavigationRail` lateral com `+ Novo conteúdo`
///   fixo + coluna de lista recolhível (`360 px`, com auto-recolhimento em
///   escala >= 1.5x quando a leitura ficaria < 520 px) + painel de leitura.
/// - Tablet (`600–1099 px`): `NavigationRail` + gaveta recolhível de lista +
///   painel de leitura em largura total.
/// - Compacto (`< 600 px`): `NavigationBar` inferior com 4 destinos
///   (`Biblioteca`, `Buscar`, `Consultar`, `Ajustes`).
class DestiladorApp extends StatefulWidget {
  const DestiladorApp({
    super.key,
    this.apiClient,
    this.readingApi,
    this.stateStore,
    this.fileService,
    this.requireInitialPairing,
    this.initialThemeMode = ThemeMode.dark,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient? apiClient;
  final DestiladorReadingApi? readingApi;
  final ClientStateStore? stateStore;
  final PlatformFileService? fileService;
  final bool? requireInitialPairing;
  final ThemeMode initialThemeMode;
  final Widget Function(
    BuildContext context,
    String sourceId,
    String sourceTitle,
    void Function(String jobId) onStarted,
  )?
  lensesBuilder;
  final Widget Function(
    BuildContext context,
    String jobId,
    VoidCallback onFinished,
  )?
  processingBuilder;

  @override
  State<DestiladorApp> createState() => _DestiladorAppState();
}

class _DestiladorAppState extends State<DestiladorApp> {
  late ThemeMode _themeMode;
  bool _themeModeTouchedByUser = false;
  late DestiladorApiClient _resolvedClient;
  late DestiladorReadingApi _resolvedReading;
  late ClientStateStore _resolvedStateStore;
  HttpDestiladorApiClient? _ownedClient;
  HttpDestiladorApiClient? _ownedFallbackClient;

  static ThemeMode? _parseThemeMode(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'dark':
        return ThemeMode.dark;
      case 'light':
        return ThemeMode.light;
      case 'system':
        return ThemeMode.system;
      default:
        return null;
    }
  }

  static String _serializeThemeMode(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.dark => 'dark',
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
    };
  }

  @override
  void initState() {
    super.initState();
    _themeMode = widget.initialThemeMode;
    _initDependencies();
    unawaited(_loadPersistedThemeMode());
  }

  Future<void> _loadPersistedThemeMode() async {
    try {
      final saved = await _resolvedStateStore.loadThemeMode();
      final parsed = _parseThemeMode(saved);
      if (!mounted || _themeModeTouchedByUser || parsed == null) return;
      if (parsed != _themeMode) {
        setState(() {
          _themeMode = parsed;
        });
      }
    } catch (_) {
      // Fallback seguro para ThemeMode.dark / initialThemeMode.
    }
  }

  void _initDependencies() {
    if (widget.apiClient != null) {
      _resolvedClient = widget.apiClient!;
    } else {
      _ownedClient = HttpDestiladorApiClient();
      _resolvedClient = _ownedClient!;
    }
    if (widget.readingApi != null) {
      _resolvedReading = widget.readingApi!;
    } else if (_resolvedClient is HttpDestiladorApiClient) {
      _resolvedReading = HttpDestiladorReadingApi(
        _resolvedClient as HttpDestiladorApiClient,
      );
    } else {
      _ownedFallbackClient = HttpDestiladorApiClient();
      _resolvedReading = HttpDestiladorReadingApi(_ownedFallbackClient!);
    }
    _resolvedStateStore = widget.stateStore ?? FileClientStateStore();
  }

  void _disposeOwnedClients() {
    _ownedClient?.close();
    _ownedClient = null;
    _ownedFallbackClient?.close();
    _ownedFallbackClient = null;
  }

  @override
  void didUpdateWidget(covariant DestiladorApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.apiClient != widget.apiClient ||
        oldWidget.readingApi != widget.readingApi ||
        oldWidget.stateStore != widget.stateStore) {
      _disposeOwnedClients();
      _initDependencies();
      if (oldWidget.stateStore != widget.stateStore) {
        _themeModeTouchedByUser = false;
        unawaited(_loadPersistedThemeMode());
      }
    }
  }

  @override
  void dispose() {
    _disposeOwnedClients();
    super.dispose();
  }

  void _cycleThemeMode() {
    final nextMode = switch (_themeMode) {
      ThemeMode.dark => ThemeMode.light,
      ThemeMode.light => ThemeMode.system,
      ThemeMode.system => ThemeMode.dark,
    };
    _themeModeTouchedByUser = true;
    setState(() {
      _themeMode = nextMode;
    });
    unawaited(_resolvedStateStore.saveThemeMode(_serializeThemeMode(nextMode)));
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Destilador',
      debugShowCheckedModeBanner: false,
      theme: buildDestiladorLightTheme(),
      darkTheme: buildDestiladorTheme(),
      highContrastTheme: buildDestiladorHighContrastLightTheme(),
      highContrastDarkTheme: buildDestiladorHighContrastDarkTheme(),
      themeMode: _themeMode,
      home: DestiladorShell(
        apiClient: _resolvedClient,
        readingApi: _resolvedReading,
        stateStore: _resolvedStateStore,
        fileService: widget.fileService,
        requireInitialPairing: widget.requireInitialPairing,
        themeMode: _themeMode,
        onCycleThemeMode: _cycleThemeMode,
        lensesBuilder: widget.lensesBuilder,
        processingBuilder: widget.processingBuilder,
      ),
    );
  }
}

class DestiladorShell extends StatefulWidget {
  const DestiladorShell({
    super.key,
    required this.apiClient,
    this.readingApi,
    required this.stateStore,
    this.fileService,
    this.requireInitialPairing,
    this.themeMode = ThemeMode.dark,
    this.onCycleThemeMode,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi? readingApi;
  final ClientStateStore stateStore;
  final PlatformFileService? fileService;
  final bool? requireInitialPairing;
  final ThemeMode themeMode;
  final VoidCallback? onCycleThemeMode;
  final Widget Function(
    BuildContext context,
    String sourceId,
    String sourceTitle,
    void Function(String jobId) onStarted,
  )?
  lensesBuilder;
  final Widget Function(
    BuildContext context,
    String jobId,
    VoidCallback onFinished,
  )?
  processingBuilder;

  @override
  State<DestiladorShell> createState() => _DestiladorShellState();
}

class _DestiladorShellState extends State<DestiladorShell> {
  static const MethodChannel _shareChannel = MethodChannel(
    'dev.destilador/share',
  );

  DestiladorTab _tab = DestiladorTab.library;
  _ActivePanel _panel = _ActivePanel.none;
  _ActivePanel _returnPanel = _ActivePanel.none;
  String? _activeJobId;
  String? _viewedJobId;
  String? _viewedJobSourceId;
  List<String> _queuedJobIds = const <String>[];
  final Map<String, JobStatus> _jobSnapshotsById = <String, JobStatus>{};
  List<ImportedSourceRef> _batchSources = const <ImportedSourceRef>[];
  String? _pendingSharedUrl;
  String? _selectedSourceId;
  String? _selectedSourceTitle;
  String? _selectedSourceKind;
  SourceItem? _selectedSource;
  String? _selectedResultLensKey;
  List<String>? _bulkExportSourceIds;
  String? _bulkExportCollectionId;
  String? _bulkExportCollectionName;
  List<String>? _bulkExportTagIds;
  List<String>? _bulkExportTagNames;
  bool _isBulkExport = false;
  String? _highlightSegmentId;
  int? _highlightStartMs;
  int? _highlightEndMs;
  int _libraryRefreshToken = 0;
  bool _sessionReady = false;
  String _currentBaseUrl = 'http://127.0.0.1:8765';
  bool _hasToken = false;
  bool _pairingDismissed = false;
  _HostReachability _hostReachability = _HostReachability.checking;
  bool? _desktopListCollapsedOverride;
  final GlobalKey<ScaffoldState> _tabletScaffoldKey =
      GlobalKey<ScaffoldState>();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'shell_search');

  late DestiladorReadingApi _readingApi;
  HttpDestiladorApiClient? _ownedFallbackReadingClient;

  @override
  void dispose() {
    _shareChannel.setMethodCallHandler(null);
    _ownedFallbackReadingClient?.close();
    _ownedFallbackReadingClient = null;
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _resolveReadingApi();
    _bootstrapSession();
    unawaited(_initAndroidShareBridge());
  }

  void _resolveReadingApi() {
    _ownedFallbackReadingClient?.close();
    _ownedFallbackReadingClient = null;
    if (widget.readingApi != null) {
      _readingApi = widget.readingApi!;
    } else if (widget.apiClient is HttpDestiladorApiClient) {
      _readingApi = HttpDestiladorReadingApi(
        widget.apiClient as HttpDestiladorApiClient,
      );
    } else {
      _ownedFallbackReadingClient = HttpDestiladorApiClient();
      _readingApi = HttpDestiladorReadingApi(_ownedFallbackReadingClient!);
    }
  }

  @override
  void didUpdateWidget(covariant DestiladorShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readingApi != widget.readingApi ||
        oldWidget.apiClient != widget.apiClient) {
      _resolveReadingApi();
    }
  }

  Future<void> _initAndroidShareBridge() async {
    try {
      _shareChannel.setMethodCallHandler((call) async {
        if (call.method == 'onSharedText') {
          _handleIncomingSharedText(call.arguments as String?);
        }
      });
      final initialText = await _shareChannel.invokeMethod<String>(
        'getInitialSharedText',
      );
      _handleIncomingSharedText(initialText);
    } on MissingPluginException {
      // Canal de compartilhamento disponível apenas no Android.
    } catch (_) {
      // Ignora falhas de plataforma em ambientes desktop/test.
    }
  }

  void _handleIncomingSharedText(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty || !mounted) return;
    final match = RegExp(r'https?://\S+').firstMatch(trimmed);
    final extracted = match != null ? match.group(0)! : trimmed;
    setState(() {
      _pendingSharedUrl = extracted;
      _tab = DestiladorTab.library;
      _panel = _ActivePanel.importSource;
    });
  }

  Future<void> _bootstrapSession() async {
    final savedBaseUrl = await widget.stateStore.loadBaseUrl();
    final savedToken = await widget.stateStore.loadToken();
    final savedJobId = await widget.stateStore.loadActiveJobId();
    final savedQueue = await widget.stateStore.loadQueuedJobIds();

    if (widget.apiClient is HttpDestiladorApiClient) {
      final httpClient = widget.apiClient as HttpDestiladorApiClient;
      if (savedBaseUrl != null && savedBaseUrl.isNotEmpty) {
        httpClient.setBaseUrl(savedBaseUrl);
      }
      if (savedToken != null && savedToken.isNotEmpty) {
        httpClient.setToken(savedToken);
      }
    }

    List<JobStatus> serverActiveJobs = const <JobStatus>[];
    try {
      serverActiveJobs = await widget.apiClient.listJobs(
        activeOnly: true,
        limit: 20,
      );
    } catch (_) {
      // Reconciliação de fila com o servidor é opcional se offline.
    }

    final mergedQueue = <String>[];
    for (final job in serverActiveJobs) {
      _jobSnapshotsById[job.jobId] = job;
      if (!mergedQueue.contains(job.jobId)) {
        mergedQueue.add(job.jobId);
      }
    }
    for (final qid in savedQueue) {
      if (qid.isNotEmpty && !mergedQueue.contains(qid)) {
        mergedQueue.add(qid);
      }
    }
    if (savedJobId != null &&
        savedJobId.isNotEmpty &&
        !mergedQueue.contains(savedJobId)) {
      mergedQueue.insert(0, savedJobId);
    }

    final effectiveJobId = (savedJobId != null && savedJobId.isNotEmpty)
        ? savedJobId
        : (mergedQueue.isNotEmpty ? mergedQueue.first : null);
    if (mergedQueue.isNotEmpty) {
      await widget.stateStore.saveQueuedJobIds(mergedQueue);
    }

    if (!mounted) return;
    setState(() {
      _sessionReady = true;
      _currentBaseUrl = (savedBaseUrl != null && savedBaseUrl.isNotEmpty)
          ? savedBaseUrl
          : (widget.apiClient is HttpDestiladorApiClient
                ? (widget.apiClient as HttpDestiladorApiClient).baseUrl
                : 'http://127.0.0.1:8765');
      _hasToken = savedToken != null && savedToken.trim().isNotEmpty;
      _queuedJobIds = List<String>.unmodifiable(mergedQueue);
      if (effectiveJobId != null && effectiveJobId.isNotEmpty) {
        _activeJobId = effectiveJobId;
        _viewedJobId = effectiveJobId;
        if (savedJobId != null && savedJobId.isNotEmpty) {
          _panel = _ActivePanel.processing;
        }
      }
    });
    _probeHostReachability();
  }

  Future<void> _probeHostReachability() async {
    try {
      await widget.apiClient.health();
      if (!mounted) return;
      setState(() => _hostReachability = _HostReachability.online);
    } on UnimplementedError {
      if (!mounted) return;
      setState(() => _hostReachability = _HostReachability.online);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _hostReachability = e.isUnauthorized
            ? _HostReachability.revoked
            : _HostReachability.offline;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _hostReachability = _HostReachability.offline);
    }
  }

  Future<void> _refreshConnectionStatus() async {
    final savedBaseUrl = await widget.stateStore.loadBaseUrl();
    final savedToken = await widget.stateStore.loadToken();
    if (!mounted) return;
    setState(() {
      if (savedBaseUrl != null && savedBaseUrl.isNotEmpty) {
        _currentBaseUrl = savedBaseUrl;
      } else if (widget.apiClient is HttpDestiladorApiClient) {
        _currentBaseUrl = (widget.apiClient as HttpDestiladorApiClient).baseUrl;
      }
      _hasToken = savedToken != null && savedToken.trim().isNotEmpty;
      _libraryRefreshToken += 1;
    });
    await _probeHostReachability();
  }

  void _openImport() {
    setState(() {
      _tab = DestiladorTab.library;
      _panel = _ActivePanel.importSource;
    });
  }

  void _onImported(String sourceId, String title) {
    setState(() {
      _pendingSharedUrl = null;
      _batchSources = <ImportedSourceRef>[
        ImportedSourceRef(sourceId: sourceId, title: title),
      ];
      _selectedSourceId = sourceId;
      _selectedSourceTitle = title;
      _selectedResultLensKey = null;
      _libraryRefreshToken += 1;
      _panel = _ActivePanel.lenses;
    });
  }

  void _onBatchImported(List<ImportedSourceRef> sources) {
    if (sources.isEmpty) return;
    setState(() {
      _pendingSharedUrl = null;
      _batchSources = List<ImportedSourceRef>.unmodifiable(sources);
      _selectedSourceId = sources.first.sourceId;
      _selectedSourceTitle = sources.first.title;
      _selectedResultLensKey = null;
      _libraryRefreshToken += 1;
      _panel = _ActivePanel.lenses;
    });
  }

  void _onOpenSource(SourceItem source) {
    if (_tabletScaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).maybePop();
    }
    final activeJobId = source.activeJobId?.trim();
    if (activeJobId != null && activeJobId.isNotEmpty) {
      setState(() {
        _selectedSource = source;
        _selectedSourceId = source.id;
        _selectedSourceTitle = source.title;
        _selectedSourceKind = source.kind;
        _activeJobId = activeJobId;
        _viewedJobId = activeJobId;
        _panel = _ActivePanel.processing;
      });
      return;
    }
    setState(() {
      if (source.id != _selectedSourceId) {
        _selectedResultLensKey = null;
      }
      _selectedSource = source;
      _selectedSourceId = source.id;
      _selectedSourceTitle = source.title;
      _selectedSourceKind = source.kind;
      _panel = _ActivePanel.sourceDetail;
    });
  }

  void _onOpenExistingSource(String sourceId) {
    final alreadyLoadedTitle =
        (_selectedSource?.id == sourceId &&
            _selectedSource!.title.trim().isNotEmpty)
        ? _selectedSource!.title
        : null;
    setState(() {
      if (sourceId != _selectedSourceId) {
        _selectedResultLensKey = null;
        _selectedSource = null;
        _selectedSourceKind = null;
      }
      _selectedSourceId = sourceId;
      _selectedSourceTitle = alreadyLoadedTitle ?? 'Carregando fonte...';
      _panel = _ActivePanel.sourceDetail;
    });
    if (alreadyLoadedTitle == null) {
      unawaited(_resolveExistingSourceMetadata(sourceId));
    }
  }

  Future<void> _resolveExistingSourceMetadata(String sourceId) async {
    try {
      final sources = await widget.apiClient.listSources();
      if (!mounted || _selectedSourceId != sourceId) return;
      SourceItem? match;
      for (final item in sources) {
        if (item.id == sourceId) {
          match = item;
          break;
        }
      }
      setState(() {
        if (match != null) {
          _selectedSource = match;
          _selectedSourceTitle = match.title.trim().isNotEmpty
              ? match.title
              : 'Fonte';
          _selectedSourceKind = match.kind;
        } else if (_selectedSourceTitle == 'Carregando fonte...') {
          _selectedSourceTitle = 'Fonte';
        }
      });
    } catch (_) {
      if (!mounted || _selectedSourceId != sourceId) return;
      if (_selectedSourceTitle == 'Carregando fonte...') {
        setState(() {
          _selectedSourceTitle = 'Fonte';
        });
      }
    }
  }

  void _onBulkExport({
    List<String>? scopeSourceIds,
    String? collectionId,
    String? collectionName,
    List<String>? tagIds,
    List<String>? tagNames,
  }) {
    if (_tabletScaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).maybePop();
    }
    setState(() {
      _isBulkExport = true;
      _bulkExportSourceIds = scopeSourceIds;
      _bulkExportCollectionId = collectionId;
      _bulkExportCollectionName = collectionName;
      _bulkExportTagIds = tagIds;
      _bulkExportTagNames = tagNames;
      _panel = _ActivePanel.exportSource;
    });
  }

  Future<void> _onJobStarted(String jobId) async {
    await widget.stateStore.saveActiveJobId(jobId);
    await widget.stateStore.saveQueuedJobIds(<String>[jobId]);
    if (!mounted) return;
    setState(() {
      _queuedJobIds = <String>[jobId];
      _activeJobId = jobId;
      _viewedJobId = jobId;
      _panel = _ActivePanel.processing;
    });
  }

  Future<void> _onBatchJobsStarted(List<String> jobIds) async {
    if (jobIds.isEmpty) return;
    await widget.stateStore.saveActiveJobId(jobIds.first);
    await widget.stateStore.saveQueuedJobIds(jobIds);
    if (!mounted) return;
    setState(() {
      _queuedJobIds = List<String>.unmodifiable(jobIds);
      _activeJobId = jobIds.first;
      _viewedJobId = jobIds.first;
      _panel = _ActivePanel.processing;
    });
  }

  Future<void> _selectQueuedJob(String jobId) async {
    await widget.stateStore.saveActiveJobId(jobId);
    if (!mounted) return;
    setState(() {
      _activeJobId = jobId;
      _viewedJobId = jobId;
      _panel = _ActivePanel.processing;
    });
  }

  Future<void> _onJobFinished() async {
    final currentId = _viewedJobId ?? _activeJobId;
    if (_queuedJobIds.length > 1 && currentId != null) {
      final idx = _queuedJobIds.indexOf(currentId);
      if (idx >= 0 && idx + 1 < _queuedJobIds.length) {
        final nextJobId = _queuedJobIds[idx + 1];
        await _selectQueuedJob(nextJobId);
        return;
      }
    }
    await widget.stateStore.saveActiveJobId(null);
    await widget.stateStore.saveQueuedJobIds(const <String>[]);
    if (!mounted) return;
    setState(() {
      if (_viewedJobSourceId != null && _viewedJobSourceId!.isNotEmpty) {
        if (_selectedSourceId != _viewedJobSourceId) {
          _selectedSourceId = _viewedJobSourceId;
          _selectedSourceTitle = null;
          _selectedSource = null;
          _selectedResultLensKey = null;
        }
      }
      _activeJobId = null;
      _viewedJobId = null;
      _queuedJobIds = const <String>[];
      _batchSources = const <ImportedSourceRef>[];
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
        _selectedResultLensKey = null;
      }
      _highlightSegmentId = null;
      _highlightStartMs = null;
      _highlightEndMs = null;
      _returnPanel = _ActivePanel.processing;
      _libraryRefreshToken += 1;
      _panel = _ActivePanel.transcript;
    });
  }

  void _openTranscriptAt({
    required String sourceId,
    String? sourceTitle,
    String? segmentId,
    int? startMs,
    int? endMs,
    _ActivePanel returnTo = _ActivePanel.sourceDetail,
  }) {
    setState(() {
      if (sourceId != _selectedSourceId) {
        _selectedSourceId = sourceId;
        _selectedSourceTitle = sourceTitle;
        _selectedSource = null;
        _selectedResultLensKey = null;
      } else if (sourceTitle != null && sourceTitle.isNotEmpty) {
        _selectedSourceTitle = sourceTitle;
      }
      _highlightSegmentId = segmentId;
      _highlightStartMs = startMs;
      _highlightEndMs = endMs;
      _returnPanel = returnTo;
      _panel = _ActivePanel.transcript;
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
    final previous = _jobSnapshotsById[job.jobId];
    if (previous != null && previous.sameSnapshot(job)) {
      return;
    }
    _jobSnapshotsById[job.jobId] = job;
    final stateLower = job.state.toLowerCase();
    final isTerminal =
        stateLower == 'canceled' ||
        stateLower == 'failed' ||
        stateLower == 'succeeded';
    final wasTerminal =
        previous != null &&
        (previous.state.toLowerCase() == 'canceled' ||
            previous.state.toLowerCase() == 'failed' ||
            previous.state.toLowerCase() == 'succeeded');

    setState(() {
      if (job.sourceId.isNotEmpty) {
        _viewedJobSourceId = job.sourceId;
        if (_selectedSourceId == null || _selectedSourceId!.isEmpty) {
          _selectedSourceId = job.sourceId;
        }
      }
      if (isTerminal) {
        if (_activeJobId == job.jobId) {
          _activeJobId = null;
        }
        if (!wasTerminal) {
          _libraryRefreshToken += 1;
        }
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
      await _refreshConnectionStatus();
    }
  }

  void _closePanel() {
    setState(() {
      _pendingSharedUrl = null;
      _panel = _ActivePanel.none;
    });
  }

  void _handleSystemPop() {
    if (_panel == _ActivePanel.transcript) {
      setState(() => _panel = _returnPanel);
    } else if (_panel == _ActivePanel.exportSource) {
      setState(() {
        _panel = _isBulkExport ? _ActivePanel.none : _ActivePanel.sourceDetail;
        _isBulkExport = false;
      });
    } else if (_panel != _ActivePanel.none) {
      _closePanel();
    }
  }

  Widget _buildPrimaryTab() {
    switch (_tab) {
      case DestiladorTab.library:
        return LibraryScreen(
          apiClient: widget.apiClient,
          readingApi: _readingApi,
          onNewContent: _openImport,
          onOpenSource: _onOpenSource,
          onOpenHighlight: (highlight) {
            _openTranscriptAt(
              sourceId: highlight.sourceId,
              sourceTitle: highlight.sourceTitle,
              segmentId: highlight.segmentId,
              startMs: highlight.startMs,
              endMs: highlight.endMs,
              returnTo: _ActivePanel.none,
            );
          },
          onConnectOrPair: _showConnectPairDialog,
          onBulkExport: _onBulkExport,
          activeJobId: _activeJobId,
          activeJobTitle: _activeJobId != null
              ? _jobSnapshotsById[_activeJobId!]?.sourceTitle
              : null,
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
        return SearchScreen(
          apiClient: widget.apiClient,
          readingApi: _readingApi,
          searchFocusNode: _searchFocusNode,
          onOpenHit: (sourceId, sourceTitle, segmentId, startMs, endMs) {
            _openTranscriptAt(
              sourceId: sourceId,
              sourceTitle: sourceTitle,
              segmentId: segmentId,
              startMs: startMs,
              endMs: endMs,
              returnTo: _ActivePanel.none,
            );
          },
        );
      case DestiladorTab.ask:
        return QaScreen(
          apiClient: widget.apiClient,
          readingApi: _readingApi,
          stateStore: widget.stateStore,
          onOpenReference: (sourceId, sourceTitle, segmentId, startMs, endMs) {
            _openTranscriptAt(
              sourceId: sourceId,
              sourceTitle: sourceTitle,
              segmentId: segmentId,
              startMs: startMs,
              endMs: endMs,
              returnTo: _ActivePanel.none,
            );
          },
        );
      case DestiladorTab.settings:
        return SettingsScreen(
          apiClient: widget.apiClient,
          readingApi: _readingApi,
          stateStore: widget.stateStore,
          onConnectOrPair: _showConnectPairDialog,
          onAuthUpdated: _refreshConnectionStatus,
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
          fileService: widget.fileService,
          initialUrl: _pendingSharedUrl,
          onImported: _onImported,
          onBatchImported: _onBatchImported,
          onOpenExistingSource: _onOpenExistingSource,
          onBack: _closePanel,
        );
      case _ActivePanel.lenses:
        final sourceId = _selectedSourceId ?? '';
        final title = _selectedSourceTitle ?? _selectedSource?.title ?? 'Fonte';
        if (widget.lensesBuilder != null) {
          return widget.lensesBuilder!(context, sourceId, title, _onJobStarted);
        }
        return LensesScreen(
          api: widget.apiClient,
          readingApi: _readingApi,
          stateStore: widget.stateStore,
          sourceId: sourceId.isEmpty ? null : sourceId,
          sourceTitle: title,
          batchSources: _batchSources.length > 1 ? _batchSources : null,
          onJobStarted: _onJobStarted,
          onBatchJobsStarted: _onBatchJobsStarted,
          onOpenSettings: () {
            setState(() {
              _tab = DestiladorTab.settings;
              _panel = _ActivePanel.none;
            });
          },
          onBack: _closePanel,
        );
      case _ActivePanel.processing:
        final jobId = _viewedJobId ?? _activeJobId ?? '';
        if (widget.processingBuilder != null && jobId.isNotEmpty) {
          return widget.processingBuilder!(context, jobId, _onJobFinished);
        }
        if (jobId.isNotEmpty) {
          final processing = ProcessingScreen(
            key: ValueKey<String>('processing-$jobId'),
            api: widget.apiClient,
            readingApi: _readingApi,
            stateStore: widget.stateStore,
            jobId: jobId,
            onOpenResult: _onJobFinished,
            onOpenTranscript: _onOpenPartialTranscript,
            onOpenTranscriptForSource: _onOpenPartialTranscript,
            onBackToLibrary: _closePanel,
            onJobChanged: _onJobChanged,
            onJobUpdated: _onJobUpdated,
          );
          if (_queuedJobIds.length > 1) {
            final currentIndex = _queuedJobIds.indexOf(jobId);
            final palette = DestiladorThemeColors.of(context);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  key: const Key('batch_queue_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DestiladorTokens.space4,
                    vertical: DestiladorTokens.space2,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    border: Border(bottom: BorderSide(color: palette.border)),
                  ),
                  child: Wrap(
                    spacing: DestiladorTokens.space2,
                    runSpacing: DestiladorTokens.space1,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        'Fila do lote: ${currentIndex >= 0 ? currentIndex + 1 : 1} de ${_queuedJobIds.length}',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      for (var i = 0; i < _queuedJobIds.length; i++)
                        ChoiceChip(
                          key: Key('batch_queue_job_${_queuedJobIds[i]}'),
                          label: Text(
                            _formatQueueChipLabel(i, _queuedJobIds[i]),
                          ),
                          selected: _queuedJobIds[i] == jobId,
                          onSelected: (_) => _selectQueuedJob(_queuedJobIds[i]),
                        ),
                    ],
                  ),
                ),
                Expanded(child: processing),
              ],
            );
          }
          return processing;
        }
        return _PlaceholderPanel(
          title: 'Processamento',
          subtitle: 'Nenhum job ativo no momento.',
          icon: Icons.sync,
          onBack: _closePanel,
        );
      case _ActivePanel.sourceDetail:
        final sourceId = _selectedSourceId ?? '';
        final title = _selectedSourceTitle ?? _selectedSource?.title ?? 'Fonte';
        if (sourceId.isEmpty) {
          return _PlaceholderPanel(
            title: title,
            subtitle: 'Selecione uma fonte na Biblioteca.',
            icon: Icons.article_outlined,
            onBack: _closePanel,
          );
        }
        return ResultScreen(
          key: ValueKey<String>('result-$sourceId'),
          readingApi: _readingApi,
          sourceId: sourceId,
          sourceTitle: title,
          sourceKind: _selectedSourceKind ?? _selectedSource?.kind,
          initialLensKey: _selectedResultLensKey,
          onLensChanged: (lensKey) {
            _selectedResultLensKey = lensKey;
          },
          onOpenEvidence: (srcId, segId, startMs, endMs) {
            _openTranscriptAt(
              sourceId: srcId,
              sourceTitle: title,
              segmentId: segId,
              startMs: startMs,
              endMs: endMs,
              returnTo: _ActivePanel.sourceDetail,
            );
          },
          onOpenTranscript: () {
            _openTranscriptAt(
              sourceId: sourceId,
              sourceTitle: title,
              returnTo: _ActivePanel.sourceDetail,
            );
          },
          onOpenExport: () {
            setState(() {
              _isBulkExport = false;
              _panel = _ActivePanel.exportSource;
            });
          },
          onChooseLenses: () {
            setState(() => _panel = _ActivePanel.lenses);
          },
          onBack: _closePanel,
        );
      case _ActivePanel.transcript:
        final sourceId = _selectedSourceId ?? '';
        final title = _selectedSourceTitle ?? _selectedSource?.title ?? 'Fonte';
        return TranscriptScreen(
          key: ValueKey<String>(
            'transcript-$sourceId-${_highlightSegmentId ?? ""}-${_highlightStartMs ?? ""}',
          ),
          readingApi: _readingApi,
          sourceId: sourceId,
          sourceTitle: title,
          sourceKind: _selectedSourceKind ?? _selectedSource?.kind,
          highlightSegmentId: _highlightSegmentId,
          highlightStartMs: _highlightStartMs,
          highlightEndMs: _highlightEndMs,
          canonicalUrl: _selectedSource?.canonicalUrl,
          onBack: () {
            setState(() {
              _panel = _returnPanel;
            });
          },
        );
      case _ActivePanel.exportSource:
        if (_isBulkExport) {
          return ExportScreen(
            key: ValueKey<String>(
              'export-bulk-${_bulkExportCollectionId ?? ""}-${_bulkExportTagIds?.join(",") ?? ""}-${_bulkExportSourceIds?.join(",") ?? ""}',
            ),
            readingApi: _readingApi,
            fileService: widget.fileService,
            scopeSourceIds: _bulkExportSourceIds,
            collectionId: _bulkExportCollectionId,
            collectionName: _bulkExportCollectionName,
            tagIds: _bulkExportTagIds,
            tagNames: _bulkExportTagNames,
            onBack: () {
              setState(() {
                _isBulkExport = false;
                _panel = _ActivePanel.none;
              });
            },
          );
        }
        final sourceId = _selectedSourceId ?? '';
        final title = _selectedSourceTitle ?? _selectedSource?.title ?? 'Fonte';
        return ExportScreen(
          key: ValueKey<String>('export-$sourceId'),
          readingApi: _readingApi,
          fileService: widget.fileService,
          sourceId: sourceId,
          sourceTitle: title,
          onBack: () {
            setState(() => _panel = _ActivePanel.sourceDetail);
          },
        );
    }
  }

  String _themeModeLabel() {
    return switch (widget.themeMode) {
      ThemeMode.dark => 'Tema: Escuro',
      ThemeMode.light => 'Tema: Claro',
      ThemeMode.system => 'Tema: Sistema',
    };
  }

  void _selectTab(DestiladorTab nextTab, {bool clearNonLibraryPanel = true}) {
    setState(() {
      _tab = nextTab;
      if (clearNonLibraryPanel && _tab != DestiladorTab.library) {
        _panel = _ActivePanel.none;
      }
    });
  }

  void _focusSearchShortcut() {
    setState(() {
      _tab = DestiladorTab.search;
      _panel = _ActivePanel.none;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchFocusNode.canRequestFocus) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _toggleListPaneShortcut({
    required bool isDesktop,
    required bool isTablet,
    required bool currentDesktopCollapsed,
  }) {
    if (isDesktop) {
      setState(() {
        _desktopListCollapsedOverride = !currentDesktopCollapsed;
      });
    } else if (isTablet) {
      final scaffold = _tabletScaffoldKey.currentState;
      if (scaffold != null) {
        if (scaffold.isDrawerOpen) {
          scaffold.closeDrawer();
        } else {
          scaffold.openDrawer();
        }
      }
    }
  }

  void _handleEscapeShortcut() {
    final scaffold = _tabletScaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return;
    }
    if (_panel != _ActivePanel.none) {
      _handleSystemPop();
    }
  }

  Widget _wrapWithGlobalShortcuts({
    required bool isDesktop,
    required bool isTablet,
    required bool currentDesktopCollapsed,
    required Widget child,
  }) {
    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
          _selectTab(DestiladorTab.library),
      const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () =>
          _selectTab(DestiladorTab.library),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
          _selectTab(DestiladorTab.search),
      const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () =>
          _selectTab(DestiladorTab.search),
      const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
          _selectTab(DestiladorTab.ask),
      const SingleActivator(LogicalKeyboardKey.digit3, meta: true): () =>
          _selectTab(DestiladorTab.ask),
      const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
          _selectTab(DestiladorTab.settings),
      const SingleActivator(LogicalKeyboardKey.digit4, meta: true): () =>
          _selectTab(DestiladorTab.settings),
      const SingleActivator(LogicalKeyboardKey.keyN, control: true):
          _openImport,
      const SingleActivator(LogicalKeyboardKey.keyN, meta: true): _openImport,
      const SingleActivator(LogicalKeyboardKey.keyK, control: true):
          _focusSearchShortcut,
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
          _focusSearchShortcut,
      const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
          _toggleListPaneShortcut(
            isDesktop: isDesktop,
            isTablet: isTablet,
            currentDesktopCollapsed: currentDesktopCollapsed,
          ),
      const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () =>
          _toggleListPaneShortcut(
            isDesktop: isDesktop,
            isTablet: isTablet,
            currentDesktopCollapsed: currentDesktopCollapsed,
          ),
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscapeShortcut,
    };

    return CallbackShortcuts(
      bindings: bindings,
      child: Focus(autofocus: true, child: child),
    );
  }

  String _formatQueueChipLabel(int index, String jobId) {
    final snap = _jobSnapshotsById[jobId];
    final title =
        snap?.sourceTitle?.trim() ??
        (index < _batchSources.length ? _batchSources[index].title.trim() : '');
    if (title.isEmpty) {
      return '#${index + 1}';
    }
    final shortTitle = title.length > 22 ? '${title.substring(0, 21)}…' : title;
    return '#${index + 1} · $shortTitle';
  }

  Widget _buildPairedHostBar(
    BuildContext context, {
    bool isCompact = false,
    bool showShortcutHint = false,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final hostLabel = formatHostSummary(_currentBaseUrl);

    final IconData statusIcon;
    final Color statusColor;
    final String statusText;

    switch (_hostReachability) {
      case _HostReachability.offline:
        statusIcon = Icons.cloud_off_outlined;
        statusColor = palette.warning;
        statusText = 'Sem conexão ao motor · $hostLabel';
      case _HostReachability.revoked:
        statusIcon = Icons.gpp_bad_outlined;
        statusColor = palette.danger;
        statusText = 'Pareamento revogado (401) · $hostLabel';
      case _HostReachability.online:
        statusIcon = _hasToken
            ? Icons.verified_user_outlined
            : Icons.dns_outlined;
        statusColor = _hasToken ? palette.action : palette.textSecondary;
        statusText = 'Motor conectado · $hostLabel';
      case _HostReachability.checking:
        statusIcon = _hasToken
            ? Icons.verified_user_outlined
            : Icons.dns_outlined;
        statusColor = _hasToken ? palette.action : palette.textSecondary;
        statusText = 'Motor: $hostLabel';
    }

    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final statusWidget = Semantics(
      key: const Key('shell_host_reachability_live_region'),
      liveRegion: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(statusIcon, size: 16, color: statusColor),
          const SizedBox(width: DestiladorTokens.space2),
          Flexible(
            child: Text(
              statusText,
              key: const Key('shell_host_status_text'),
              maxLines:
                  (isCompact &&
                      textScale < 1.4 &&
                      _hostReachability != _HostReachability.offline &&
                      _hostReachability != _HostReachability.revoked)
                  ? 1
                  : 2,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color:
                    _hostReachability == _HostReachability.offline ||
                        _hostReachability == _HostReachability.revoked
                    ? statusColor
                    : palette.textSecondary,
                fontWeight:
                    _hostReachability == _HostReachability.offline ||
                        _hostReachability == _HostReachability.revoked
                    ? FontWeight.w600
                    : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );

    final actions = <Widget>[
      if (_hostReachability == _HostReachability.offline)
        TextButton.icon(
          key: const Key('shell_retry_reachability_button'),
          onPressed: _probeHostReachability,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          ),
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('Tentar novamente'),
        ),
      if (widget.onCycleThemeMode != null)
        if (isCompact)
          IconButton(
            key: const Key('shell_theme_toggle_button'),
            tooltip: _themeModeLabel(),
            onPressed: widget.onCycleThemeMode,
            style: IconButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(4),
            ),
            icon: Icon(switch (widget.themeMode) {
              ThemeMode.dark => Icons.dark_mode_outlined,
              ThemeMode.light => Icons.light_mode_outlined,
              ThemeMode.system => Icons.brightness_auto_outlined,
            }, size: 18),
          )
        else
          OutlinedButton(
            key: const Key('shell_theme_toggle_button'),
            onPressed: widget.onCycleThemeMode,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            ),
            child: Text(_themeModeLabel()),
          ),
      if (showShortcutHint)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'Ctrl+K Buscar',
            key: const Key('shell_shortcut_hint'),
            style: textTheme.bodySmall?.copyWith(color: palette.textSecondary),
          ),
        ),
      TextButton.icon(
        key: const Key('shell_pair_button'),
        onPressed: _showConnectPairDialog,
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        ),
        icon: const Icon(Icons.link, size: 16),
        label: Text(
          _hostReachability == _HostReachability.revoked
              ? 'Parear novamente'
              : (_hasToken ? 'Trocar host' : 'Parear'),
        ),
      ),
    ];

    return Container(
      key: const Key('shell_paired_host_bar'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: DestiladorTokens.space3,
        vertical: DestiladorTokens.space1,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceLow,
        border: Border(bottom: BorderSide(color: palette.divider)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final useStackedWrap =
              textScale >= 1.4 ||
              (isCompact && _hostReachability == _HostReachability.offline) ||
              (!isCompact && constraints.maxWidth < 760);
          if (useStackedWrap) {
            return Wrap(
              spacing: DestiladorTokens.space2,
              runSpacing: DestiladorTokens.space1,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: <Widget>[statusWidget, ...actions],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: statusWidget),
              const SizedBox(width: DestiladorTokens.space1),
              ...actions,
            ],
          );
        },
      ),
    );
  }

  Widget _buildNavigationRail({
    required BuildContext context,
    Widget? extraLeading,
  }) {
    final palette = DestiladorThemeColors.of(context);
    return NavigationRail(
      key: const Key('shell_navigation_rail'),
      selectedIndex: _tab.index,
      labelType: NavigationRailLabelType.all,
      minWidth: 96,
      onDestinationSelected: (index) {
        _selectTab(DestiladorTab.values[index]);
      },
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconButton(
              key: const Key('rail_new_content_button'),
              tooltip: 'Novo conteúdo (Ctrl+N)',
              onPressed: _openImport,
              icon: Icon(Icons.add_circle_outline, color: palette.action),
            ),
            if (extraLeading != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space1),
              extraLeading,
            ],
          ],
        ),
      ),
      destinations: const <NavigationRailDestination>[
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    if (!_sessionReady) {
      return Scaffold(
        body: Center(child: CircularProgressIndicator(color: palette.action)),
      );
    }

    final shouldShowFirstRunPairing =
        (widget.requireInitialPairing ?? Platform.isAndroid) &&
        !_hasToken &&
        !_pairingDismissed;
    if (shouldShowFirstRunPairing) {
      return _FirstRunPairingScreen(
        apiClient: widget.apiClient,
        stateStore: widget.stateStore,
        initialBaseUrl: _currentBaseUrl,
        onPaired: () {
          setState(() => _pairingDismissed = true);
          _refreshConnectionStatus();
        },
        onSkip: () {
          setState(() => _pairingDismissed = true);
        },
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final isDesktop = width >= DestiladorTokens.desktopBreakpoint;
        final isTablet =
            !isDesktop && width >= DestiladorTokens.tabletBreakpoint;
        final detail = _buildDetailPanel(context);

        final readingWidthWithList =
            width - 96 - 2 - DestiladorTokens.desktopListColumnWidth;
        final effectiveReadingWidth =
            readingWidthWithList / (textScale > 1.0 ? textScale : 1.0);
        final shouldAutoCollapse =
            textScale >= DestiladorTokens.autoCollapseTextScale &&
            effectiveReadingWidth < DestiladorTokens.minDesktopReadingWidth;
        final isDesktopListCollapsed =
            _desktopListCollapsedOverride ?? shouldAutoCollapse;

        if (isDesktop) {
          return _wrapWithGlobalShortcuts(
            isDesktop: true,
            isTablet: false,
            currentDesktopCollapsed: isDesktopListCollapsed,
            child: PopScope(
              canPop: _panel == _ActivePanel.none,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _panel != _ActivePanel.none) {
                  _handleSystemPop();
                }
              },
              child: Scaffold(
                body: SafeArea(
                  child: Column(
                    children: <Widget>[
                      _buildPairedHostBar(context, showShortcutHint: true),
                      Expanded(
                        child: Row(
                          children: <Widget>[
                            _buildNavigationRail(context: context),
                            const VerticalDivider(width: 1),
                            if (isDesktopListCollapsed)
                              Container(
                                key: const Key('desktop_list_collapsed_strip'),
                                width: 52,
                                color: palette.surfaceLow,
                                child: Column(
                                  children: <Widget>[
                                    const SizedBox(
                                      height: DestiladorTokens.space2,
                                    ),
                                    IconButton(
                                      key: const Key(
                                        'desktop_toggle_list_button',
                                      ),
                                      tooltip: 'Expandir lista (Ctrl+B)',
                                      onPressed: () {
                                        setState(() {
                                          _desktopListCollapsedOverride = false;
                                        });
                                      },
                                      icon: const Icon(Icons.chevron_right),
                                    ),
                                  ],
                                ),
                              )
                            else
                              SizedBox(
                                key: const Key('desktop_list_column'),
                                width: DestiladorTokens.desktopListColumnWidth,
                                child: Column(
                                  children: <Widget>[
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: DestiladorTokens.space3,
                                        vertical: DestiladorTokens.space1,
                                      ),
                                      decoration: BoxDecoration(
                                        border: Border(
                                          bottom: BorderSide(
                                            color: palette.divider,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: <Widget>[
                                          Expanded(
                                            child: Text(
                                              switch (_tab) {
                                                DestiladorTab.library =>
                                                  'Biblioteca',
                                                DestiladorTab.search =>
                                                  'Buscar',
                                                DestiladorTab.ask =>
                                                  'Consultar',
                                                DestiladorTab.settings =>
                                                  'Ajustes',
                                              },
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleMedium,
                                            ),
                                          ),
                                          IconButton(
                                            key: const Key(
                                              'desktop_toggle_list_button',
                                            ),
                                            tooltip: 'Recolher lista (Ctrl+B)',
                                            onPressed: () {
                                              setState(() {
                                                _desktopListCollapsedOverride =
                                                    true;
                                              });
                                            },
                                            icon: const Icon(
                                              Icons.chevron_left,
                                              size: 20,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Expanded(child: _buildPrimaryTab()),
                                  ],
                                ),
                              ),
                            const VerticalDivider(width: 1),
                            Expanded(
                              child:
                                  detail ??
                                  const _PlaceholderPanel(
                                    title: 'Leitura com origem visível',
                                    subtitle: 'Selecione uma fonte na Biblioteca ou importe um novo conteúdo.',
                                    icon: Icons.menu_book_outlined,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        if (isTablet) {
          return _wrapWithGlobalShortcuts(
            isDesktop: false,
            isTablet: true,
            currentDesktopCollapsed: false,
            child: PopScope(
              canPop: _panel == _ActivePanel.none,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _panel != _ActivePanel.none) {
                  _handleSystemPop();
                }
              },
              child: Scaffold(
                key: _tabletScaffoldKey,
                drawer: Drawer(
                  key: const Key('tablet_list_drawer'),
                  width: 340,
                  backgroundColor: palette.bg,
                  child: SafeArea(
                    child: Column(
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: DestiladorTokens.space3,
                            vertical: DestiladorTokens.space2,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: palette.divider),
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  'Lista de fontes',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                              ),
                              IconButton(
                                key: const Key('tablet_close_drawer_button'),
                                tooltip: 'Fechar lista',
                                onPressed: () => _tabletScaffoldKey.currentState
                                    ?.closeDrawer(),
                                icon: const Icon(Icons.close),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: LibraryScreen(
                            apiClient: widget.apiClient,
                            onNewContent: () {
                              _tabletScaffoldKey.currentState?.closeDrawer();
                              _openImport();
                            },
                            onOpenSource: _onOpenSource,
                            onConnectOrPair: _showConnectPairDialog,
                            onBulkExport: _onBulkExport,
                            activeJobId: _activeJobId,
                            onOpenActiveJob: (jobId) {
                              _tabletScaffoldKey.currentState?.closeDrawer();
                              setState(() {
                                _activeJobId = jobId;
                                _viewedJobId = jobId;
                                _panel = _ActivePanel.processing;
                              });
                            },
                            refreshToken: _libraryRefreshToken,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                body: SafeArea(
                  child: Column(
                    children: <Widget>[
                      _buildPairedHostBar(context),
                      Expanded(
                        child: Row(
                          children: <Widget>[
                            _buildNavigationRail(
                              context: context,
                              extraLeading: IconButton(
                                key: const Key(
                                  'tablet_toggle_list_drawer_button',
                                ),
                                tooltip: 'Lista de fontes (Ctrl+B)',
                                onPressed: () {
                                  _tabletScaffoldKey.currentState?.openDrawer();
                                },
                                icon: const Icon(Icons.view_sidebar_outlined),
                              ),
                            ),
                            const VerticalDivider(width: 1),
                            Expanded(
                              key: const Key('tablet_reading_pane'),
                              child: detail ?? _buildPrimaryTab(),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        return _wrapWithGlobalShortcuts(
          isDesktop: false,
          isTablet: false,
          currentDesktopCollapsed: false,
          child: PopScope(
            canPop: _panel == _ActivePanel.none,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && _panel != _ActivePanel.none) {
                _handleSystemPop();
              }
            },
            child: Scaffold(
              body: SafeArea(
                child: Column(
                  children: <Widget>[
                    if (detail == null)
                      _buildPairedHostBar(context, isCompact: true),
                    Expanded(
                      child: Stack(
                        children: [
                          Offstage(
                            offstage: detail != null,
                            child: _buildPrimaryTab(),
                          ),
                          ?detail,
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              bottomNavigationBar: detail != null
                  ? null
                  : MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.25,
                      child: NavigationBar(
                        key: const Key('shell_navigation_bar'),
                        height: 68,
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
            ),
          ),
        );
      },
    );
  }
}

class _FirstRunPairingScreen extends StatefulWidget {
  const _FirstRunPairingScreen({
    required this.apiClient,
    required this.stateStore,
    required this.initialBaseUrl,
    required this.onPaired,
    required this.onSkip,
  });

  final DestiladorApiClient apiClient;
  final ClientStateStore stateStore;
  final String initialBaseUrl;
  final VoidCallback onPaired;
  final VoidCallback onSkip;

  @override
  State<_FirstRunPairingScreen> createState() => _FirstRunPairingScreenState();
}

class _FirstRunPairingScreenState extends State<_FirstRunPairingScreen> {
  late final TextEditingController _urlController;
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _deviceController = TextEditingController(
    text: Platform.isAndroid ? 'Android' : 'Cliente',
  );
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.initialBaseUrl);
  }

  @override
  void dispose() {
    _urlController.dispose();
    _codeController.dispose();
    _deviceController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final url = _urlController.text.trim();
    final code = _codeController.text.trim();
    final device = _deviceController.text.trim().isEmpty
        ? 'Dispositivo'
        : _deviceController.text.trim();
    if (url.isEmpty || code.isEmpty) {
      setState(() {
        _error = 'Informe o endereço do computador e o código de 6 dígitos.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.stateStore.saveBaseUrl(url);
      if (widget.apiClient is HttpDestiladorApiClient) {
        (widget.apiClient as HttpDestiladorApiClient).setBaseUrl(url);
      }
      final token = await widget.apiClient.exchangePairingCode(code, device);
      await widget.stateStore.saveToken(token);
      if (widget.apiClient is HttpDestiladorApiClient) {
        (widget.apiClient as HttpDestiladorApiClient).setToken(token);
      }
      if (!mounted) return;
      widget.onPaired();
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
        _error = 'Não foi possível parear com o computador: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    return Scaffold(
      key: const Key('first_run_pairing_overlay'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(DestiladorTokens.space6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(DestiladorTokens.space6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Icon(
                        Icons.devices_outlined,
                        size: 44,
                        color: palette.action,
                      ),
                      const SizedBox(height: DestiladorTokens.space3),
                      Text(
                        'Conectar ao seu computador',
                        style: textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'No Destilador do computador, abra Ajustes > Gerar código de pareamento e informe os dados abaixo.',
                        style: textTheme.bodyMedium?.copyWith(
                          color: palette.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: DestiladorTokens.space4),
                      TextField(
                        key: const Key('first_run_url_field'),
                        controller: _urlController,
                        enabled: !_submitting,
                        decoration: const InputDecoration(
                          labelText: 'Endereço do computador na rede',
                          hintText: 'http://192.168.1.10:8765',
                        ),
                      ),
                      const SizedBox(height: DestiladorTokens.space3),
                      TextField(
                        key: const Key('first_run_code_field'),
                        controller: _codeController,
                        enabled: !_submitting,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Código de pareamento (6 dígitos)',
                          hintText: '123456',
                        ),
                      ),
                      const SizedBox(height: DestiladorTokens.space3),
                      TextField(
                        key: const Key('first_run_device_field'),
                        controller: _deviceController,
                        enabled: !_submitting,
                        decoration: const InputDecoration(
                          labelText: 'Nome deste dispositivo',
                        ),
                      ),
                      if (_error != null) ...<Widget>[
                        const SizedBox(height: DestiladorTokens.space3),
                        Text(
                          _error!,
                          style: textTheme.bodySmall?.copyWith(
                            color: palette.danger,
                          ),
                        ),
                      ],
                      const SizedBox(height: DestiladorTokens.space4),
                      FilledButton.icon(
                        key: const Key('first_run_pair_submit_button'),
                        onPressed: _submitting ? null : _submit,
                        icon: _submitting
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.onAction,
                                ),
                              )
                            : const Icon(Icons.vpn_key_outlined),
                        label: Text(
                          _submitting ? 'Conectando…' : 'Conectar e parear',
                        ),
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      TextButton(
                        key: const Key('first_run_pair_skip_button'),
                        onPressed: _submitting ? null : widget.onSkip,
                        child: const Text('Configurar depois'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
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
  late final TextEditingController _baseUrlController = TextEditingController(
    text: widget.initialBaseUrl,
  );
  final TextEditingController _credentialController = TextEditingController();
  final TextEditingController _deviceNameController = TextEditingController(
    text: 'Destilador Flutter',
  );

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
        resolvedToken = await widget.apiClient.exchangePairingCode(
          secret,
          deviceName,
        );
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
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: DestiladorThemeColors.of(context).danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).pop(false),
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
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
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
              Icon(icon, size: 42, color: palette.textSecondary),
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
                  color: palette.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
