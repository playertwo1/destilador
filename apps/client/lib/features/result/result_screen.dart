import 'package:flutter/material.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';
import '../../shared/actionable_empty_state.dart';
import '../../shared/destructive_confirm_dialog.dart';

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

Color _supportKindColor(String raw, DestiladorThemeColors palette) {
  switch (raw.toLowerCase()) {
    case 'direct':
      return palette.action;
    case 'synthesis':
      return palette.warning;
    case 'inference':
      return palette.textSecondary;
    default:
      return palette.textSecondary;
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
    this.sourceKind,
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
  final String? sourceKind;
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
  final Set<String> _deletingNoteIds = <String>{};
  final Set<String> _deletingHighlightIds = <String>{};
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

  bool get _isTimed {
    final res = _response;
    if (res?.isTimed != null) return res!.isTimed!;
    if (res?.sourceKind != null && res!.sourceKind!.trim().isNotEmpty) {
      return isTimedSourceKind(res.sourceKind);
    }
    if (widget.sourceKind != null && widget.sourceKind!.trim().isNotEmpty) {
      return isTimedSourceKind(widget.sourceKind);
    }
    return true;
  }

  String _evidenceLocationLabel(EvidenceItem ev) {
    if (_isTimed) return ev.formattedRange;
    if (ev.segmentOrdinal != null) {
      return formatSegmentOrdinalLabel(ev.segmentOrdinal!);
    }
    if (ev.formattedRange.startsWith('Trecho')) {
      return ev.formattedRange;
    }
    return 'Trecho';
  }

  String _highlightLocationLabel(HighlightItem hl) {
    if (_isTimed) return hl.formattedRange;
    if (hl.formattedRange.startsWith('Trecho')) {
      return hl.formattedRange;
    }
    return 'Trecho destacado';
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

  Future<void> _deleteNote(NoteItem note) async {
    if (_deletingNoteIds.contains(note.id)) return;
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir nota pessoal?',
      message:
          'Esta ação remove permanentemente a nota pessoal selecionada. '
          'A prova original não será alterada.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted || _deletingNoteIds.contains(note.id)) return;
    setState(() {
      _deletingNoteIds.add(note.id);
      _noteError = null;
    });
    try {
      await widget.readingApi.deleteNote(note.id);
      if (!mounted) return;
      setState(() {
        _notes = _notes.where((n) => n.id != note.id).toList(growable: false);
        _deletingNoteIds.remove(note.id);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = e.message;
        _deletingNoteIds.remove(note.id);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = 'Erro ao remover nota: $e';
        _deletingNoteIds.remove(note.id);
      });
    }
  }

  Future<void> _deleteHighlight(HighlightItem highlight) async {
    if (_deletingHighlightIds.contains(highlight.id)) return;
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir destaque salvo?',
      itemLabel: highlight.formattedRange,
      message:
          'Esta ação remove permanentemente o destaque e qualquer nota '
          'vinculada a ele. A transcrição original não será alterada.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed ||
        !mounted ||
        _deletingHighlightIds.contains(highlight.id)) {
      return;
    }
    setState(() {
      _deletingHighlightIds.add(highlight.id);
      _noteError = null;
    });
    try {
      await widget.readingApi.deleteHighlight(highlight.id);
      if (!mounted) return;
      setState(() {
        _highlights = _highlights
            .where((h) => h.id != highlight.id)
            .toList(growable: false);
        _deletingHighlightIds.remove(highlight.id);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = e.message;
        _deletingHighlightIds.remove(highlight.id);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _noteError = 'Erro ao remover destaque: $e';
        _deletingHighlightIds.remove(highlight.id);
      });
    }
  }

  bool get _hasActiveInsightFilters =>
      (_selectedLensKey != null && _selectedLensKey!.isNotEmpty) ||
      _selectedSupportKind != null;

  void _clearInsightFilters() {
    setState(() {
      _selectedLensKey = null;
      _selectedSupportKind = null;
    });
    widget.onLensChanged?.call(null);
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
    final palette = DestiladorThemeColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.space6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              _error ?? 'Erro ao carregar resultados.',
              style: textTheme.bodyLarge?.copyWith(color: palette.danger),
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
    final isTimed = _isTimed;
    return Wrap(
      spacing: DestiladorTokens.space2,
      runSpacing: DestiladorTokens.space2,
      children: <Widget>[
        if (widget.onOpenTranscript != null)
          OutlinedButton.icon(
            onPressed: widget.onOpenTranscript,
            icon: Icon(
              isTimed ? Icons.subtitles_outlined : Icons.article_outlined,
              size: 18,
            ),
            label: Text(isTimed ? 'Transcrição' : 'Texto original'),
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
    final isTimed = _isTimed;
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
                  ? (isTimed
                        ? 'Nenhuma janela com evidência validada ainda.'
                        : 'Nenhum trecho com evidência validada ainda.')
                  : (isTimed
                        ? '${buckets.length} janela(s) derivada(s) exclusivamente de evidências válidas. Toque em uma barra para abrir a transcrição.'
                        : '${buckets.length} faixa(s) de trechos derivada(s) exclusivamente de evidências válidas. Toque em uma barra para abrir o texto original.'),
              style: textTheme.bodySmall,
            ),
            if (buckets.isNotEmpty) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              for (final bucket in buckets) ...<Widget>[
                Semantics(
                  button: true,
                  label: isTimed
                      ? 'Janela ${bucket.formattedRange}: ${bucket.insightCount} insight(s), pontuação ${bucket.score.toStringAsFixed(0)}. Abrir na transcrição.'
                      : '${bucket.formattedRange}: ${bucket.insightCount} insight(s), pontuação ${bucket.score.toStringAsFixed(0)}. Abrir no texto original.',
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
                                backgroundColor: DestiladorThemeColors.of(
                                  context,
                                ).surfaceLow,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  DestiladorThemeColors.of(context).action,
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
    final totalInsights = _response?.items.length ?? 0;
    final insights = _filteredInsights;
    if (insights.isEmpty) {
      if (totalInsights == 0) {
        return ActionableEmptyState(
          key: const Key('result_empty_insights_state'),
          title: 'Nenhum insight extraído ainda',
          message:
              'Esta fonte ainda não possui insights extraídos. Escolha lentes '
              'para executar a destilação.',
          actionLabel: widget.onChooseLenses != null ? 'Escolher lentes' : null,
          actionIcon: Icons.tune,
          actionButtonKey: const Key('result_choose_lenses_empty_button'),
          onAction: widget.onChooseLenses,
        );
      }
      return ActionableEmptyState(
        key: const Key('result_filtered_empty_state'),
        message: 'Nenhum insight corresponde aos filtros selecionados.',
        actionLabel: _hasActiveInsightFilters ? 'Limpar filtros' : null,
        actionButtonKey: const Key('result_clear_filters_button'),
        onAction: _hasActiveInsightFilters ? _clearInsightFilters : null,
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
    final palette = DestiladorThemeColors.of(context);
    final supportColor = _supportKindColor(insight.supportKind, palette);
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
                    border: Border.all(
                      color: DestiladorThemeColors.of(context).border,
                    ),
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
                  label: 'Evidência ${_evidenceLocationLabel(ev)}: ${ev.quote}',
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
                          color: DestiladorThemeColors.of(context).surfaceLow,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(
                            color: DestiladorThemeColors.of(context).border,
                          ),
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
                                  _evidenceLocationLabel(ev),
                                  style: textTheme.labelLarge?.copyWith(
                                    color: DestiladorThemeColors.of(context)
                                        .action,
                                    fontFeatures:
                                        DestiladorTokens.tabularFigures,
                                  ),
                                ),
                                if (_isTimed)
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
                                  color: DestiladorThemeColors.of(context).text,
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
                  color: DestiladorThemeColors.of(context).danger,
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
                    color: DestiladorThemeColors.of(context).bg,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(
                      color: DestiladorThemeColors.of(context).border,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(note.note, style: textTheme.bodyMedium),
                      ),
                      IconButton(
                        key: Key('result-delete-note-${note.id}'),
                        onPressed: _deletingNoteIds.contains(note.id)
                            ? null
                            : () => _deleteNote(note),
                        tooltip: 'Excluir nota',
                        icon: _deletingNoteIds.contains(note.id)
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                Icons.delete_outline,
                                color: DestiladorThemeColors.of(context)
                                    .textSecondary,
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
                  color: DestiladorThemeColors.of(context).warning,
                ),
              ),
              const SizedBox(height: DestiladorTokens.space2),
              for (final hl in _highlights) ...<Widget>[
                Container(
                  key: Key('result-highlight-${hl.id}'),
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: DestiladorThemeColors.of(context).bg,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(
                      color: DestiladorThemeColors.of(context).border,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Semantics(
                          button: true,
                          label:
                              'Abrir destaque em ${_highlightLocationLabel(hl)}: ${hl.quote}',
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
                                          _highlightLocationLabel(hl),
                                          style: textTheme.labelLarge?.copyWith(
                                            color: DestiladorThemeColors.of(
                                              context,
                                            ).warning,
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
                                        color: DestiladorThemeColors.of(context)
                                            .text,
                                      ),
                                    ),
                                    if (hl.note != null &&
                                        hl.note!.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 4),
                                      Text(
                                        hl.note!,
                                        style: textTheme.bodySmall?.copyWith(
                                          color: DestiladorThemeColors.of(
                                            context,
                                          ).warning,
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
                        key: Key('result-delete-highlight-${hl.id}'),
                        onPressed: _deletingHighlightIds.contains(hl.id)
                            ? null
                            : () => _deleteHighlight(hl),
                        tooltip: 'Excluir destaque',
                        icon: _deletingHighlightIds.contains(hl.id)
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                Icons.delete_outline,
                                color: DestiladorThemeColors.of(context)
                                    .textSecondary,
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
