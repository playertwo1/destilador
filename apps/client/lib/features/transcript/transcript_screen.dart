import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';
import '../../shared/destructive_confirm_dialog.dart';
import '../../shared/inline_error_banner.dart';
import 'transcript_media_controller.dart';

/// Converte string `MM:SS` ou `HH:MM:SS` para milissegundos; retorna `null` se inválida.
int? _parseManualTimestampMs(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return null;
  final parts = cleaned.split(':');
  if (parts.length == 2) {
    final minutes = int.tryParse(parts[0]);
    final seconds = int.tryParse(parts[1]);
    if (minutes == null ||
        seconds == null ||
        minutes < 0 ||
        seconds < 0 ||
        seconds >= 60) {
      return null;
    }
    return ((minutes * 60) + seconds) * 1000;
  }
  if (parts.length == 3) {
    final hours = int.tryParse(parts[0]);
    final minutes = int.tryParse(parts[1]);
    final seconds = int.tryParse(parts[2]);
    if (hours == null ||
        minutes == null ||
        seconds == null ||
        hours < 0 ||
        minutes < 0 ||
        minutes >= 60 ||
        seconds < 0 ||
        seconds >= 60) {
      return null;
    }
    return ((hours * 3600) + (minutes * 60) + seconds) * 1000;
  }
  return null;
}

/// Deriva rótulo de precisão declarada a partir do método da transcrição.
String _deriveDeclaredPrecision(TranscriptInfo? info) {
  final method = (info?.method ?? '').toLowerCase();
  if (method == 'human_caption' || method == 'auto_caption') {
    return 'subtitle_segment';
  }
  if (method == 'word') {
    return 'word';
  }
  return 'segment';
}

const List<double> _kPlaybackSpeeds = <double>[1.0, 1.25, 1.5, 2.0];
const int _kSkipStepMs = 15000;

/// Tela 06 — Transcrição pesquisável com intervalos tabulares, destaques manuais
/// ancorados em segmentos, navegação rápida (-15s/+15s) e player local opcional.
class TranscriptScreen extends StatefulWidget {
  const TranscriptScreen({
    super.key,
    required this.readingApi,
    required this.sourceId,
    required this.sourceTitle,
    this.sourceKind,
    this.highlightSegmentId,
    this.highlightStartMs,
    this.highlightEndMs,
    this.canonicalUrl,
    this.onBack,
    this.mediaPlayer,
  });

  final DestiladorReadingApi readingApi;
  final String sourceId;
  final String sourceTitle;
  final String? sourceKind;
  final String? highlightSegmentId;
  final int? highlightStartMs;
  final int? highlightEndMs;
  final String? canonicalUrl;
  final VoidCallback? onBack;
  final TranscriptMediaPlayer? mediaPlayer;

  @override
  State<TranscriptScreen> createState() => _TranscriptScreenState();
}

