import 'package:flutter/material.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';

/// Rótulo legível em português para o tipo de suporte do insight.
String _supportKindLabel(String raw) {
  switch (raw.toLowerCase()) {
    case 'direct':
      return 'Direta';
    case 'synthesis':
      return 'Síntese';
    case 'inference':
      return 'Inferência';
    default:
      return raw.isEmpty ? 'Direta' : raw;
  }
}

Color _supportKindColor(String raw) {
  switch (raw.toLowerCase()) {
    case 'direct':
      return DestiladorColors.action;
    case 'synthesis':
      return DestiladorColors.warning;
    case 'inference':
      return DestiladorColors.textSecondary;
    default:
      return DestiladorColors.textSecondary;
  }
}

/// Tela 05 — Resultado com abas por lente, filtro de suporte, mapa de relevância
/// acessível, evidências clicáveis e notas pessoais separadas da prova original.
class ResultScreen extends StatefulWidget {
  const ResultScreen({
    super.key,
    required this.readingApi,
    required this.sourceId,
    required this.sourceTitle,
    this.initialLensKey,
    this.onLensChanged,
    required this.onOpenEvidence,
    this.onOpenTranscript,
    this.onOpenExport,
    this.onChooseLenses,
    this.onBack,
  });

  final DestiladorReadingApi readingApi;
  final String sourceId;
  final String sourceTitle;
  final String? initialLensKey;
  final void Function(String? lensKey)? onLensChanged;
  final void Function(
    String sourceId,
    String? segmentId,
    int startMs,
    int endMs,
  )
  onOpenEvidence;
  final VoidCallback? onOpenTranscript;
  final VoidCallback? onOpenExport;
  final VoidCallback? onChooseLenses;
  final VoidCallback? onBack;

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  final TextEditingController _noteController = TextEditingController();

  bool _loading = true;
  String? _error;
  SourceInsightsResponse? _response;
  List<NoteItem> _notes = const <NoteItem>[];
  List<HighlightItem> _highlights = const <HighlightItem>[];
  bool _savingNote = false;
  String? _noteError;
  String? _selectedLensKey;
  String? _selectedSupportKind;

