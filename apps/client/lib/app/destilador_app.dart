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
    this.readingApi,
    this.stateStore,
    this.fileService,
    this.requireInitialPairing,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient? apiClient;
  final DestiladorReadingApi? readingApi;
  final ClientStateStore? stateStore;
  final PlatformFileService? fileService;
  final bool? requireInitialPairing;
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
  Widget build(BuildContext context) {
    final resolvedClient = apiClient ?? HttpDestiladorApiClient();
    final resolvedReading =
        readingApi ??
        (resolvedClient is HttpDestiladorApiClient
            ? HttpDestiladorReadingApi(resolvedClient)
            : HttpDestiladorReadingApi(HttpDestiladorApiClient()));
    return MaterialApp(
      title: 'Destilador',
      debugShowCheckedModeBanner: false,
      theme: buildDestiladorTheme(),
      home: DestiladorShell(
        apiClient: resolvedClient,
        readingApi: resolvedReading,
        stateStore: stateStore ?? FileClientStateStore(),
        fileService: fileService,
        requireInitialPairing: requireInitialPairing,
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
    this.readingApi,
    required this.stateStore,
    this.fileService,
    this.requireInitialPairing,
    this.lensesBuilder,
    this.processingBuilder,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi? readingApi;
  final ClientStateStore stateStore;
  final PlatformFileService? fileService;
  final bool? requireInitialPairing;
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
  SourceItem? _selectedSource;
  String? _selectedResultLensKey;
  String? _highlightSegmentId;
  int? _highlightStartMs;
  int? _highlightEndMs;
  int _libraryRefreshToken = 0;
  bool _sessionReady = false;
  String _currentBaseUrl = 'http://127.0.0.1:8765';
  bool _hasToken = false;
  bool _pairingDismissed = false;

  late final DestiladorReadingApi _readingApi;

  @override
  void initState() {
    super.initState();
    _readingApi =
        widget.readingApi ??
        (widget.apiClient is HttpDestiladorApiClient
            ? HttpDestiladorReadingApi(
                widget.apiClient as HttpDestiladorApiClient,
              )
            : HttpDestiladorReadingApi(HttpDestiladorApiClient()));
    _bootstrapSession();
    unawaited(_initAndroidShareBridge());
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
    final activeJobId = source.activeJobId?.trim();
    if (activeJobId != null && activeJobId.isNotEmpty) {
      setState(() {
        _selectedSource = source;
        _selectedSourceId = source.id;
        _selectedSourceTitle = source.title;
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
      _panel = _ActivePanel.sourceDetail;
    });
  }

  void _onOpenExistingSource(String sourceId) {
    setState(() {
      if (sourceId != _selectedSourceId) {
        _selectedResultLensKey = null;
        _selectedSource = null;
      }
      _selectedSourceId = sourceId;
      _selectedSourceTitle = sourceId;
      _panel = _ActivePanel.sourceDetail;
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
      setState(() => _panel = _ActivePanel.sourceDetail);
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
        final title = _selectedSourceTitle ?? sourceId;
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
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  key: const Key('batch_queue_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DestiladorTokens.space4,
                    vertical: DestiladorTokens.space2,
                  ),
                  decoration: const BoxDecoration(
                    color: DestiladorColors.surface,
                    border: Border(
                      bottom: BorderSide(color: DestiladorColors.border),
                    ),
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
            setState(() => _panel = _ActivePanel.exportSource);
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

  Widget _buildPairedHostBar(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      key: const Key('shell_paired_host_bar'),
      padding: const EdgeInsets.symmetric(
        horizontal: DestiladorTokens.space3,
        vertical: DestiladorTokens.space1,
      ),
      decoration: const BoxDecoration(
        color: DestiladorColors.surface,
        border: Border(bottom: BorderSide(color: DestiladorColors.border)),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            _hasToken ? Icons.verified_user_outlined : Icons.dns_outlined,
            size: 16,
            color: _hasToken
                ? DestiladorColors.action
                : DestiladorColors.textSecondary,
          ),
          const SizedBox(width: DestiladorTokens.space2),
          Expanded(
            child: Text(
              'Motor: ${formatHostSummary(_currentBaseUrl)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: DestiladorColors.textSecondary,
              ),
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
            label: Text(_hasToken ? 'Trocar host' : 'Parear'),
          ),
        ],
      ),
    );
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

    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= DestiladorTokens.desktopBreakpoint;
    final detail = _buildDetailPanel(context);

    if (isDesktop) {
      return PopScope(
        canPop: _panel == _ActivePanel.none,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _panel != _ActivePanel.none) {
            _handleSystemPop();
          }
        },
        child: Scaffold(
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
                  child: Column(
                    children: <Widget>[
                      _buildPairedHostBar(context),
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
        ),
      );
    }

    return PopScope(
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
              if (detail == null) _buildPairedHostBar(context),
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
                      const Icon(
                        Icons.devices_outlined,
                        size: 44,
                        color: DestiladorColors.action,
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
                          color: DestiladorColors.textSecondary,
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
                            color: DestiladorColors.danger,
                          ),
                        ),
                      ],
                      const SizedBox(height: DestiladorTokens.space4),
                      FilledButton.icon(
                        key: const Key('first_run_pair_submit_button'),
                        onPressed: _submitting ? null : _submit,
                        icon: _submitting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: DestiladorColors.bg,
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
                    ?.copyWith(color: DestiladorColors.danger),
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
            ],
          ),
        ),
      ),
    );
  }
}
