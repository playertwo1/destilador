import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/session_store.dart';
import '../../core/theme.dart';
import '../../shared/destructive_confirm_dialog.dart';

/// Etapas exibidas em coluna na Tela 04 (em ordem do pipeline).
const List<String> _pipelineStages = <String>[
  'queued',
  'ingesting',
  'transcribing',
  'segmenting',
  'extracting',
  'indexing',
];

const Map<String, String> _stageLabels = <String, String>{
  'queued': 'Na fila',
  'ingesting': 'Ingestão',
  'transcribing': 'Transcrição',
  'segmenting': 'Segmentação',
  'extracting': 'Extração',
  'indexing': 'Indexação',
};

const Map<String, String> _errorMessages = <String, String>{
  'SOURCE_UNSUPPORTED':
      'Fonte não suportada. Importe um arquivo ou legenda autorizada.',
  'LLM_UNAVAILABLE': 'O motor de extração não está disponível. Verifique o serviço local e tente novamente.',
  'BUDGET_EXCEEDED': 'Orçamento do perfil remoto atingido. Os resultados anteriores foram preservados.',
  'TRANSCRIPTION_FAILED': 'Não foi possível concluir a transcrição. Tente novamente ou importe legenda.',
  'CANCELED': 'Processamento cancelado pelo usuário.',
};

/// Tela 04 — Acompanhamento e recuperação de job de processamento.
class ProcessingScreen extends StatefulWidget {
  const ProcessingScreen({
    super.key,
    required this.api,
    required this.stateStore,
    required this.jobId,
    this.pollInterval = const Duration(seconds: 2),
    this.onOpenResult,
    this.onOpenTranscript,
    this.onOpenTranscriptForSource,
    this.onBackToLibrary,
    this.onJobChanged,
    this.onJobUpdated,
  });

  final DestiladorApiClient api;
  final ClientStateStore stateStore;
  final String jobId;
  final Duration pollInterval;
  final VoidCallback? onOpenResult;
  final VoidCallback? onOpenTranscript;
  final void Function(String sourceId)? onOpenTranscriptForSource;
  final VoidCallback? onBackToLibrary;
  final void Function(String newJobId)? onJobChanged;
  final void Function(JobStatus job)? onJobUpdated;

  @override
  State<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends State<ProcessingScreen>
    with WidgetsBindingObserver {
  late String _activeJobId;
  JobStatus? _job;
  Timer? _pollTimer;
  DateTime _mountedAt = DateTime.now();
  bool _loading = true;
  bool _actionBusy = false;
  bool _pollInFlight = false;
  bool _pausedForLifecycle = false;
  bool _hasPersistedJobId = false;
  String? _lastPersistedJobId;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activeJobId = widget.jobId;
    _mountedAt = DateTime.now();
    _fetchJob(initial: true);
  }