class _TranscriptScreenState extends State<TranscriptScreen> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _seekController = TextEditingController();
  final FocusNode _seekFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _highlightedKey = GlobalKey();
  final Key _centerKey = const ValueKey<String>('transcript_center_sliver');

  late final TranscriptMediaPlayer _mediaPlayer;
  late final bool _ownsMediaPlayer;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _playingSub;

  bool _loading = true;
  String? _error;
  TranscriptInfo? _activeTranscript;
  List<SegmentItem> _segments = const <SegmentItem>[];
  final Map<String, int> _segmentOrdinalById = <String, int>{};
  List<HighlightItem> _highlights = const <HighlightItem>[];
  final Set<String> _busySegmentIds = <String>{};
  String? _highlightsLoadError;
  String? _highlightError;

  bool _mediaAvailable = false;
  bool _downloadingMedia = false;
  File? _downloadedMediaFile;
  Uint8List? _fallbackMediaBytes;
  bool _isPlaying = false;
  bool _hasStartedMedia = false;
  double _playbackRate = 1.0;

  bool _detailsExpanded = false;
  bool _followPlayback = true;
  String? _activeHighlightSegmentId;
  int? _activeStartMs;
  int? _activeEndMs;
  int? _anchorIndex;
  int _scrollEpoch = 0;

  bool get _isTimed {
    final active = _activeTranscript;
    if (active?.isTimed != null) return active!.isTimed!;
    if (active != null &&
        active.method.trim().toLowerCase() == 'document_extract') {
      return false;
    }
    if (active?.sourceKind != null && active!.sourceKind!.trim().isNotEmpty) {
      return isTimedSourceKind(active.sourceKind);
    }
    if (widget.sourceKind != null && widget.sourceKind!.trim().isNotEmpty) {
      return isTimedSourceKind(widget.sourceKind);
    }
    return true;
  }

  String _segmentLocationLabel(SegmentItem segment) {
    if (_isTimed) return segment.formattedRange;
    return formatSegmentOrdinalLabel(segment.ordinal);
  }

  String _highlightLocationLabel(HighlightItem hl) {
    if (_isTimed) return hl.formattedRange;
    final ordinal = _segmentOrdinalById[hl.segmentId];
    if (ordinal != null) {
      return formatSegmentOrdinalLabel(ordinal);
    }
    for (final seg in _segments) {
      if (seg.id == hl.segmentId) {
        return formatSegmentOrdinalLabel(seg.ordinal);
      }
    }
    if (hl.formattedRange.startsWith('Trecho')) {
      return hl.formattedRange;
    }
    return 'Trecho';
  }

  @override
  void initState() {
    super.initState();
    _ownsMediaPlayer = widget.mediaPlayer == null;
    _mediaPlayer = widget.mediaPlayer ?? AudioPlayersTranscriptPlayer();
    _posSub = _mediaPlayer.onPositionChanged.listen(_onMediaPositionChanged);
    _playingSub = _mediaPlayer.onPlayingChanged.listen((playing) {
      if (!mounted) return;
      setState(() => _isPlaying = playing);
    });

    _activeHighlightSegmentId = widget.highlightSegmentId;
    _activeStartMs = widget.highlightStartMs;
    _activeEndMs = widget.highlightEndMs;
    if (_activeStartMs != null) {
      _seekController.text = formatDurationMs(_activeStartMs);
    }
    _loadTranscript();
    _loadHighlights();
    if (_isTimed) {
      _probeLocalMedia();
    }
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _playingSub?.cancel();
    if (_ownsMediaPlayer) {
      _mediaPlayer.dispose();
    }
    final tempFile = _downloadedMediaFile;
    _downloadedMediaFile = null;
    if (tempFile != null) {
      unawaited(_cleanupTempMediaFile(tempFile));
    }
    _searchController.dispose();
    _seekController.dispose();
    _seekFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final palette = DestiladorThemeColors.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? palette.danger : null,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _scrollToHighlightedIfFollowing() {
    if (!mounted || !_followPlayback) return;
    final ctx = _highlightedKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.15,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _cleanupTempMediaFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Limpeza best-effort do arquivo temporário de reprodução.
    }
  }

  void _onMediaPositionChanged(Duration position) {
    if (!mounted) return;
    final posMs = position.inMilliseconds;
    SegmentItem? match;
    for (final seg in _segments) {
      if (seg.startMs <= posMs && seg.endMs >= posMs) {
        match = seg;
        break;
      }
    }
    if (match != null && match.id != _activeHighlightSegmentId) {
      setState(() {
        _activeHighlightSegmentId = match!.id;
        _activeStartMs = posMs;
        _activeEndMs = match.endMs;
        if (!_seekFocusNode.hasFocus) {
          _seekController.text = formatDurationMs(posMs);
        }
      });
      if (_followPlayback) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToHighlightedIfFollowing();
        });
      }
    }
  }

  Future<void> _loadHighlights() async {
    if (mounted && _highlightsLoadError != null) {
      setState(() => _highlightsLoadError = null);
    }
    try {
      final items = await widget.readingApi.listHighlights(widget.sourceId);
      if (!mounted) return;
      setState(() {
        _highlights = items;
        _highlightsLoadError = null;
        _highlightError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsLoadError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsLoadError = 'Não foi possível carregar os destaques: $e';
      });
    }
  }

  Future<void> _probeLocalMedia() async {
    try {
      final available = await widget.readingApi.hasSourceMedia(widget.sourceId);
      if (!mounted) return;
      if (available) {
        setState(() {
          _mediaAvailable = true;
        });
        return;
      }
      // Compatibilidade com clientes fake de teste que só sobrescrevem
      // fetchSourceMediaBytes e retornam false no default de hasSourceMedia.
      if (widget.readingApi is! HttpDestiladorReadingApi) {
        final bytes = await widget.readingApi.fetchSourceMediaBytes(
          widget.sourceId,
        );
        if (!mounted || bytes == null || bytes.isEmpty) return;
        setState(() {
          _fallbackMediaBytes = Uint8List.fromList(bytes);
          _mediaAvailable = true;
        });
      }
    } catch (_) {
      // Sem mídia local disponível: mantém modo transcrição puro.
    }
  }

  Future<void> _loadTranscript({String? query}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final transcripts = await widget.readingApi.listTranscripts(
        widget.sourceId,
      );
      if (!mounted) return;
      if (transcripts.isEmpty) {
        setState(() {
          _activeTranscript = null;
          _segments = const <SegmentItem>[];
          _loading = false;
        });
        return;
      }
      final trimmedQuery = query?.trim();
      final effectiveQuery = (trimmedQuery != null && trimmedQuery.isNotEmpty)
          ? trimmedQuery
          : null;
      TranscriptInfo transcript =
          (effectiveQuery != null && _activeTranscript != null)
          ? transcripts.firstWhere(
              (t) => t.id == _activeTranscript!.id,
              orElse: () => transcripts.first,
            )
          : transcripts.first;
      List<SegmentItem> segments = await widget.readingApi.listSegments(
        transcript.id,
        q: effectiveQuery,
      );
      final targetSegId = _activeHighlightSegmentId;
      if (effectiveQuery == null &&
          transcripts.length > 1 &&
          targetSegId != null &&
          targetSegId.isNotEmpty &&
          !segments.any((s) => s.id == targetSegId)) {
        for (var i = 1; i < transcripts.length; i++) {
          final candidate = transcripts[i];
          final candidateSegments = await widget.readingApi.listSegments(
            candidate.id,
            q: effectiveQuery,
          );
          if (candidateSegments.any((s) => s.id == targetSegId)) {
            transcript = candidate;
            segments = candidateSegments;
            break;
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _activeTranscript = transcript;
        _segments = segments;
        for (final seg in segments) {
          _segmentOrdinalById[seg.id] = seg.ordinal;
        }
        if (!_isTimed) {
          _mediaAvailable = false;
        }
        _loading = false;
        _anchorIndex = _findHighlightedIndex();
        _scrollEpoch += 1;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao carregar transcrição: $e';
        _loading = false;
      });
    }
  }

  HighlightItem? _highlightForSegment(String segmentId) {
    for (final hl in _highlights) {
      if (hl.segmentId == segmentId) return hl;
    }
    return null;
  }

  bool _isHighlighted(SegmentItem segment) {
    if (_activeHighlightSegmentId != null &&
        _activeHighlightSegmentId!.isNotEmpty) {
      return segment.id == _activeHighlightSegmentId;
    }
    if (_activeStartMs != null) {
      final end = _activeEndMs ?? _activeStartMs!;
      return segment.endMs >= _activeStartMs! && segment.startMs <= end;
    }
    return false;
  }

  int? _findHighlightedIndex() {
    for (var i = 0; i < _segments.length; i++) {
      if (_isHighlighted(_segments[i])) {
        return i;
      }
    }
    return null;
  }

  int _maxTimelineMs() {
    var maxMs = _activeTranscript?.durationMs ?? 0;
    for (final seg in _segments) {
      if (seg.endMs > maxMs) {
        maxMs = seg.endMs;
      }
    }
    return maxMs;
  }

  SegmentItem? _findSegmentForMs(int targetMs, {bool fallbackNearest = false}) {
    for (final seg in _segments) {
      if (seg.startMs <= targetMs && seg.endMs >= targetMs) {
        return seg;
      }
    }
    if (!fallbackNearest || _segments.isEmpty) return null;
    SegmentItem nearest = _segments.first;
    var bestDist = (nearest.startMs - targetMs).abs();
    for (final seg in _segments.skip(1)) {
      final dist = (seg.startMs - targetMs).abs();
      if (dist < bestDist) {
        bestDist = dist;
        nearest = seg;
      }
    }
    return nearest;
  }

  Future<void> _seekToMs(
    int targetMs, {
    String? explicitSegmentId,
    bool fallbackNearest = false,
  }) async {
    final maxMs = _maxTimelineMs();
    final clampedMs = maxMs > 0
        ? targetMs.clamp(0, maxMs)
        : (targetMs < 0 ? 0 : targetMs);
    SegmentItem? match;
    if (explicitSegmentId != null && explicitSegmentId.isNotEmpty) {
      for (final seg in _segments) {
        if (seg.id == explicitSegmentId) {
          match = seg;
          break;
        }
      }
    }
    match ??= _findSegmentForMs(clampedMs, fallbackNearest: fallbackNearest);

    final message = _isTimed
        ? (match != null
              ? 'Tempo ${formatDurationMs(clampedMs)} localizado em ${match.formattedRange}.'
              : 'Nenhum segmento carregado cobre ${formatDurationMs(clampedMs)}.')
        : (match != null
              ? '${formatSegmentOrdinalLabel(match.ordinal)} localizado.'
              : 'Nenhum trecho correspondente carregado.');

    setState(() {
      if (_isTimed) {
        _seekController.text = formatDurationMs(clampedMs);
      }
      _activeHighlightSegmentId = match?.id ?? explicitSegmentId;
      _activeStartMs = clampedMs;
      _activeEndMs = match?.endMs ?? clampedMs;
      if (match != null) {
        _anchorIndex = _segments.indexWhere((s) => s.id == match!.id);
        _scrollEpoch += 1;
      }
    });
    _showSnackBar(message);

    if (_isTimed && _mediaAvailable && _hasStartedMedia) {
      try {
        await _mediaPlayer.seek(Duration(milliseconds: clampedMs));
      } catch (_) {}
    }
  }

  void _applyManualSeek() {
    final targetMs = _parseManualTimestampMs(_seekController.text);
    if (targetMs == null) {
      const invalidMsg =
          'Informe um tempo válido no formato MM:SS ou HH:MM:SS.';
      _showSnackBar(invalidMsg, isError: true);
      return;
    }
    _seekFocusNode.unfocus();
    _seekToMs(targetMs);
  }

  void _toggleFollowPlayback() {
    final nextValue = !_followPlayback;
    setState(() {
      _followPlayback = nextValue;
    });
    if (nextValue) {
      if (_highlightedKey.currentContext != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToHighlightedIfFollowing();
        });
      } else {
        final idx = _findHighlightedIndex();
        if (idx != null) {
          setState(() {
            _anchorIndex = idx;
            _scrollEpoch += 1;
          });
        }
      }
    }
  }

  void _skipByMs(int deltaMs) {
    final currentMs =
        _activeStartMs ?? _parseManualTimestampMs(_seekController.text) ?? 0;
    _seekToMs(currentMs + deltaMs, fallbackNearest: true);
  }

  void _jumpToHighlight(HighlightItem highlight) {
    if (!_isTimed) {
      final idx = _segments.indexWhere((s) => s.id == highlight.segmentId);
      setState(() {
        _activeHighlightSegmentId = highlight.segmentId;
        if (idx >= 0) {
          _anchorIndex = idx;
          _scrollEpoch += 1;
        }
      });
      _showSnackBar(
        'Destaque localizado em ${_highlightLocationLabel(highlight)}.',
      );
      return;
    }
    _seekToMs(
      highlight.startMs,
      explicitSegmentId: highlight.segmentId,
      fallbackNearest: true,
    );
  }

  Future<void> _toggleMediaPlayback() async {
    if (!_mediaAvailable || _downloadingMedia) return;
    try {
      if (_isPlaying) {
        await _mediaPlayer.pause();
        if (mounted) setState(() => _isPlaying = false);
      } else if (_hasStartedMedia) {
        await _mediaPlayer.resume();
        if (mounted) setState(() => _isPlaying = true);
      } else {
        final startMs = _activeStartMs ?? 0;
        if (_downloadedMediaFile != null &&
            await _downloadedMediaFile!.exists()) {
          await _mediaPlayer.playFile(
            _downloadedMediaFile!.path,
            position: Duration(milliseconds: startMs),
            playbackRate: _playbackRate,
          );
        } else if (_fallbackMediaBytes != null) {
          await _mediaPlayer.playBytes(
            _fallbackMediaBytes!,
            position: Duration(milliseconds: startMs),
            playbackRate: _playbackRate,
          );
        } else {
          if (mounted) setState(() => _downloadingMedia = true);
          final safeId = widget.sourceId.replaceAll(
            RegExp(r'[^A-Za-z0-9_-]'),
            '_',
          );
          final tempFile = File(
            '${Directory.systemTemp.path}${Platform.pathSeparator}'
            'destilador_media_$safeId.bin',
          );
          final downloaded = await widget.readingApi.downloadSourceMediaToFile(
            widget.sourceId,
            tempFile,
          );
          if (!mounted) {
            if (downloaded != null) {
              unawaited(_cleanupTempMediaFile(downloaded));
            }
            return;
          }
          setState(() => _downloadingMedia = false);
          if (downloaded != null) {
            _downloadedMediaFile = downloaded;
            await _mediaPlayer.playFile(
              downloaded.path,
              position: Duration(milliseconds: startMs),
              playbackRate: _playbackRate,
            );
          } else {
            final bytes = await widget.readingApi.fetchSourceMediaBytes(
              widget.sourceId,
            );
            if (!mounted || bytes == null || bytes.isEmpty) {
              if (mounted) {
                setState(() {
                  _mediaAvailable = false;
                });
                _showSnackBar(
                  'Mídia não disponível para reprodução.',
                  isError: true,
                );
              }
              return;
            }
            _fallbackMediaBytes = Uint8List.fromList(bytes);
            await _mediaPlayer.playBytes(
              _fallbackMediaBytes!,
              position: Duration(milliseconds: startMs),
              playbackRate: _playbackRate,
            );
          }
        }
        if (mounted) {
          setState(() {
            _hasStartedMedia = true;
            _isPlaying = true;
          });
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _downloadingMedia = false;
      });
      _showSnackBar(
        'Reprodução de mídia indisponível neste ambiente.',
        isError: true,
      );
    }
  }

  Future<void> _setPlaybackRate(double rate) async {
    setState(() => _playbackRate = rate);
    try {
      await _mediaPlayer.setPlaybackRate(rate);
    } catch (_) {}
  }

  Future<void> _saveHighlight(SegmentItem segment, {String? note}) async {
    if (_busySegmentIds.contains(segment.id)) return;
    setState(() {
      _busySegmentIds.add(segment.id);
      _highlightError = null;
    });
    try {
      final created = await widget.readingApi.createHighlight(
        widget.sourceId,
        segmentId: segment.id,
        note: note,
        quote: segment.text,
      );
      if (!mounted) return;
      final updated = <HighlightItem>[..._highlights, created]
        ..sort((a, b) => a.startMs.compareTo(b.startMs));
      setState(() {
        _highlights = updated;
        _busySegmentIds.remove(segment.id);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightError = e.message;
        _busySegmentIds.remove(segment.id);
      });
      _showSnackBar(e.message, isError: true);
    } catch (e) {
      if (!mounted) return;
      final msg = 'Erro ao salvar destaque: $e';
      setState(() {
        _highlightError = msg;
        _busySegmentIds.remove(segment.id);
      });
      _showSnackBar(msg, isError: true);
    }
  }

  Future<void> _updateHighlightNote(
    HighlightItem highlight, {
    required String note,
  }) async {
    if (_busySegmentIds.contains(highlight.segmentId)) return;
    setState(() {
      _busySegmentIds.add(highlight.segmentId);
      _highlightError = null;
    });
    try {
      final updated = await widget.readingApi.updateHighlight(
        highlight.id,
        note: note,
      );
      if (!mounted) return;
      setState(() {
        _highlights = _highlights
            .map((h) => h.id == updated.id ? updated : h)
            .toList(growable: false);
        _busySegmentIds.remove(highlight.segmentId);
      });
      _showSnackBar('Nota atualizada sem perder o histórico de revisão.');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightError = e.message;
        _busySegmentIds.remove(highlight.segmentId);
      });
      _showSnackBar(e.message, isError: true);
    } catch (e) {
      if (!mounted) return;
      final msg = 'Erro ao atualizar nota do destaque: $e';
      setState(() {
        _highlightError = msg;
        _busySegmentIds.remove(highlight.segmentId);
      });
      _showSnackBar(msg, isError: true);
    }
  }

  Future<void> _deleteHighlight(HighlightItem highlight) async {
    if (_busySegmentIds.contains(highlight.segmentId)) return;
    final hasNote = highlight.note != null && highlight.note!.trim().isNotEmpty;
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Remover destaque?',
      itemLabel: _highlightLocationLabel(highlight),
      message: hasNote
          ? (_isTimed
                ? 'Este destaque possui uma nota pessoal vinculada que também será '
                      'removida. A transcrição original não será alterada.'
                : 'Este destaque possui uma nota pessoal vinculada que também será '
                      'removida. O texto original não será alterado.')
          : (_isTimed
                ? 'Esta ação remove o destaque salvo deste trecho. A transcrição '
                      'original não será alterada.'
                : 'Esta ação remove o destaque salvo deste trecho. O texto '
                      'original não será alterado.'),
      confirmLabel: 'Remover',
    );
    if (!confirmed ||
        !mounted ||
        _busySegmentIds.contains(highlight.segmentId)) {
      return;
    }
    setState(() {
      _busySegmentIds.add(highlight.segmentId);
      _highlightError = null;
    });
    try {
      await widget.readingApi.deleteHighlight(highlight.id);
      if (!mounted) return;
      setState(() {
        _highlights = _highlights
            .where((h) => h.id != highlight.id)
            .toList(growable: false);
        _busySegmentIds.remove(highlight.segmentId);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightError = e.message;
        _busySegmentIds.remove(highlight.segmentId);
      });
      _showSnackBar(e.message, isError: true);
    } catch (e) {
      if (!mounted) return;
      final msg = 'Erro ao remover destaque: $e';
      setState(() {
        _highlightError = msg;
        _busySegmentIds.remove(highlight.segmentId);
      });
      _showSnackBar(msg, isError: true);
    }
  }

  Future<void> _openHighlightNoteDialog(
    SegmentItem segment, {
    HighlightItem? existingHighlight,
    int? segmentIndex,
  }) async {
    final result = await showDialog<String?>(
      context: context,
      builder: (_) => _HighlightNoteDialog(
        segment: segment,
        locationLabel: _segmentLocationLabel(segment),
        initialNote: existingHighlight?.note,
        isEditing: existingHighlight != null,
      ),
    );
    if (result != null && mounted) {
      if (existingHighlight != null) {
        await _updateHighlightNote(existingHighlight, note: result);
      } else {
        await _saveHighlight(segment, note: result);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final precision = formatTranscriptPrecisionLabel(
      _deriveDeclaredPrecision(_activeTranscript),
    );
    final highlightedIndex = _findHighlightedIndex();
    final effectiveAnchor =
        (_anchorIndex != null &&
            _anchorIndex! > 0 &&
            _anchorIndex! < _segments.length)
        ? _anchorIndex!
        : null;
    final hasSegments = !_loading && _error == null && _segments.isNotEmpty;

    Widget buildHeader() {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          DestiladorTokens.space4,
          DestiladorTokens.space2,
          DestiladorTokens.space4,
          DestiladorTokens.space2,
        ),
        child: _buildCompactToolbar(textTheme, palette, precision),
      );
    }

    Widget buildEmptySegmentsCard() {
      final activeQuery = _searchController.text.trim();
      final hasQuery = activeQuery.isNotEmpty;
      return Card(
        key: const Key('transcript_empty_segments_card'),
        child: Padding(
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                hasQuery
                    ? 'Nenhum trecho encontrado para "$activeQuery".'
                    : (_isTimed
                          ? 'Nenhum segmento encontrado para esta transcrição.'
                          : 'Nenhum trecho encontrado para este texto.'),
                style: textTheme.bodyMedium?.copyWith(
                  color: palette.textSecondary,
                ),
              ),
              if (hasQuery) ...<Widget>[
                const SizedBox(height: DestiladorTokens.space3),
                OutlinedButton.icon(
                  key: const Key('transcript_clear_search_empty_button'),
                  onPressed: () {
                    _searchController.clear();
                    _loadTranscript();
                  },
                  icon: const Icon(Icons.clear, size: 18),
                  label: const Text('Limpar busca'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    Widget compactStatusBody;
    Widget listBody;
    if (_loading) {
      compactStatusBody = const Center(
        child: Padding(
          padding: EdgeInsets.all(DestiladorTokens.space6),
          child: CircularProgressIndicator(),
        ),
      );
      listBody = compactStatusBody;
    } else if (_error != null) {
      compactStatusBody = Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: _buildErrorCard(textTheme, palette),
      );
      listBody = SingleChildScrollView(child: compactStatusBody);
    } else if (_segments.isEmpty) {
      compactStatusBody = Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: buildEmptySegmentsCard(),
      );
      listBody = SingleChildScrollView(child: compactStatusBody);
    } else if (effectiveAnchor != null) {
      compactStatusBody = const SizedBox.shrink();
      // CustomScrollView ancorado no segmento alvo apenas em saltos explícitos
      // (key estável entre ticks de reprodução para não destruir o scroll).
      listBody = NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          if (notification.direction != ScrollDirection.idle &&
              _followPlayback) {
            setState(() => _followPlayback = false);
          }
          return false;
        },
        child: CustomScrollView(
          key: ValueKey<String>('csv-${_activeTranscript?.id}-$_scrollEpoch'),
          center: _centerKey,
          anchor: 0.15,
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(
                DestiladorTokens.space4,
                DestiladorTokens.space2,
                DestiladorTokens.space4,
                0,
              ),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate((context, revIndex) {
                  final segIndex = effectiveAnchor - 1 - revIndex;
                  final segment = _segments[segIndex];
                  return Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    child: _buildSegmentRow(
                      segment,
                      segIndex,
                      textTheme,
                      palette,
                      anchorKey: segIndex == highlightedIndex
                          ? _highlightedKey
                          : null,
                    ),
                  );
                }, childCount: effectiveAnchor),
              ),
            ),
            SliverPadding(
              key: _centerKey,
              padding: const EdgeInsets.fromLTRB(
                DestiladorTokens.space4,
                0,
                DestiladorTokens.space4,
                DestiladorTokens.space4,
              ),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate((context, offset) {
                  final segIndex = effectiveAnchor + offset;
                  final segment = _segments[segIndex];
                  return Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    child: _buildSegmentRow(
                      segment,
                      segIndex,
                      textTheme,
                      palette,
                      anchorKey: segIndex == highlightedIndex
                          ? _highlightedKey
                          : null,
                    ),
                  );
                }, childCount: _segments.length - effectiveAnchor),
              ),
            ),
          ],
        ),
      );
    } else {
      compactStatusBody = const SizedBox.shrink();
      listBody = NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          if (notification.direction != ScrollDirection.idle &&
              _followPlayback) {
            setState(() => _followPlayback = false);
          }
          return false;
        },
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(
            DestiladorTokens.space4,
            DestiladorTokens.space2,
            DestiladorTokens.space4,
            DestiladorTokens.space4,
          ),
          itemCount: _segments.length,
          itemBuilder: (context, segIndex) {
            final segment = _segments[segIndex];
            return Padding(
              padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
              child: _buildSegmentRow(
                segment,
                segIndex,
                textTheme,
                palette,
                anchorKey: segIndex == highlightedIndex
                    ? _highlightedKey
                    : null,
              ),
            );
          },
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack != null
            ? IconButton(
                onPressed: widget.onBack,
                tooltip: 'Voltar',
                icon: const Icon(Icons.arrow_back),
              )
            : null,
        title: Text(
          _isTimed
              ? 'Transcrição — ${widget.sourceTitle}'
              : 'Texto: ${widget.sourceTitle}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompactHeight =
                constraints.maxHeight < 520 ||
                MediaQuery.sizeOf(context).height < 520 ||
                MediaQuery.textScalerOf(context).scale(16) > 26;
            if (isCompactHeight && !hasSegments) {
              return SingleChildScrollView(
                key: const Key('transcript_compact_scroll'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[buildHeader(), compactStatusBody],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Flexible(
                  flex: isCompactHeight ? 2 : 0,
                  child: SingleChildScrollView(child: buildHeader()),
                ),
                Expanded(flex: 3, child: listBody),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildCompactToolbar(
    TextTheme textTheme,
    DestiladorThemeColors palette,
    String precision,
  ) {
    final isTimed = _isTimed;
    final originText =
        (widget.canonicalUrl != null && widget.canonicalUrl!.trim().isNotEmpty)
        ? widget.canonicalUrl!.trim()
        : (isTimed
              ? 'Fonte local (use o tempo abaixo para localizar na mídia original)'
              : 'Documento local importado');
    final effectiveKind =
        widget.sourceKind ?? _activeTranscript?.sourceKind ?? 'document';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(DestiladorTokens.space3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildSearchBar(),
                const SizedBox(height: DestiladorTokens.space2),
                Wrap(
                  spacing: DestiladorTokens.space2,
                  runSpacing: DestiladorTokens.space2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (!isTimed)
                      Container(
                        key: const Key('transcript-source-kind-badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSurface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: palette.action),
                        ),
                        child: Text(
                          formatSourceKindLabel(effectiveKind),
                          style: textTheme.labelMedium?.copyWith(
                            color: palette.action,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (isTimed && _mediaAvailable)
                      FilledButton.icon(
                        key: const Key('transcript-media-play-toggle'),
                        onPressed: _downloadingMedia
                            ? null
                            : _toggleMediaPlayback,
                        icon: _downloadingMedia
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.onAction,
                                ),
                              )
                            : Icon(
                                _isPlaying ? Icons.pause : Icons.play_arrow,
                                size: 18,
                              ),
                        label: Text(
                          _downloadingMedia
                              ? 'Carregando áudio…'
                              : (_isPlaying ? 'Pausar' : 'Reproduzir'),
                        ),
                      ),
                    if (isTimed) ...<Widget>[
                      OutlinedButton.icon(
                        key: const Key('transcript-skip-back-15s'),
                        onPressed: () => _skipByMs(-_kSkipStepMs),
                        icon: const Icon(Icons.replay_10, size: 18),
                        label: const Text('-15s'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('transcript-skip-forward-15s'),
                        onPressed: () => _skipByMs(_kSkipStepMs),
                        icon: const Icon(Icons.forward_10, size: 18),
                        label: const Text('+15s'),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: DestiladorTokens.minTouchTarget,
                        ),
                        child: FilterChip(
                          key: const Key('transcript-follow-playback-toggle'),
                          selected: _followPlayback,
                          avatar: Icon(
                            _followPlayback
                                ? Icons.my_location
                                : Icons.location_disabled,
                            size: 16,
                          ),
                          label: const Text('Seguir reprodução'),
                          onSelected: (_) => _toggleFollowPlayback(),
                        ),
                      ),
                    ],
                    OutlinedButton.icon(
                      key: const Key('transcript-details-toggle'),
                      onPressed: () {
                        setState(() => _detailsExpanded = !_detailsExpanded);
                      },
                      icon: Icon(
                        _detailsExpanded
                            ? Icons.expand_less
                            : Icons.tune_outlined,
                        size: 18,
                      ),
                      label: Text(
                        _detailsExpanded ? 'Ocultar detalhes' : 'Detalhes',
                      ),
                    ),
                    if (!isTimed && _activeTranscript != null)
                      Text(
                        '${_segments.length} ${_segments.length == 1 ? "trecho" : "trechos"} · ${formatTranscriptMethodLabel(_activeTranscript!.method)}',
                        style: textTheme.bodySmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                  ],
                ),
                if (_detailsExpanded) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space3),
                  Divider(height: 1, color: palette.border),
                  const SizedBox(height: DestiladorTokens.space3),
                  Column(
                    key: const Key('transcript-details-panel'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Wrap(
                        spacing: DestiladorTokens.space2,
                        runSpacing: DestiladorTokens.space1,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            isTimed
                                ? 'Origem e tempo manual'
                                : 'Origem do texto',
                            style: textTheme.titleMedium,
                          ),
                          if (isTimed)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: palette.action),
                              ),
                              child: Text(
                                precision,
                                style: textTheme.labelMedium?.copyWith(
                                  color: palette.action,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: DestiladorTokens.space1),
                      SelectableText(originText, style: textTheme.bodySmall),
                      if (_activeTranscript != null) ...<Widget>[
                        const SizedBox(height: DestiladorTokens.space1),
                        Text(
                          formatTranscriptMethodLabel(
                            _activeTranscript!.method,
                          ),
                          style: textTheme.bodySmall?.copyWith(
                            color: palette.textSecondary,
                          ),
                        ),
                      ],
                      if (isTimed) ...<Widget>[
                        const SizedBox(height: DestiladorTokens.space3),
                        TextField(
                          key: const Key('transcript-manual-seek-field'),
                          controller: _seekController,
                          focusNode: _seekFocusNode,
                          decoration: const InputDecoration(
                            labelText: 'Tempo manual (MM:SS)',
                            hintText: 'Ex.: 01:30',
                          ),
                          onSubmitted: (_) => _applyManualSeek(),
                        ),
                        const SizedBox(height: DestiladorTokens.space2),
                        OutlinedButton.icon(
                          key: const Key('transcript-seek-submit-button'),
                          onPressed: _applyManualSeek,
                          icon: const Icon(Icons.my_location, size: 18),
                          label: const Text('Ir para tempo'),
                        ),
                        if (_mediaAvailable) ...<Widget>[
                          const SizedBox(height: DestiladorTokens.space3),
                          Wrap(
                            key: const Key('transcript-media-controls'),
                            spacing: DestiladorTokens.space2,
                            runSpacing: DestiladorTokens.space2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              for (final speed in _kPlaybackSpeeds)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: DestiladorTokens.minTouchTarget,
                                  ),
                                  child: ChoiceChip(
                                    key: Key('transcript-speed-${speed}x'),
                                    label: Text('${speed}x'),
                                    selected:
                                        (_playbackRate - speed).abs() < 0.01,
                                    onSelected: (_) => _setPlaybackRate(speed),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ],
                  ),
                ],
                if (_highlightsLoadError != null) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space3),
                  InlineErrorBanner(
                    key: const Key('transcript_highlights_error_banner'),
                    message: _highlightsLoadError!,
                    onRetry: _loadHighlights,
                    retryButtonKey: const Key(
                      'transcript_highlights_retry_button',
                    ),
                  ),
                ],
                if (_highlightError != null) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space2),
                  Text(
                    _highlightError!,
                    style: textTheme.bodySmall?.copyWith(color: palette.danger),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_highlights.isNotEmpty) ...<Widget>[
          const SizedBox(height: DestiladorTokens.space2),
          SingleChildScrollView(
            key: const Key('transcript-highlights-strip'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(
                    right: DestiladorTokens.space2,
                  ),
                  child: Text(
                    'Destaques (${_highlights.length})',
                    style: textTheme.labelLarge?.copyWith(
                      color: palette.warning,
                    ),
                  ),
                ),
                for (final hl in _highlights)
                  Padding(
                    padding: const EdgeInsets.only(
                      right: DestiladorTokens.space2,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DestiladorTokens.minTouchTarget,
                        maxWidth: 240,
                      ),
                      child: ActionChip(
                        key: Key('highlight-chip-${hl.id}'),
                        avatar: Icon(
                          Icons.bookmark,
                          size: 16,
                          color: palette.warning,
                        ),
                        label: Text(
                          hl.note != null && hl.note!.isNotEmpty
                              ? '${_highlightLocationLabel(hl)} · ${hl.note}'
                              : _highlightLocationLabel(hl),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelMedium?.copyWith(
                            fontFeatures: DestiladorTokens.tabularFigures,
                          ),
                        ),
                        onPressed: () => _jumpToHighlight(hl),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSearchBar() {
    return TextField(
      key: const Key('transcript-search-field'),
      controller: _searchController,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        labelText: _isTimed ? 'Buscar na transcrição' : 'Buscar no texto',
        hintText: 'Digite uma palavra ou trecho…',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconButton(
              key: const Key('transcript-search-clear'),
              tooltip: 'Limpar busca',
              onPressed: () {
                _searchController.clear();
                _loadTranscript();
              },
              icon: const Icon(Icons.clear),
            ),
            IconButton(
              key: const Key('transcript-search-submit'),
              tooltip: 'Filtrar trechos',
              onPressed: () => _loadTranscript(query: _searchController.text),
              icon: const Icon(Icons.arrow_forward),
            ),
          ],
        ),
      ),
      onSubmitted: (value) => _loadTranscript(query: value),
    );
  }

  Widget _buildErrorCard(TextTheme textTheme, DestiladorThemeColors palette) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          children: <Widget>[
            Text(
              _error ??
                  (_isTimed
                      ? 'Erro ao carregar transcrição.'
                      : 'Erro ao carregar texto.'),
              style: textTheme.bodyMedium?.copyWith(color: palette.danger),
            ),
            const SizedBox(height: DestiladorTokens.space3),
            OutlinedButton.icon(
              onPressed: () => _loadTranscript(query: _searchController.text),
              icon: const Icon(Icons.refresh),
              label: const Text('Tentar novamente'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSegmentRow(
    SegmentItem segment,
    int segmentIndex,
    TextTheme textTheme,
    DestiladorThemeColors palette, {
    Key? anchorKey,
  }) {
    final highlighted = _isHighlighted(segment);
    final savedHighlight = _highlightForSegment(segment.id);
    final isSaved = savedHighlight != null;
    final isBusy = _busySegmentIds.contains(segment.id);
    final locationLabel = _segmentLocationLabel(segment);

    final Color bgColor;
    final Color borderColor;
    final double borderWidth;
    if (highlighted) {
      bgColor = palette.selectedSurface;
      borderColor = palette.action;
      borderWidth = 1.5;
    } else if (isSaved) {
      bgColor = palette.selectedSurface;
      borderColor = palette.warning;
      borderWidth = 1.5;
    } else {
      bgColor = palette.surface;
      borderColor = palette.border;
      borderWidth = 1;
    }

    return Semantics(
      key: anchorKey,
      selected: highlighted || isSaved,
      label: _isTimed
          ? '${highlighted ? "Segmento ativo. " : ""}${isSaved ? "Destaque salvo. " : ""}Intervalo $locationLabel: ${segment.text}'
          : '${highlighted ? "Trecho ativo. " : ""}${isSaved ? "Destaque salvo. " : ""}$locationLabel: ${segment.text}',
      child: Container(
        key: ValueKey<String>('segment-${segment.id}'),
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(color: borderColor, width: borderWidth),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: DestiladorTokens.space2,
              runSpacing: DestiladorTokens.space1,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  locationLabel,
                  style: textTheme.labelLarge?.copyWith(
                    color: highlighted
                        ? palette.action
                        : (isSaved ? palette.warning : palette.textSecondary),
                    fontFeatures: DestiladorTokens.tabularFigures,
                  ),
                ),
                if (highlighted)
                  Text(
                    'ATIVO',
                    style: textTheme.labelMedium?.copyWith(
                      color: palette.action,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (isSaved)
                  Text(
                    'DESTAQUE',
                    style: textTheme.labelMedium?.copyWith(
                      color: palette.warning,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                IconButton(
                  key: Key('highlight-toggle-${segment.id}'),
                  tooltip: isSaved ? 'Remover destaque' : 'Destacar trecho',
                  onPressed: isBusy
                      ? null
                      : () {
                          if (isSaved) {
                            _deleteHighlight(savedHighlight);
                          } else {
                            _saveHighlight(segment);
                          }
                        },
                  icon: Icon(
                    isSaved ? Icons.bookmark : Icons.bookmark_border,
                    color: isSaved ? palette.warning : palette.textSecondary,
                  ),
                ),
                if (!isSaved)
                  IconButton(
                    key: Key('highlight-note-${segment.id}'),
                    tooltip: 'Destacar com nota',
                    onPressed: isBusy
                        ? null
                        : () => _openHighlightNoteDialog(
                            segment,
                            segmentIndex: segmentIndex,
                          ),
                    icon: Icon(
                      Icons.note_add_outlined,
                      color: palette.textSecondary,
                    ),
                  )
                else
                  IconButton(
                    key: Key('highlight-edit-note-${segment.id}'),
                    tooltip: 'Editar nota',
                    onPressed: isBusy
                        ? null
                        : () => _openHighlightNoteDialog(
                            segment,
                            existingHighlight: savedHighlight,
                            segmentIndex: segmentIndex,
                          ),
                    icon: Icon(
                      Icons.edit_note_outlined,
                      color: palette.warning,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              segment.speaker != null && segment.speaker!.isNotEmpty
                  ? '${segment.speaker}: ${segment.text}'
                  : segment.text,
              style: textTheme.bodyMedium?.copyWith(color: palette.text),
            ),
            if (isSaved &&
                savedHighlight.note != null &&
                savedHighlight.note!.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                'Nota: ${savedHighlight.note}',
                style: textTheme.bodySmall?.copyWith(color: palette.warning),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HighlightNoteDialog extends StatefulWidget {
  const _HighlightNoteDialog({
    required this.segment,
    required this.locationLabel,
    this.initialNote,
    this.isEditing = false,
  });

  final SegmentItem segment;
  final String locationLabel;
  final String? initialNote;
  final bool isEditing;

  @override
  State<_HighlightNoteDialog> createState() => _HighlightNoteDialogState();
}

class _HighlightNoteDialogState extends State<_HighlightNoteDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialNote ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.isEditing
            ? 'Editar nota ${widget.locationLabel}'
            : 'Destacar ${widget.locationLabel}',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            widget.segment.text,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: DestiladorTokens.space3),
          TextField(
            key: const Key('highlight-note-input'),
            controller: _controller,
            minLines: 1,
            maxLines: 3,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Nota pessoal (opcional)',
              hintText: 'Ex.: comando útil para o deploy…',
            ),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('highlight-note-save'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.isEditing ? 'Salvar nota' : 'Salvar destaque'),
        ),
      ],
    );
  }
}
