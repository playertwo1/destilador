import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';
import '../../shared/inline_error_banner.dart';

/// Opções de filtro de lente na Tela 07 — Busca (fallback quando `apiClient` não é fornecido).
const List<({String value, String label})> _defaultSearchLensOptions =
    <({String value, String label})>[
      (value: '', label: 'Todas'),
      (value: 'technical', label: 'Técnica'),
      (value: 'practical', label: 'Prática'),
      (value: 'knowledge', label: 'Conhecimento'),
      (value: 'critical', label: 'Crítica'),
      (value: 'opportunity', label: 'Oportunidades'),
    ];

/// Tela 07 — Busca textual (FTS5) e híbrida com fallback explícito (`design.md` e §6).
class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.readingApi,
    this.apiClient,
    this.initialQuery,
    this.searchFocusNode,
    required this.onOpenHit,
  });

  final DestiladorReadingApi readingApi;
  final DestiladorApiClient? apiClient;
  final String? initialQuery;
  final FocusNode? searchFocusNode;
  final void Function(
    String sourceId,
    String sourceTitle,
    String? segmentId,
    int startMs,
    int endMs,
  )
  onOpenHit;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final TextEditingController _queryController;

  List<({String value, String label})> _lensOptions = _defaultSearchLensOptions;
  List<CollectionItem> _collections = const <CollectionItem>[];
  List<TagItem> _tags = const <TagItem>[];
  String _selectedLanguage = '';
  String _selectedLens = '';
  String _selectedCollectionId = '';
  String _selectedTagId = '';
  bool _loading = false;
  bool _hasSearched = false;
  String? _error;
  String? _groupsError;
  SearchResponse? _response;

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController(text: widget.initialQuery ?? '');
    if (widget.apiClient != null) {
      _loadLenses();
      _loadGroups();
    }
    if (_queryController.text.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _runSearch();
        }
      });
    }
  }

  Future<void> _loadGroups() async {
    final client = widget.apiClient;
    if (client is! DestiladorCollectionsApi) return;
    final groupsApi = client as DestiladorCollectionsApi;
    if (mounted && _groupsError != null) {
      setState(() => _groupsError = null);
    }
    try {
      final results = await Future.wait<Object>(<Future<Object>>[
        groupsApi.listCollections(),
        groupsApi.listTags(),
      ]);
      if (!mounted) return;
      setState(() {
        _collections = results[0] as List<CollectionItem>;
        _tags = results[1] as List<TagItem>;
        _groupsError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _groupsError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _groupsError = 'Não foi possível carregar coleções e tags: $e',
      );
    }
  }

  Future<void> _loadLenses() async {
    final client = widget.apiClient;
    if (client == null) return;
    try {
      final lenses = await client.listLenses();
      if (!mounted || lenses.isEmpty) return;
      final loaded = <({String value, String label})>[
        (value: '', label: 'Todas'),
        ...lenses
            .where((l) => l.enabled && l.id.isNotEmpty)
            .map(
              (l) => (value: l.id, label: l.title.isNotEmpty ? l.title : l.key),
            ),
      ];
      if (loaded.length > 1) {
        setState(() => _lensOptions = loaded);
      }
    } catch (_) {
      // Mantém fallback com keys padrão se listLenses falhar.
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  bool get _hasActiveFilters =>
      _queryController.text.trim().isNotEmpty ||
      _selectedLanguage.isNotEmpty ||
      _selectedLens.isNotEmpty ||
      _selectedCollectionId.isNotEmpty ||
      _selectedTagId.isNotEmpty;

  Future<void> _runSearch() async {
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _error =
            'Digite um termo ou símbolo (ex.: C++, pytest -q) para buscar.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _hasSearched = true;
    });

    try {
      final res = await widget.readingApi.searchLibrary(
        query: query,
        collectionId: _selectedCollectionId.isEmpty
            ? null
            : _selectedCollectionId,
        tagIds: _selectedTagId.isEmpty ? null : <String>[_selectedTagId],
        language: _selectedLanguage.isEmpty ? null : _selectedLanguage,
        lensId: _selectedLens.isEmpty ? null : _selectedLens,
      );
      if (!mounted) return;
      setState(() {
        _response = res;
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
        _error = 'Erro ao buscar na biblioteca: $e';
        _loading = false;
      });
    }
  }

  void _clearFilters() {
    setState(() {
      _queryController.clear();
      _selectedLanguage = '';
      _selectedLens = '';
      _selectedCollectionId = '';
      _selectedTagId = '';
      _response = null;
      _error = null;
      _hasSearched = false;
    });
  }

  String _collectionLabel() {
    if (_selectedCollectionId.isEmpty) return 'Coleção: Todas';
    for (final c in _collections) {
      if (c.id == _selectedCollectionId) return 'Coleção: ${c.name}';
    }
    return 'Coleção: Selecionada';
  }

  String _tagLabel() {
    if (_selectedTagId.isEmpty) return 'Tag: Todas';
    for (final t in _tags) {
      if (t.id == _selectedTagId) return 'Tag: #${t.name}';
    }
    return 'Tag: Selecionada';
  }

  String _searchModeLabel(String mode) {
    switch (mode.toLowerCase()) {
      case 'lexical_fallback':
        return 'Fallback textual — embeddings indisponíveis';
      case 'hybrid':
        return 'Busca híbrida (FTS5 + vetorial)';
      case 'lexical':
      default:
        return 'Busca textual (FTS5)';
    }
  }

  String _formatHitRange(SearchHit hit) {
    final formatted = hit.formattedRange;
    if (formatted != null && formatted.trim().isNotEmpty) {
      return formatted.trim();
    }
    if (hit.startMs != null && hit.endMs != null) {
      return '${formatDurationMs(hit.startMs)}–${formatDurationMs(hit.endMs)}';
    }
    if (hit.startMs != null) {
      return formatDurationMs(hit.startMs);
    }
    return '—';
  }

  String _lensLabel(String lensValue) {
    for (final opt in _lensOptions) {
      if (opt.value == lensValue) return opt.label;
    }
    return lensValue;
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final hits = _response?.hits ?? const <SearchHit>[];
    final searchMode = _response?.searchMode;

    return ListView(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      children: [
        Text('Busca', style: textTheme.headlineMedium),
        const SizedBox(height: DestiladorTokens.space2),
        Text(
          'Pesquise afirmações e trechos preservando símbolos como C++ e pytest -q.',
          style: textTheme.bodyMedium?.copyWith(
            color: DestiladorColors.textSecondary,
          ),
        ),
        const SizedBox(height: DestiladorTokens.space4),
        TextField(
          key: const Key('search_query_field'),
          controller: _queryController,
          focusNode: widget.searchFocusNode,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _runSearch(),
          decoration: InputDecoration(
            labelText: 'Buscar na biblioteca',
            hintText: 'Ex.: C++, pytest -q',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              key: const Key('search_submit_icon_button'),
              tooltip: 'Executar busca',
              onPressed: _loading ? null : _runSearch,
              icon: const Icon(Icons.arrow_forward),
            ),
          ),
        ),
        const SizedBox(height: DestiladorTokens.space3),
        Wrap(
          spacing: DestiladorTokens.space2,
          runSpacing: DestiladorTokens.space2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_collections.isNotEmpty || _selectedCollectionId.isNotEmpty)
              _SearchFilterMenu(
                key: const Key('search_filter_collection'),
                label: _collectionLabel(),
                selected: _selectedCollectionId.isNotEmpty,
                items: <PopupMenuEntry<String>>[
                  const PopupMenuItem(value: '', child: Text('Todas')),
                  ..._collections.map(
                    (col) => PopupMenuItem<String>(
                      value: col.id,
                      child: Text(col.name),
                    ),
                  ),
                ],
                onSelected: (val) {
                  setState(() => _selectedCollectionId = val);
                  if (_queryController.text.trim().isNotEmpty) {
                    _runSearch();
                  }
                },
              ),
            if (_tags.isNotEmpty || _selectedTagId.isNotEmpty)
              _SearchFilterMenu(
                key: const Key('search_filter_tag'),
                label: _tagLabel(),
                selected: _selectedTagId.isNotEmpty,
                items: <PopupMenuEntry<String>>[
                  const PopupMenuItem(value: '', child: Text('Todas')),
                  ..._tags.map(
                    (tag) => PopupMenuItem<String>(
                      value: tag.id,
                      child: Text('#${tag.name}'),
                    ),
                  ),
                ],
                onSelected: (val) {
                  setState(() => _selectedTagId = val);
                  if (_queryController.text.trim().isNotEmpty) {
                    _runSearch();
                  }
                },
              ),
            _SearchFilterMenu(
              key: const Key('search_filter_language'),
              label: _selectedLanguage.isEmpty
                  ? 'Idioma: Todos'
                  : 'Idioma: $_selectedLanguage',
              selected: _selectedLanguage.isNotEmpty,
              items: const <PopupMenuEntry<String>>[
                PopupMenuItem(value: '', child: Text('Todos')),
                PopupMenuItem(value: 'pt', child: Text('pt')),
                PopupMenuItem(value: 'en', child: Text('en')),
                PopupMenuItem(value: 'es', child: Text('es')),
              ],
              onSelected: (val) {
                setState(() => _selectedLanguage = val);
                if (_queryController.text.trim().isNotEmpty) {
                  _runSearch();
                }
              },
            ),
            _SearchFilterMenu(
              key: const Key('search_filter_lens'),
              label: _selectedLens.isEmpty
                  ? 'Lente: Todas'
                  : 'Lente: ${_lensLabel(_selectedLens)}',
              selected: _selectedLens.isNotEmpty,
              items: _lensOptions
                  .map(
                    (opt) => PopupMenuItem<String>(
                      value: opt.value,
                      child: Text(opt.label),
                    ),
                  )
                  .toList(growable: false),
              onSelected: (val) {
                setState(() => _selectedLens = val);
                if (_queryController.text.trim().isNotEmpty) {
                  _runSearch();
                }
              },
            ),
            FilledButton.icon(
              key: const Key('search_submit_button'),
              onPressed: _loading ? null : _runSearch,
              icon: const Icon(Icons.search),
              label: const Text('Buscar'),
            ),
            if (_selectedCollectionId.isNotEmpty ||
                _selectedTagId.isNotEmpty ||
                _selectedLanguage.isNotEmpty ||
                _selectedLens.isNotEmpty)
              TextButton(
                key: const Key('search_clear_filters_row_button'),
                onPressed: _clearFilters,
                child: const Text('Limpar filtros'),
              ),
          ],
        ),
        if (_groupsError != null) ...[
          const SizedBox(height: DestiladorTokens.space3),
          InlineErrorBanner(
            key: const Key('search_groups_error_banner'),
            message: _groupsError!,
            onRetry: _loadGroups,
            retryButtonKey: const Key('search_groups_retry_button'),
          ),
        ],
        if (_response != null && searchMode != null) ...[
          const SizedBox(height: DestiladorTokens.space3),
          _SearchModeBanner(
            key: const Key('search_mode_indicator'),
            label: _searchModeLabel(searchMode),
            isFallback: searchMode.toLowerCase() == 'lexical_fallback',
            total: _response!.total,
            warnings: _response!.warnings,
          ),
        ],
        const SizedBox(height: DestiladorTokens.space4),
        if (_error != null) ...[
          Container(
            key: const Key('search_error_banner'),
            padding: const EdgeInsets.all(DestiladorTokens.space3),
            decoration: BoxDecoration(
              color: const Color(0xFF2D1E1E),
              borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
              border: Border.all(color: DestiladorColors.danger),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _error!,
                  style: textTheme.bodyMedium?.copyWith(
                    color: DestiladorColors.danger,
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space2),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _runSearch,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Tentar novamente'),
                ),
              ],
            ),
          ),
          const SizedBox(height: DestiladorTokens.space4),
        ],
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: CircularProgressIndicator(color: DestiladorColors.action),
            ),
          )
        else if (_hasSearched && _error == null && hits.isEmpty)
          Container(
            key: const Key('search_empty_state'),
            padding: const EdgeInsets.all(DestiladorTokens.space6),
            decoration: BoxDecoration(
              color: DestiladorColors.surface,
              borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
              border: Border.all(color: DestiladorColors.border),
            ),
            child: Column(
              children: [
                const Icon(
                  Icons.search_off,
                  size: 40,
                  color: DestiladorColors.textSecondary,
                ),
                const SizedBox(height: DestiladorTokens.space3),
                Text(
                  'Nenhum resultado encontrado',
                  style: textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DestiladorTokens.space2),
                Text(
                  'Tente outro termo ou remova os filtros de idioma e lente.',
                  style: textTheme.bodyMedium?.copyWith(
                    color: DestiladorColors.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DestiladorTokens.space4),
                OutlinedButton.icon(
                  key: const Key('search_clear_filters_button'),
                  onPressed: _hasActiveFilters ? _clearFilters : _clearFilters,
                  icon: const Icon(Icons.filter_alt_off),
                  label: const Text('Limpar filtros'),
                ),
              ],
            ),
          )
        else if (!_hasSearched && _error == null)
          Container(
            key: const Key('search_initial_state'),
            padding: const EdgeInsets.all(DestiladorTokens.space6),
            decoration: BoxDecoration(
              color: DestiladorColors.surface,
              borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
              border: Border.all(color: DestiladorColors.border),
            ),
            child: Column(
              children: [
                const Icon(
                  Icons.manage_search,
                  size: 40,
                  color: DestiladorColors.textSecondary,
                ),
                const SizedBox(height: DestiladorTokens.space3),
                Text(
                  'Pesquise em toda a biblioteca',
                  style: textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DestiladorTokens.space2),
                Text(
                  'Use palavras-chave, frases curtas ou comandos técnicos para '
                  'localizar o trecho exato com tempo.',
                  style: textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          )
        else if (hits.isNotEmpty)
          ...List<Widget>.generate(hits.length, (index) {
            final hit = hits[index];
            final rangeLabel = _formatHitRange(hit);
            return Padding(
              padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
              child: _SearchHitCard(
                key: Key('search_hit_${hit.entityId}'),
                hit: hit,
                rangeLabel: rangeLabel,
                onTap: () => widget.onOpenHit(
                  hit.sourceId,
                  hit.sourceTitle,
                  hit.segmentId,
                  hit.startMs ?? 0,
                  hit.endMs ?? 0,
                ),
              ),
            );
          }),
      ],
    );
  }
}