  @override
  void dispose() {
    // Fechar o cliente interrompe apenas o polling local; o worker segue ativo.
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _pausedForLifecycle = true;
      _pollTimer?.cancel();
      _pollTimer = null;
    } else if (state == AppLifecycleState.resumed) {
      final wasPaused = _pausedForLifecycle;
      _pausedForLifecycle = false;
      final current = _job;
      if (wasPaused && (current == null || !current.isTerminal)) {
        _fetchJob();
      }
    }
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (!mounted || _pausedForLifecycle) return;
    final current = _job;
    if (current != null && current.isTerminal) {
      return;
    }
    _pollTimer = Timer(widget.pollInterval, () {
      _fetchJob();
    });
  }

  Future<void> _persistActiveJobIdIfChanged(String? nextJobId) async {
    if (_hasPersistedJobId && _lastPersistedJobId == nextJobId) {
      return;
    }
    _hasPersistedJobId = true;
    _lastPersistedJobId = nextJobId;
    await widget.stateStore.saveActiveJobId(nextJobId);
  }

  Future<void> _fetchJob({bool initial = false}) async {
    if (_pollInFlight) return;
    _pollInFlight = true;
    _pollTimer?.cancel();
    try {
      final status = await widget.api.getJob(_activeJobId);
      if (!mounted) return;

      final stateLower = status.state.toLowerCase();
      final desiredPersistedId =
          (stateLower == 'succeeded' ||
              stateLower == 'canceled' ||
              stateLower == 'failed')
          ? null
          : status.jobId;
      await _persistActiveJobIdIfChanged(desiredPersistedId);

      if (!mounted) return;
      final previous = _job;
      final unchanged =
          previous != null &&
          previous.sameSnapshot(status) &&
          !_loading &&
          _errorMessage == null;
      if (!unchanged) {
        setState(() {
          _job = status;
          _activeJobId = status.jobId;
          _loading = false;
          _errorMessage = null;
        });
        widget.onJobUpdated?.call(status);
      }

      if (status.isTerminal) {
        _pollTimer?.cancel();
      } else {
        _scheduleNextPoll();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = e.message;
      });
      _scheduleNextPoll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = 'Falha ao consultar status do job: $e';
      });
      _scheduleNextPoll();
    } finally {
      _pollInFlight = false;
    }
  }

  Future<void> _cancelJob() async {
    if (_actionBusy) return;
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Cancelar processamento?',
      message:
          'O processamento em andamento será interrompido. Etapas ainda não '
          'concluídas precisarão ser retomadas depois.',
      confirmLabel: 'Confirmar cancelamento',
      cancelLabel: 'Voltar',
    );
    if (!confirmed || !mounted || _actionBusy) return;
    setState(() {
      _actionBusy = true;
      _errorMessage = null;
    });
    try {
      final updated = await widget.api.cancelJob(_activeJobId);
      if (updated.isTerminal && updated.state.toLowerCase() != 'partial') {
        await _persistActiveJobIdIfChanged(null);
      }
      if (!mounted) return;
      setState(() {
        _job = updated;
        _actionBusy = false;
      });
      widget.onJobUpdated?.call(updated);
      if (updated.isTerminal) {
        _pollTimer?.cancel();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _actionBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Não foi possível cancelar o job: $e';
        _actionBusy = false;
      });
    }
  }

  Future<void> _retryJob() async {
    if (_actionBusy) return;
    setState(() {
      _actionBusy = true;
      _errorMessage = null;
    });
    try {
      final nextJob = await widget.api.retryJob(_activeJobId);
      await _persistActiveJobIdIfChanged(nextJob.jobId);
      if (!mounted) return;
      setState(() {
        _job = nextJob;
        _activeJobId = nextJob.jobId;
        _actionBusy = false;
      });
      widget.onJobChanged?.call(nextJob.jobId);
      widget.onJobUpdated?.call(nextJob);
      if (!nextJob.isTerminal) {
        _scheduleNextPoll();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _actionBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Não foi possível retomar o job: $e';
        _actionBusy = false;
      });
    }
  }

  String _stateHeadline(JobStatus? job) {
    if (job == null) return 'Consultando job...';
    return switch (job.state.toLowerCase()) {
      'succeeded' => 'Concluído',
      'partial' => 'Concluído parcialmente',
      'failed' => 'Falha no processamento',
      'canceled' => 'Cancelado',
      'canceling' => 'Cancelando...',
      'queued' => 'Na fila',
      _ => 'Processando',
    };
  }

  String _actionableError(JobStatus job) {
    final code = job.errorCode?.trim();
    if (code != null && _errorMessages.containsKey(code)) {
      return _errorMessages[code]!;
    }
    if (code != null && code.isNotEmpty) {
      return 'O processamento falhou ($code). Revise a fonte ou tente novamente.';
    }
    return 'O processamento falhou antes de concluir todas as etapas.';
  }

  int _stageIndex(String stage) {
    final normalized = stage.toLowerCase();
    final idx = _pipelineStages.indexOf(normalized);
    if (idx >= 0) return idx;
    if (normalized == 'done' || normalized == 'succeeded') {
      return _pipelineStages.length;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final job = _job;
    final stateLower = job?.state.toLowerCase() ?? '';
    final isTerminal = job?.isTerminal ?? false;
    final hasDeterminateTotal = job?.workTotal != null && (job!.workTotal! > 0);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(DestiladorTokens.space4),
              children: <Widget>[
                Text('Processamento', style: theme.textTheme.headlineMedium),
                if (job?.sourceTitle != null &&
                    job!.sourceTitle!.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space1),
                  Text(
                    job.sourceTitle!,
                    key: const Key('job_source_title'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: DestiladorColors.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: DestiladorTokens.space1),
                Wrap(
                  spacing: DestiladorTokens.space3,
                  runSpacing: DestiladorTokens.space1,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      _stateHeadline(job),
                      key: const Key('job_state_label'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: switch (stateLower) {
                          'succeeded' => DestiladorColors.action,
                          'partial' => DestiladorColors.warning,
                          'failed' => DestiladorColors.danger,
                          _ => DestiladorColors.text,
                        },
                      ),
                    ),
                    _ElapsedDurationText(
                      startedAt: job?.startedAt ?? _mountedAt,
                      isTerminal: isTerminal,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: DestiladorColors.textSecondary,
                        fontFeatures: DestiladorTokens.tabularFigures,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space4),
                if (_loading && job == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: DestiladorTokens.space6,
                    ),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else ...<Widget>[
                  _buildProgressSection(
                    theme,
                    job,
                    hasDeterminateTotal,
                    isTerminal,
                  ),
                  const SizedBox(height: DestiladorTokens.space4),
                  if (stateLower == 'partial') _buildPartialBanner(theme),
                  if (stateLower == 'failed' && job != null)
                    _buildFailedBanner(theme, job),
                  if (_errorMessage != null) _buildConnectionWarning(theme),
                  const SizedBox(height: DestiladorTokens.space2),
                  Text('Etapas', style: theme.textTheme.titleMedium),
                  const SizedBox(height: DestiladorTokens.space2),
                  ..._buildStageRows(theme, job),
                  const SizedBox(height: DestiladorTokens.space4),
                  _buildActions(theme, job, stateLower, isTerminal),
                  const SizedBox(height: DestiladorTokens.space3),
                  Text(
                    'Fechar o aplicativo não interrompe o processamento no motor local.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgressSection(
    ThemeData theme,
    JobStatus? job,
    bool hasDeterminateTotal,
    bool isTerminal,
  ) {
    final stateLower = job?.state.toLowerCase() ?? '';
    final double? indicatorValue;
    final String progressLabel;

    if (hasDeterminateTotal) {
      final total = job!.workTotal!;
      final done = job.workDone.clamp(0, total);
      final ratio = done / total;
      indicatorValue = ratio;
      final pct = (ratio * 100).round();
      progressLabel = '$done de $total ($pct%)';
    } else if (stateLower == 'succeeded') {
      indicatorValue = 1.0;
      progressLabel = 'Todas as etapas concluídas';
    } else if (isTerminal) {
      indicatorValue = 0.0;
      progressLabel = 'Sem total informado';
    } else {
      indicatorValue = null;
      progressLabel = 'Progresso indeterminado — aguardando total';
    }

    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: DestiladorColors.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: DestiladorColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LinearProgressIndicator(
            key: const Key('job_progress_bar'),
            value: indicatorValue,
            minHeight: 8,
            borderRadius: BorderRadius.circular(4),
            backgroundColor: DestiladorColors.bg,
            color: switch (stateLower) {
              'failed' => DestiladorColors.danger,
              'partial' => DestiladorColors.warning,
              _ => DestiladorColors.action,
            },
          ),
          const SizedBox(height: DestiladorTokens.space2),
          Text(
            progressLabel,
            key: const Key('job_progress_label'),
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFeatures: DestiladorTokens.tabularFigures,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPartialBanner(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
      child: Container(
        key: const Key('job_partial_banner'),
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: DestiladorColors.warning.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(color: DestiladorColors.warning),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Icon(
              Icons.warning_amber_rounded,
              color: DestiladorColors.warning,
              size: 20,
            ),
            const SizedBox(width: DestiladorTokens.space2),
            Expanded(
              child: Text(
                'Transcrição disponível; parte das lentes falhou',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFailedBanner(ThemeData theme, JobStatus job) {
    return Padding(
      padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
      child: Container(
        key: const Key('job_failed_banner'),
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: DestiladorColors.danger.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(color: DestiladorColors.danger),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Icon(
              Icons.error_outline,
              color: DestiladorColors.danger,
              size: 20,
            ),
            const SizedBox(width: DestiladorTokens.space2),
            Expanded(
              child: Text(
                _actionableError(job),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionWarning(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
      child: Container(
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: DestiladorColors.surface,
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(color: DestiladorColors.warning),
        ),
        child: Wrap(
          spacing: DestiladorTokens.space2,
          runSpacing: DestiladorTokens.space2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            const Icon(
              Icons.cloud_off_outlined,
              color: DestiladorColors.warning,
              size: 18,
            ),
            Text(
              _errorMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: DestiladorColors.text,
              ),
            ),
            TextButton(
              onPressed: () => _fetchJob(),
              child: const Text('Atualizar agora'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildStageRows(ThemeData theme, JobStatus? job) {
    final stateLower = job?.state.toLowerCase() ?? '';
    final stageLower = job?.stage.toLowerCase() ?? '';
    final isPartial = stateLower == 'partial' || stageLower == 'partial';
    final int activeIdx;
    if (job == null) {
      activeIdx = 0;
    } else if (stateLower == 'succeeded') {
      activeIdx = _pipelineStages.length;
    } else if (isPartial) {
      activeIdx = _pipelineStages.indexOf('extracting');
    } else {
      activeIdx = _stageIndex(job.stage);
    }

    return List<Widget>.generate(_pipelineStages.length, (index) {
      final stage = _pipelineStages[index];
      final label = _stageLabels[stage] ?? stage;

      final bool isDone = index < activeIdx;
      final bool isCurrent = index == activeIdx && stateLower != 'succeeded';

      final IconData icon;
      final Color iconColor;
      final String statusText;

      if (isDone) {
        icon = Icons.check_circle;
        iconColor = DestiladorColors.action;
        statusText = 'Concluída';
      } else if (isCurrent && stateLower == 'failed') {
        icon = Icons.error_outline;
        iconColor = DestiladorColors.danger;
        statusText = 'Falha';
      } else if (isCurrent && isPartial) {
        icon = Icons.warning_amber_rounded;
        iconColor = DestiladorColors.warning;
        statusText = 'Parcial';
      } else if (isCurrent && stateLower == 'canceled') {
        icon = Icons.cancel_outlined;
        iconColor = DestiladorColors.textSecondary;
        statusText = 'Cancelada';
      } else if (isCurrent) {
        icon = Icons.radio_button_checked;
        iconColor = DestiladorColors.action;
        statusText = 'Em andamento';
      } else {
        icon = Icons.radio_button_unchecked;
        iconColor = DestiladorColors.textSecondary;
        statusText = 'Pendente';
      }

      return Padding(
        padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
        child: Container(
          key: Key('stage_row_$stage'),
          decoration: BoxDecoration(
            color: isCurrent
                ? const Color(0xFF1C2E23)
                : DestiladorColors.surface,
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
            border: Border.all(
              color: isCurrent ? iconColor : DestiladorColors.border,
              width: isCurrent ? 1.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  width: isCurrent ? 4 : 0,
                  color: isCurrent ? iconColor : Colors.transparent,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DestiladorTokens.space3,
                      vertical: DestiladorTokens.space3,
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(icon, color: iconColor, size: 20),
                        const SizedBox(width: DestiladorTokens.space3),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                label,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: isCurrent
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                              Text(
                                statusText,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: isCurrent
                                      ? iconColor
                                      : DestiladorColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _buildActions(
    ThemeData theme,
    JobStatus? job,
    String stateLower,
    bool isTerminal,
  ) {
    final canRetry = job?.canRetry ?? false;

    return Wrap(
      spacing: DestiladorTokens.space2,
      runSpacing: DestiladorTokens.space2,
      children: <Widget>[
        if (!isTerminal && job != null)
          OutlinedButton.icon(
            key: const Key('cancel_job_button'),
            onPressed: _actionBusy ? null : _cancelJob,
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: Text(_actionBusy ? 'Cancelando...' : 'Cancelar'),
          ),
        if (stateLower == 'partial') ...<Widget>[
          FilledButton.icon(
            key: const Key('open_transcript_button'),
            onPressed: () {
              final srcId = job?.sourceId ?? '';
              if (widget.onOpenTranscriptForSource != null &&
                  srcId.isNotEmpty) {
                widget.onOpenTranscriptForSource!(srcId);
              } else {
                widget.onOpenTranscript?.call();
              }
            },
            icon: const Icon(Icons.subtitles_outlined, size: 18),
            label: const Text('Ler transcrição parcial'),
          ),
          OutlinedButton.icon(
            key: const Key('retry_job_button'),
            onPressed: _actionBusy ? null : _retryJob,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Tentar novamente'),
          ),
        ],
        if (stateLower == 'failed' && canRetry)
          FilledButton.icon(
            key: const Key('retry_job_button'),
            onPressed: _actionBusy ? null : _retryJob,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Tentar novamente'),
          ),
        if (stateLower == 'succeeded')
          FilledButton.icon(
            key: const Key('open_result_button'),
            onPressed: widget.onOpenResult,
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            label: const Text('Ver resultado'),
          ),
        if (stateLower == 'canceled' && canRetry)
          FilledButton.icon(
            key: const Key('retry_job_button'),
            onPressed: _actionBusy ? null : _retryJob,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Tentar novamente'),
          ),
        if (widget.onBackToLibrary != null)
          TextButton.icon(
            onPressed: widget.onBackToLibrary,
            icon: const Icon(Icons.arrow_back, size: 18),
            label: const Text('Voltar à biblioteca'),
          ),
      ],
    );
  }
}

/// Widget folha dedicado ao relógio de duração para evitar reconstruir toda a
/// `ProcessingScreen` a cada segundo.
class _ElapsedDurationText extends StatefulWidget {
  const _ElapsedDurationText({
    required this.startedAt,
    required this.isTerminal,
    this.style,
  });

  final DateTime startedAt;
  final bool isTerminal;
  final TextStyle? style;

  @override
  State<_ElapsedDurationText> createState() => _ElapsedDurationTextState();
}

class _ElapsedDurationTextState extends State<_ElapsedDurationText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _ElapsedDurationText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isTerminal != widget.isTerminal ||
        oldWidget.startedAt != widget.startedAt) {
      _syncTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.isTerminal) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || widget.isTerminal) {
        _timer?.cancel();
        return;
      }
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final diff = DateTime.now().difference(widget.startedAt);
    final ms = diff.isNegative ? 0 : diff.inMilliseconds;
    return Text(
      'Duração: ${formatDurationMs(ms)}',
      key: const Key('job_elapsed_duration'),
      style: widget.style,
    );
  }
}
