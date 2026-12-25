import 'package:flutter/material.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';

/// Converte string `MM:SS` ou `HH:MM:SS` para milissegundos; retorna `null` se inválida.
int? _parseManualTimestampMs(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return null;
  final parts = cleaned.split(':');
  if (parts.length == 2) {
    final minutes = int.tryParse(parts[0]);
    final seconds = int.tryParse(parts[1]);
    if (minutes == null || seconds == null || minutes < 0 || seconds < 0 || seconds >= 60) {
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

/// Tela 06 — Transcrição pesquisável com intervalos tabulares, destaque do
/// segmento ativo, precisão declarada e tempo manual para seek (sem player falso).
class TranscriptScreen extends StatefulWidget {
  const TranscriptScreen({
    super.key,
    required this.readingApi,
    required this.sourceId,
    required this.sourceTitle,
    this.highlightSegmentId,
    this.highlightStartMs,
    this.highlightEndMs,
    this.canonicalUrl,
    this.onBack,
  });

  final DestiladorReadingApi readingApi;
  final String sourceId;
  final String sourceTitle;
  final String? highlightSegmentId;
  final int? highlightStartMs;
  final int? highlightEndMs;
  final String? canonicalUrl;
  final VoidCallback? onBack;

  @override
  State<TranscriptScreen> createState() => _TranscriptScreenState();
}

class _TranscriptScreenState extends State<TranscriptScreen> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _seekController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _highlightedKey = GlobalKey();
  final Key _centerKey = const ValueKey<String>('transcript_center_sliver');

  bool _loading = true;
  String? _error;
  TranscriptInfo? _activeTranscript;
  List<SegmentItem> _segments = const <SegmentItem>[];
  String? _activeHighlightSegmentId;
  int? _activeStartMs;
  int? _activeEndMs;
  String? _seekMessage;
  int _scrollEpoch = 0;

  @override
  void initState() {
    super.initState();
    _activeHighlightSegmentId = widget.highlightSegmentId;
    _activeStartMs = widget.highlightStartMs;
    _activeEndMs = widget.highlightEndMs;
    if (_activeStartMs != null) {
      _seekController.text = formatDurationMs(_activeStartMs);
    }
    _loadTranscript();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _seekController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadTranscript({String? query}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final transcripts =
          await widget.readingApi.listTranscripts(widget.sourceId);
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
      final effectiveQuery =
          (trimmedQuery != null && trimmedQuery.isNotEmpty) ? trimmedQuery : null;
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
        _loading = false;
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

  void _applyManualSeek() {
    final targetMs = _parseManualTimestampMs(_seekController.text);
    if (targetMs == null) {
      setState(() {
        _seekMessage = 'Informe um tempo válido no formato MM:SS ou HH:MM:SS.';
      });
      return;
    }
    SegmentItem? match;
    for (final seg in _segments) {
      if (seg.startMs <= targetMs && seg.endMs >= targetMs) {
        match = seg;
        break;
      }
    }
    setState(() {
      _activeHighlightSegmentId = match?.id;
      _activeStartMs = targetMs;
      _activeEndMs = match?.endMs ?? targetMs;
      _seekMessage = match != null
          ? 'Tempo ${formatDurationMs(targetMs)} localizado em ${match.formattedRange}.'
          : 'Nenhum segmento carregado cobre ${formatDurationMs(targetMs)}.';
      if (match != null) {
        _scrollEpoch += 1;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final precision = _deriveDeclaredPrecision(_activeTranscript);
    final highlightedIndex = _findHighlightedIndex();
    final hasSegments = !_loading && _error == null && _segments.isNotEmpty;

    Widget buildHeader() {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          DestiladorTokens.space4,
          DestiladorTokens.space3,
          DestiladorTokens.space4,
          DestiladorTokens.space2,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _buildOriginAndSeekBar(textTheme, precision),
            const SizedBox(height: DestiladorTokens.space3),
            _buildSearchBar(),
          ],
        ),
      );
    }

    Widget listBody;
    if (_loading) {
      listBody = const Center(
        child: Padding(
          padding: EdgeInsets.all(DestiladorTokens.space6),
          child: CircularProgressIndicator(),
        ),
      );
    } else if (_error != null) {
      listBody = SingleChildScrollView(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: _buildErrorCard(textTheme),
      );
    } else if (_segments.isEmpty) {
      listBody = SingleChildScrollView(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(DestiladorTokens.space4),
            child: Text(
              'Nenhum segmento encontrado para esta transcrição.',
              style: textTheme.bodyMedium?.copyWith(
                color: DestiladorColors.textSecondary,
              ),
            ),
          ),
        ),
      );
    } else if (highlightedIndex != null && highlightedIndex > 0) {
      // CustomScrollView ancorado no segmento destacado: garante posicionamento
      // exato no 1o frame independente de fonte, largura, escala ou altura.
      listBody = CustomScrollView(
        key: ValueKey<String>(
          'csv-${_activeTranscript?.id}-$highlightedIndex-$_scrollEpoch',
        ),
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
              delegate: SliverChildBuilderDelegate(
                (context, revIndex) {
                  final segIndex = highlightedIndex - 1 - revIndex;
                  final segment = _segments[segIndex];
                  return Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    child: _buildSegmentRow(segment, textTheme),
                  );
                },
                childCount: highlightedIndex,
              ),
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
              delegate: SliverChildBuilderDelegate(
                (context, offset) {
                  final segIndex = highlightedIndex + offset;
                  final segment = _segments[segIndex];
                  return Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    child: _buildSegmentRow(
                      segment,
                      textTheme,
                      anchorKey: offset == 0 ? _highlightedKey : null,
                    ),
                  );
                },
                childCount: _segments.length - highlightedIndex,
              ),
            ),
          ),
        ],
      );
    } else {
      listBody = ListView.builder(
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
              textTheme,
              anchorKey: segIndex == highlightedIndex ? _highlightedKey : null,
            ),
          );
        },
      );
    }

    final isCompactHeight = MediaQuery.sizeOf(context).height < 520 ||
        MediaQuery.textScalerOf(context).scale(16) > 26;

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
          'Transcrição — ${widget.sourceTitle}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: isCompactHeight && !hasSegments
            ? SingleChildScrollView(child: buildHeader())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Flexible(
                    flex: isCompactHeight ? 2 : 0,
                    child: SingleChildScrollView(child: buildHeader()),
                  ),
                  Expanded(flex: 3, child: listBody),
                ],
              ),
      ),
    );
  }

  Widget _buildOriginAndSeekBar(TextTheme textTheme, String precision) {
    final originText = (widget.canonicalUrl != null &&
            widget.canonicalUrl!.trim().isNotEmpty)
        ? widget.canonicalUrl!.trim()
        : 'Fonte local (use o tempo abaixo para localizar na mídia original)';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: DestiladorTokens.space2,
              runSpacing: DestiladorTokens.space1,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text('Origem e tempo manual', style: textTheme.titleMedium),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: DestiladorColors.action),
                  ),
                  child: Text(
                    precision,
                    style: textTheme.labelMedium?.copyWith(
                      color: DestiladorColors.action,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: DestiladorTokens.space1),
            SelectableText(
              originText,
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: DestiladorTokens.space3),
            TextField(
              controller: _seekController,
              decoration: const InputDecoration(
                labelText: 'Tempo manual (MM:SS)',
                hintText: 'Ex.: 01:30',
              ),
              onSubmitted: (_) => _applyManualSeek(),
            ),
            const SizedBox(height: DestiladorTokens.space2),
            OutlinedButton.icon(
              onPressed: _applyManualSeek,
              icon: const Icon(Icons.my_location, size: 18),
              label: const Text('Ir para tempo'),
            ),
            if (_seekMessage != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space2),
              Text(_seekMessage!, style: textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          controller: _searchController,
          decoration: InputDecoration(
            labelText: 'Buscar na transcrição',
            hintText: 'Digite uma palavra ou trecho…',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              tooltip: 'Limpar busca',
              onPressed: () {
                _searchController.clear();
                _loadTranscript();
              },
              icon: const Icon(Icons.clear),
            ),
          ),
          onSubmitted: (value) => _loadTranscript(query: value),
        ),
        const SizedBox(height: DestiladorTokens.space2),
        FilledButton.icon(
          onPressed: () => _loadTranscript(query: _searchController.text),
          icon: const Icon(Icons.search, size: 18),
          label: const Text('Filtrar trechos'),
        ),
      ],
    );
  }

  Widget _buildErrorCard(TextTheme textTheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          children: <Widget>[
            Text(
              _error ?? 'Erro ao carregar transcrição.',
              style: textTheme.bodyMedium?.copyWith(
                color: DestiladorColors.danger,
              ),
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
    TextTheme textTheme, {
    Key? anchorKey,
  }) {
    final highlighted = _isHighlighted(segment);
    return Semantics(
      key: anchorKey,
      selected: highlighted,
      label:
          '${highlighted ? "Segmento ativo. " : ""}Intervalo ${segment.formattedRange}: ${segment.text}',
      child: Container(
        key: ValueKey<String>('segment-${segment.id}'),
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: highlighted
              ? const Color(0xFF284231)
              : DestiladorColors.surface,
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(
            color: highlighted
                ? DestiladorColors.action
                : DestiladorColors.border,
            width: highlighted ? 1.5 : 1,
          ),
        ),
        child: Wrap(
          spacing: DestiladorTokens.space3,
          runSpacing: DestiladorTokens.space1,
          crossAxisAlignment: WrapCrossAlignment.start,
          children: <Widget>[
            Text(
              segment.formattedRange,
              style: textTheme.labelLarge?.copyWith(
                color: highlighted
                    ? DestiladorColors.action
                    : DestiladorColors.textSecondary,
                fontFeatures: DestiladorTokens.tabularFigures,
              ),
            ),
            if (highlighted)
              Text(
                'ATIVO',
                style: textTheme.labelMedium?.copyWith(
                  color: DestiladorColors.action,
                  fontWeight: FontWeight.w700,
                ),
              ),
            SizedBox(
              width: double.infinity,
              child: Text(
                segment.speaker != null && segment.speaker!.isNotEmpty
                    ? '${segment.speaker}: ${segment.text}'
                    : segment.text,
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