class _SearchFilterMenu extends StatelessWidget {
  const _SearchFilterMenu({
    super.key,
    required this.label,
    required this.selected,
    required this.items,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final List<PopupMenuEntry<String>> items;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      onSelected: onSelected,
      itemBuilder: (_) => items,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: DestiladorTokens.minTouchTarget,
          minWidth: DestiladorTokens.minTouchTarget,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xFF284231)
                : DestiladorColors.surface,
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
            border: Border.all(
              color: selected
                  ? DestiladorColors.action
                  : DestiladorColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? DestiladorColors.action
                        : DestiladorColors.text,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.arrow_drop_down,
                size: 18,
                color: selected
                    ? DestiladorColors.action
                    : DestiladorColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchModeBanner extends StatelessWidget {
  const _SearchModeBanner({
    super.key,
    required this.label,
    required this.isFallback,
    required this.total,
    required this.warnings,
  });

  final String label;
  final bool isFallback;
  final int total;
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    final accent = isFallback
        ? DestiladorColors.warning
        : DestiladorColors.action;
    final bg = isFallback ? const Color(0xFF2B2518) : const Color(0xFF1A2D21);

    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(color: accent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(
                isFallback
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                size: 18,
                color: accent,
              ),
              Text(
                label,
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: accent),
              ),
              Text(
                '($total)',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(fontFeatures: DestiladorTokens.tabularFigures),
              ),
            ],
          ),
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              warnings.join(' '),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _SearchHitCard extends StatelessWidget {
  const _SearchHitCard({
    super.key,
    required this.hit,
    required this.rangeLabel,
    required this.onTap,
  });

  final SearchHit hit;
  final String rangeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: DestiladorColors.surface,
      borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        child: Container(
          constraints: const BoxConstraints(
            minHeight: DestiladorTokens.minTouchTarget,
          ),
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
            border: Border.all(color: DestiladorColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space1,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF284231),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      rangeLabel,
                      style: textTheme.labelMedium?.copyWith(
                        color: DestiladorColors.action,
                        fontWeight: FontWeight.w600,
                        fontFeatures: DestiladorTokens.tabularFigures,
                      ),
                    ),
                  ),
                  if (hit.entityType == 'highlight')
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF332D1E),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: DestiladorColors.warning),
                      ),
                      child: Text(
                        'Destaque',
                        style: textTheme.labelSmall?.copyWith(
                          color: DestiladorColors.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  Text(hit.sourceTitle, style: textTheme.titleMedium),
                ],
              ),
              if (hit.text.isNotEmpty &&
                  hit.text != hit.snippet &&
                  hit.text != hit.sourceTitle) ...[
                const SizedBox(height: DestiladorTokens.space2),
                Text(
                  hit.text,
                  style: textTheme.labelLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                hit.snippet,
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.textSecondary,
                ),
              ),
              const SizedBox(height: DestiladorTokens.space2),
              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space1,
                children: [
                  Text(
                    hit.sourceLanguage.toUpperCase(),
                    style: textTheme.bodySmall,
                  ),
                  if (hit.lensKey != null && hit.lensKey!.isNotEmpty)
                    Text('• ${hit.lensKey}', style: textTheme.bodySmall),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