  @override
  void initState() {
    super.initState();
    _selectedLensKey = widget.initialLensKey;
    _loadData();
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<Object>(<Future<Object>>[
        widget.readingApi.getSourceInsights(widget.sourceId),
        widget.readingApi.listNotes(widget.sourceId),
        widget.readingApi
            .listHighlights(widget.sourceId)
            .catchError((_) => const <HighlightItem>[]),
      ]);
      if (!mounted) return;
      final insightsRes = results[0] as SourceInsightsResponse;
      final notes = results[1] as List<NoteItem>;
      final highlights = results[2] as List<HighlightItem>;
      setState(() {
        _response = insightsRes;
        _notes = notes;
        _highlights = highlights;
        _loading = false;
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
        _error = 'Não foi possível carregar os resultados: $e';
        _loading = false;
      });
    }
  }

  List<String> get _availableLensKeys {
    final items = _response?.items ?? const <InsightItem>[];
    final seen = <String>{};
    final keys = <String>[];
    for (final item in items) {
      final key = item.lensKey.trim();
      if (key.isNotEmpty && seen.add(key)) {
        keys.add(key);
      }
    }
    return keys;
  }

  List<InsightItem> get _filteredInsights {
    final items = _response?.items ?? const <InsightItem>[];
    return items
        .where((item) {
          if (_selectedLensKey != null &&
              _selectedLensKey!.isNotEmpty &&
              item.lensKey != _selectedLensKey) {
            return false;
          }
          if (_selectedSupportKind != null &&
              _selectedSupportKind!.isNotEmpty &&
              item.supportKind.toLowerCase() != _selectedSupportKind) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  Future<void> _createNote() async {
    final text = _noteController.text.trim();
    if (text.isEmpty || _savingNote) return;
    setState(() {
      _savingNote = true;
      _noteError = null;
    });
    try {
      final created = await widget.readingApi.createNote(
        widget.sourceId,
        note: text,
      );
      if (!mounted) return;
      setState(() {
        _notes = <NoteItem>[..._notes, created];
        _noteController.clear();
        _savingNote = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = e.message;
        _savingNote = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = 'Erro ao salvar nota: $e';
        _savingNote = false;
      });
    }
  }

  Future<void> _deleteNote(String noteId) async {
    try {
      await widget.readingApi.deleteNote(noteId);
      if (!mounted) return;
      setState(() {
        _notes = _notes.where((n) => n.id != noteId).toList(growable: false);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _noteError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _noteError = 'Erro ao remover nota: $e');
    }
  }

  Future<void> _deleteHighlight(String highlightId) async {
    try {
      await widget.readingApi.deleteHighlight(highlightId);
      if (!mounted) return;
      setState(() {
        _highlights = _highlights
            .where((h) => h.id != highlightId)
            .toList(growable: false);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _noteError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _noteError = 'Erro ao remover destaque: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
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
          widget.sourceTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? _buildErrorState(textTheme)
            : RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  padding: const EdgeInsets.all(DestiladorTokens.space4),
                  children: <Widget>[
                    _buildQuickActions(),
                    const SizedBox(height: DestiladorTokens.space4),
                    _buildRelevanceMapSection(textTheme),
                    const SizedBox(height: DestiladorTokens.space4),
                    _buildFiltersSection(textTheme),
                    const SizedBox(height: DestiladorTokens.space4),
                    _buildInsightsSection(textTheme),
                    const SizedBox(height: DestiladorTokens.space6),
                    _buildNotesSection(textTheme),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildErrorState(TextTheme textTheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              _error ?? 'Erro ao carregar resultados.',
              style: textTheme.bodyLarge?.copyWith(
                color: DestiladorColors.danger,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: DestiladorTokens.space4),
            OutlinedButton.icon(
              onPressed: _loadData,
              icon: const Icon(Icons.refresh),
              label: const Text('Tentar novamente'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickActions() {
    return Wrap(
      spacing: DestiladorTokens.space2,
      runSpacing: DestiladorTokens.space2,
      children: <Widget>[
        if (widget.onOpenTranscript != null)
          OutlinedButton.icon(
            onPressed: widget.onOpenTranscript,
            icon: const Icon(Icons.subtitles_outlined, size: 18),
            label: const Text('Transcrição'),
          ),
        if (widget.onOpenExport != null)
          OutlinedButton.icon(
            onPressed: widget.onOpenExport,
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('Exportar'),
          ),
        if (widget.onChooseLenses != null)
          OutlinedButton.icon(
            onPressed: widget.onChooseLenses,
            icon: const Icon(Icons.tune, size: 18),
            label: const Text('Lentes'),
          ),
      ],
    );
  }

  Widget _buildRelevanceMapSection(TextTheme textTheme) {
    final buckets = _response?.relevanceMap ?? const <RelevanceBucket>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Mapa de relevância', style: textTheme.titleMedium),
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              buckets.isEmpty
                  ? 'Nenhuma janela com evidência validada ainda.'
                  : '${buckets.length} janela(s) derivada(s) exclusivamente de evidências válidas. Toque em uma barra para abrir a transcrição.',
              style: textTheme.bodySmall,
            ),
            if (buckets.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              for (final bucket in buckets) ...<Widget>[
                Semantics(
                  button: true,
                  label:
                      'Janela ${bucket.formattedRange}: ${bucket.insightCount} insight(s), pontuação ${bucket.score.toStringAsFixed(0)}. Abrir na transcrição.',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    onTap: () => widget.onOpenEvidence(
                      widget.sourceId,
                      null,
                      bucket.windowStartMs,
                      bucket.windowEndMs,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DestiladorTokens.minTouchTarget,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: DestiladorTokens.space2,
                          horizontal: DestiladorTokens.space1,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Wrap(
                              spacing: DestiladorTokens.space2,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Text(
                                  bucket.formattedRange,
                                  style: textTheme.labelLarge?.copyWith(
                                    fontFeatures:
                                        DestiladorTokens.tabularFigures,
                                  ),
                                ),
                                Text(
                                  '${bucket.insightCount} insight(s)',
                                  style: textTheme.bodySmall,
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: bucket.normalizedScore
                                    .clamp(0.08, 1.0)
                                    .toDouble(),
                                minHeight: 10,
                                backgroundColor: DestiladorColors.bg,
                                valueColor: const AlwaysStoppedAnimation<Color>(
                                  DestiladorColors.action,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersSection(TextTheme textTheme) {
    final lensKeys = _availableLensKeys;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('Filtrar por lente', style: textTheme.labelMedium),
        const SizedBox(height: DestiladorTokens.space2),
        Wrap(
          spacing: DestiladorTokens.space2,
          runSpacing: DestiladorTokens.space2,
          children: <Widget>[
            _buildMinTouchFilterChip(
              label: 'Todas',
              selected: _selectedLensKey == null || _selectedLensKey!.isEmpty,
              onSelected: (_) {
                setState(() => _selectedLensKey = null);
                widget.onLensChanged?.call(null);
              },
            ),
            for (final key in lensKeys)
              _buildMinTouchFilterChip(
                label: formatLensKeyLabel(key),
                selected: _selectedLensKey == key,
                onSelected: (_) {
                  setState(() => _selectedLensKey = key);
                  widget.onLensChanged?.call(key);
                },
              ),
          ],
        ),
        const SizedBox(height: DestiladorTokens.space3),
        Text('Filtrar por tipo de suporte', style: textTheme.labelMedium),
        const SizedBox(height: DestiladorTokens.space2),
        Wrap(
          spacing: DestiladorTokens.space2,
          runSpacing: DestiladorTokens.space2,
          children: <Widget>[
            _buildMinTouchFilterChip(
              label: 'Todos',
              selected: _selectedSupportKind == null,
              onSelected: (_) => setState(() => _selectedSupportKind = null),
            ),
            for (final kind in const <String>[
              'direct',
              'synthesis',
              'inference',
            ])
              _buildMinTouchFilterChip(
                label: _supportKindLabel(kind),
                selected: _selectedSupportKind == kind,
                onSelected: (_) => setState(() => _selectedSupportKind = kind),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildMinTouchFilterChip({
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: DestiladorTokens.minTouchTarget,
        minWidth: DestiladorTokens.minTouchTarget,
      ),
      child: Center(
        widthFactor: 1.0,
        child: FilterChip(
          label: Text(label),
          selected: selected,
          onSelected: onSelected,
        ),
      ),
    );
  }

  Widget _buildInsightsSection(TextTheme textTheme) {
    final insights = _filteredInsights;
    if (insights.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          child: Text(
            'Nenhum insight corresponde aos filtros selecionados.',
            style: textTheme.bodyMedium?.copyWith(
              color: DestiladorColors.textSecondary,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text('Insights (${insights.length})', style: textTheme.titleLarge),
        const SizedBox(height: DestiladorTokens.space3),
        for (final insight in insights) ...<Widget>[
          _buildInsightCard(insight, textTheme),
          const SizedBox(height: DestiladorTokens.space3),
        ],
      ],
    );
  }

  Widget _buildInsightCard(InsightItem insight, TextTheme textTheme) {
    final supportColor = _supportKindColor(insight.supportKind);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: DestiladorTokens.space2,
              runSpacing: DestiladorTokens.space1,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: supportColor),
                  ),
                  child: Text(
                    _supportKindLabel(insight.supportKind),
                    style: textTheme.labelMedium?.copyWith(
                      color: supportColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: DestiladorColors.border),
                  ),
                  child: Text(
                    'Relevância ${insight.relevance}/3',
                    style: textTheme.labelMedium,
                  ),
                ),
                if (insight.lensKey.isNotEmpty)
                  Text(insight.lensKey, style: textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: DestiladorTokens.space2),
            Text(insight.title, style: textTheme.titleMedium),
            const SizedBox(height: DestiladorTokens.space1),
            Text(insight.claim, style: textTheme.bodyMedium),
            if (insight.evidence.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              Text('Evidências', style: textTheme.labelMedium),
              const SizedBox(height: DestiladorTokens.space2),
              for (final ev in insight.evidence) ...<Widget>[
                Semantics(
                  button: true,
                  label: 'Evidência ${ev.formattedRange}: ${ev.quote}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    onTap: () => widget.onOpenEvidence(
                      ev.sourceId.isNotEmpty ? ev.sourceId : widget.sourceId,
                      ev.segmentId.isNotEmpty ? ev.segmentId : null,
                      ev.startMs,
                      ev.endMs,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DestiladorTokens.minTouchTarget,
                      ),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(DestiladorTokens.space3),
                        decoration: BoxDecoration(
                          color: DestiladorColors.bg,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(color: DestiladorColors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Wrap(
                              spacing: DestiladorTokens.space2,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Text(
                                  ev.formattedRange,
                                  style: textTheme.labelLarge?.copyWith(
                                    color: DestiladorColors.action,
                                    fontFeatures:
                                        DestiladorTokens.tabularFigures,
                                  ),
                                ),
                                Text(
                                  ev.timestampPrecision,
                                  style: textTheme.bodySmall,
                                ),
                              ],
                            ),
                            if (ev.quote.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                ev.quote,
                                style: textTheme.bodySmall?.copyWith(
                                  color: DestiladorColors.text,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space2),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNotesSection(TextTheme textTheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Nota pessoal (separada)', style: textTheme.titleMedium),
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              'Notas pessoais são armazenadas à parte e nunca alteram a prova original nem as citações.',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: DestiladorTokens.space3),
            TextField(
              controller: _noteController,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Adicionar nota pessoal',
                hintText: 'Anote suas observações sem editar a prova…',
              ),
            ),
            if (_noteError != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                _noteError!,
                style: textTheme.bodySmall?.copyWith(
                  color: DestiladorColors.danger,
                ),
              ),
            ],
            const SizedBox(height: DestiladorTokens.space3),
            FilledButton.icon(
              onPressed: _savingNote ? null : _createNote,
              icon: _savingNote
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.note_add_outlined, size: 18),
              label: const Text('Salvar nota'),
            ),
            if (_notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space4),
              for (final note in _notes) ...<Widget>[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: DestiladorColors.bg,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: DestiladorColors.border),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(note.note, style: textTheme.bodyMedium),
                      ),
                      IconButton(
                        onPressed: () => _deleteNote(note.id),
                        tooltip: 'Excluir nota',
                        icon: const Icon(
                          Icons.delete_outline,
                          color: DestiladorColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space2),
              ],
            ],
            if (_highlights.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space4),
              Text(
                'Destaques salvos (${_highlights.length})',
                style: textTheme.titleSmall?.copyWith(
                  color: DestiladorColors.warning,
                ),
              ),
              const SizedBox(height: DestiladorTokens.space2),
              for (final hl in _highlights) ...<Widget>[
                Container(
                  key: Key('result-highlight-${hl.id}'),
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: DestiladorColors.bg,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: DestiladorColors.border),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Semantics(
                          button: true,
                          label:
                              'Abrir destaque em ${hl.formattedRange}: ${hl.quote}',
                          child: InkWell(
                            key: Key('result-highlight-jump-${hl.id}'),
                            onTap: () => widget.onOpenEvidence(
                              widget.sourceId,
                              hl.segmentId,
                              hl.startMs,
                              hl.endMs,
                            ),
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: DestiladorTokens.minTouchTarget,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(
                                  DestiladorTokens.space3,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Wrap(
                                      spacing: DestiladorTokens.space2,
                                      runSpacing: 2,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: <Widget>[
                                        Text(
                                          hl.formattedRange,
                                          style: textTheme.labelLarge?.copyWith(
                                            color: DestiladorColors.warning,
                                            fontFeatures:
                                                DestiladorTokens.tabularFigures,
                                          ),
                                        ),
                                        Text(
                                          'Destaque manual',
                                          style: textTheme.bodySmall,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      hl.quote,
                                      style: textTheme.bodySmall?.copyWith(
                                        color: DestiladorColors.text,
                                      ),
                                    ),
                                    if (hl.note != null &&
                                        hl.note!.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 4),
                                      Text(
                                        hl.note!,
                                        style: textTheme.bodySmall?.copyWith(
                                          color: DestiladorColors.warning,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => _deleteHighlight(hl.id),
                        tooltip: 'Excluir destaque',
                        icon: const Icon(
                          Icons.delete_outline,
                          color: DestiladorColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space2),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
