import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/taxonomy_loader.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';
import '../../shared/destructive_confirm_dialog.dart';
import '../../shared/filter_chip_dropdown.dart';
import '../../shared/inline_error_banner.dart';

enum _LibraryViewMode { sources, highlights }

/// Tela 01 — Biblioteca do Destilador (`design.md` e §6).
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.apiClient,
    this.readingApi,
    required this.onNewContent,
    required this.onOpenSource,
    this.onExportScope,
    this.onOpenHighlight,
    this.onOpenActiveJob,
    this.onConnectOrPair,
    this.activeJobId,
    this.activeJobTitle,
    this.refreshToken = 0,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi? readingApi;
  final VoidCallback onNewContent;
  final ValueChanged<SourceItem> onOpenSource;
  final ValueChanged<LibraryExportScope>? onExportScope;
  final ValueChanged<HighlightItem>? onOpenHighlight;
  final ValueChanged<String>? onOpenActiveJob;
  final VoidCallback? onConnectOrPair;
  final String? activeJobId;
  final String? activeJobTitle;
  final int refreshToken;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();

  List<SourceItem> _sources = const <SourceItem>[];
  List<LensItem> _lenses = const <LensItem>[];
  List<CollectionItem> _collections = const <CollectionItem>[];
  List<TagItem> _tags = const <TagItem>[];
  String _selectedLanguage = '';
  String _selectedStatus = '';
  String _selectedLens = '';
  String _selectedCollectionId = '';
  String _selectedTag = '';
  bool _loading = true;
  String? _connectionError;
  String? _groupsError;
  String? _lensesError;
  bool _isUnauthorized = false;
  bool _activeJobVisible = false;
  String? _resolvedActiveJobTitle;
  String? _deletingId;
  final Set<String> _organizingIds = <String>{};
  bool _selectionMode = false;
  final Set<String> _selectedSourceIds = <String>{};
  _LibraryViewMode _viewMode = _LibraryViewMode.sources;
  List<HighlightItem> _highlights = const <HighlightItem>[];
  List<HighlightItem> _reviewQueue = const <HighlightItem>[];
  bool _loadingHighlights = false;
  String? _highlightsError;
  String _highlightReviewFilter = '';
  String? _reviewingHighlightId;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.apiClient != widget.apiClient) {
      _loadInitial();
    } else if (oldWidget.activeJobId != widget.activeJobId) {
      _verifyActiveJob();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    await Future.wait(<Future<void>>[
      _loadLenses(),
      _loadGroups(),
      if (_viewMode == _LibraryViewMode.highlights && widget.readingApi != null)
        _loadHighlights()
      else
        _loadSources(),
      _verifyActiveJob(),
    ]);
  }

  Future<void> _refreshActiveView() async {
    if (_viewMode == _LibraryViewMode.highlights && widget.readingApi != null) {
      await _loadHighlights();
    } else {
      await _loadSources();
    }
  }

  DestiladorCollectionsApi? get _collectionsApi =>
      widget.apiClient is DestiladorCollectionsApi
      ? widget.apiClient as DestiladorCollectionsApi
      : null;

  Future<void> _loadGroups() async {
    if (mounted && _groupsError != null) {
      setState(() => _groupsError = null);
    }
    final loaded = await loadCollectionsAndTags(widget.apiClient);
    if (loaded == null || !mounted) return;
    if (loaded.error != null) {
      setState(() => _groupsError = loaded.error);
      return;
    }
    setState(() {
      _collections = loaded.collections;
      _tags = loaded.tags;
      _groupsError = null;
    });
  }

  Future<void> _verifyActiveJob() async {
    final jobId = widget.activeJobId?.trim();
    if (jobId == null || jobId.isEmpty) {
      if (mounted && _activeJobVisible) {
        setState(() => _activeJobVisible = false);
      }
      return;
    }
    try {
      final job = await widget.apiClient.getJob(jobId);
      if (!mounted) return;
      final stateLower = job.state.toLowerCase();
      final terminalDone =
          stateLower == 'canceled' ||
          stateLower == 'failed' ||
          stateLower == 'succeeded';
      setState(() {
        _activeJobVisible = !terminalDone;
        if (job.sourceTitle != null && job.sourceTitle!.trim().isNotEmpty) {
          _resolvedActiveJobTitle = job.sourceTitle!.trim();
        }
      });
    } on UnimplementedError {
      if (mounted) {
        setState(() => _activeJobVisible = true);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 404) {
        setState(() => _activeJobVisible = false);
      }
    } catch (_) {
      // Mantém estado atual em falha transitória de rede.
    }
  }

  Future<void> _loadLenses() async {
    if (mounted && _lensesError != null) {
      setState(() => _lensesError = null);
    }
    try {
      final items = await widget.apiClient.listLenses();
      if (!mounted) return;
      setState(() {
        _lenses = items;
        _lensesError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _lensesError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _lensesError = 'Não foi possível carregar as lentes: $e');
    }
  }

  Future<void> _loadSources() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _connectionError = null;
        _isUnauthorized = false;
      });
    }
    try {
      final items = await widget.apiClient.listSources(
        q: _searchController.text.trim().isEmpty
            ? null
            : _searchController.text.trim(),
        language: _selectedLanguage.isEmpty ? null : _selectedLanguage,
        status: _selectedStatus.isEmpty ? null : _selectedStatus,
        lens: _selectedLens.isEmpty ? null : _selectedLens,
        collectionId: _selectedCollectionId.isEmpty
            ? null
            : _selectedCollectionId,
        tag: _selectedTag.isEmpty ? null : _selectedTag,
      );
      if (!mounted) return;
      final loadedIds = items.map((s) => s.id).toSet();
      setState(() {
        _sources = items;
        _selectedSourceIds.removeWhere((id) => !loadedIds.contains(id));
        if (_sources.isEmpty) {
          _selectionMode = false;
        }
        _loading = false;
        _connectionError = null;
        _isUnauthorized = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _connectionError = e.message;
        _isUnauthorized = e.isUnauthorized;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _connectionError = 'Sem conexão com o motor local ($e).';
        _isUnauthorized = false;
      });
    }
  }

  bool get _hasNonGroupFilters =>
      _searchController.text.trim().isNotEmpty ||
      _selectedLanguage.isNotEmpty ||
      _selectedStatus.isNotEmpty ||
      _selectedLens.isNotEmpty;

  bool get _hasActiveFilters =>
      _hasNonGroupFilters ||
      _selectedCollectionId.isNotEmpty ||
      _selectedTag.isNotEmpty;

  String? _selectedCollectionName() {
    if (_selectedCollectionId.isEmpty) return null;
    for (final col in _collections) {
      if (col.id == _selectedCollectionId) return col.name;
    }
    return null;
  }

  (String, String)? _selectedTagIdAndName() {
    if (_selectedTag.isEmpty) return null;
    for (final tag in _tags) {
      if (tag.id == _selectedTag ||
          tag.name.toLowerCase() == _selectedTag.toLowerCase()) {
        return (tag.id, tag.name);
      }
    }
    return (_selectedTag, _selectedTag);
  }

  String _exportFilteredLabel() {
    if (_selectedCollectionId.isNotEmpty &&
        _selectedTag.isEmpty &&
        !_hasNonGroupFilters) {
      return 'Exportar coleção';
    }
    if (_selectedTag.isNotEmpty &&
        _selectedCollectionId.isEmpty &&
        !_hasNonGroupFilters) {
      return 'Exportar tag';
    }
    if (_hasActiveFilters) {
      return 'Exportar filtro';
    }
    return 'Exportar ZIP';
  }

  void _triggerFilteredExport() {
    final callback = widget.onExportScope;
    if (callback == null || _sources.isEmpty) return;
    final tagPair = _selectedTagIdAndName();
    final hasGroupOnly =
        (_selectedCollectionId.isNotEmpty || tagPair != null) &&
        !_hasNonGroupFilters;
    callback(
      LibraryExportScope(
        collectionId: _selectedCollectionId.isEmpty
            ? null
            : _selectedCollectionId,
        collectionName: _selectedCollectionName(),
        tagIds: tagPair != null ? <String>[tagPair.$1] : null,
        tagLabels: tagPair != null ? <String>[tagPair.$2] : null,
        scopeSourceIds: hasGroupOnly
            ? null
            : _sources.map((s) => s.id).toList(growable: false),
      ),
    );
  }

  void _toggleSelectionMode() {
    setState(() {
      _selectionMode = !_selectionMode;
      if (!_selectionMode) {
        _selectedSourceIds.clear();
      }
    });
  }

  void _toggleSourceSelected(String sourceId) {
    setState(() {
      if (!_selectedSourceIds.remove(sourceId)) {
        _selectedSourceIds.add(sourceId);
      }
    });
  }

  void _toggleSelectAllSources() {
    setState(() {
      if (_selectedSourceIds.length == _sources.length) {
        _selectedSourceIds.clear();
      } else {
        _selectedSourceIds
          ..clear()
          ..addAll(_sources.map((s) => s.id));
      }
    });
  }

  void _triggerSelectedExport() {
    final callback = widget.onExportScope;
    if (callback == null || _selectedSourceIds.isEmpty) return;
    final orderedIds = _sources
        .where((s) => _selectedSourceIds.contains(s.id))
        .map((s) => s.id)
        .toList(growable: false);
    if (orderedIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedSourceIds.clear();
    });
    callback(LibraryExportScope(scopeSourceIds: orderedIds));
  }

  void _clearFilters() {
    setState(() {
      _searchController.clear();
      _selectedLanguage = '';
      _selectedStatus = '';
      _selectedLens = '';
      _selectedCollectionId = '';
      _selectedTag = '';
    });
    _loadSources();
  }

  Future<void> _openOrganizeDialog(SourceItem source) async {
    final groupsApi = _collectionsApi;
    if (groupsApi == null || _organizingIds.contains(source.id)) return;

    await _loadGroups();
    if (!mounted) return;

    final initialCollectionIds = source.collections.map((c) => c.id).toSet();
    final initialTagIds = source.tags.map((t) => t.id).toSet();
    final selectedCollectionIds = Set<String>.from(initialCollectionIds);
    final selectedTagIds = Set<String>.from(initialTagIds);
    var createdAnyGroup = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _OrganizeGroupsDialog(
        sourceTitle: source.title,
        groupsApi: groupsApi,
        initialCollections: _collections,
        initialTags: _tags,
        selectedCollectionIds: selectedCollectionIds,
        selectedTagIds: selectedTagIds,
        onGroupsMutated: () => createdAnyGroup = true,
      ),
    );

    if (saved != true) {
      if (createdAnyGroup && mounted) {
        await _loadGroups();
      }
      return;
    }
    if (!mounted || _organizingIds.contains(source.id)) return;

    setState(() => _organizingIds.add(source.id));
    try {
      final toAttachCols = selectedCollectionIds.difference(
        initialCollectionIds,
      );
      final toDetachCols = initialCollectionIds.difference(
        selectedCollectionIds,
      );
      final toAttachTags = selectedTagIds.difference(initialTagIds);
      final toDetachTags = initialTagIds.difference(selectedTagIds);

      await Future.wait(<Future<void>>[
        ...toAttachCols.map(
          (cid) =>
              groupsApi.attachSourcesToCollection(cid, <String>[source.id]),
        ),
        ...toDetachCols.map(
          (cid) =>
              groupsApi.detachSourcesFromCollection(cid, <String>[source.id]),
        ),
        ...toAttachTags.map(
          (tid) => groupsApi.attachSourcesToTag(tid, <String>[source.id]),
        ),
        ...toDetachTags.map(
          (tid) => groupsApi.detachSourcesFromTag(tid, <String>[source.id]),
        ),
      ]);
      if (!mounted) return;
      await Future.wait(<Future<void>>[_loadGroups(), _loadSources()]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Coleções e tags atualizadas.')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao atualizar vínculos: ${e.message}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Erro ao atualizar vínculos: $e')));
    } finally {
      if (mounted) {
        setState(() => _organizingIds.remove(source.id));
      }
    }
  }

  Future<void> _openManageGroupsDialog() async {
    final groupsApi = _collectionsApi;
    if (groupsApi == null) return;
    await _loadGroups();
    if (!mounted) return;
    final mutated = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _ManageGroupsDialog(
        groupsApi: groupsApi,
        initialCollections: _collections,
        initialTags: _tags,
      ),
    );
    if (mutated == true && mounted) {
      await _loadGroups();
      if (!mounted) return;
      final validColIds = _collections.map((c) => c.id).toSet();
      final validTagNames = _tags.map((t) => t.name.toLowerCase()).toSet();
      setState(() {
        if (_selectedCollectionId.isNotEmpty &&
            !validColIds.contains(_selectedCollectionId)) {
          _selectedCollectionId = '';
        }
        if (_selectedTag.isNotEmpty &&
            !validTagNames.contains(_selectedTag.toLowerCase())) {
          _selectedTag = '';
        }
      });
      await _loadSources();
      if (_viewMode == _LibraryViewMode.highlights) {
        await _loadHighlights();
      }
    }
  }

  String? _resolveSelectedTagId() {
    if (_selectedTag.isEmpty) return null;
    for (final t in _tags) {
      if (t.name.toLowerCase() == _selectedTag.toLowerCase() ||
          t.id == _selectedTag) {
        return t.id;
      }
    }
    return _selectedTag;
  }

  bool get _hasActiveHighlightFilters =>
      _selectedCollectionId.isNotEmpty ||
      _selectedTag.isNotEmpty ||
      _highlightReviewFilter.isNotEmpty;

  void _clearHighlightFilters() {
    setState(() {
      _selectedCollectionId = '';
      _selectedTag = '';
      _highlightReviewFilter = '';
    });
    _loadHighlights();
  }

  String _highlightCollectionLabel() {
    if (_selectedCollectionId.isEmpty) return 'Coleção';
    for (final c in _collections) {
      if (c.id == _selectedCollectionId) return 'Coleção: ${c.name}';
    }
    return 'Coleção: selecionada';
  }

  String _highlightTagLabel() {
    if (_selectedTag.isEmpty) return 'Tag';
    for (final t in _tags) {
      if (t.id == _selectedTag ||
          t.name.toLowerCase() == _selectedTag.toLowerCase()) {
        return 'Tag: #${t.name}';
      }
    }
    return 'Tag: #$_selectedTag';
  }

  Future<void> _loadHighlightsList() async {
    final readingApi = widget.readingApi;
    if (readingApi == null) return;
    if (mounted) {
      setState(() {
        _loadingHighlights = true;
        _highlightsError = null;
      });
    }
    try {
      final selectedTagId = _resolveSelectedTagId();
      final page = await readingApi.listAllHighlights(
        collectionId: _selectedCollectionId.isEmpty
            ? null
            : _selectedCollectionId,
        tagIds: selectedTagId == null ? null : <String>[selectedTagId],
        reviewStatus: _highlightReviewFilter.isEmpty
            ? null
            : _highlightReviewFilter,
      );
      if (!mounted) return;
      final filteredItems = _highlightReviewFilter.isEmpty
          ? page.items
          : page.items
                .where(
                  (h) =>
                      h.reviewStatus.toLowerCase() ==
                      _highlightReviewFilter.toLowerCase(),
                )
                .toList(growable: false);
      setState(() {
        _highlights = filteredItems;
        _loadingHighlights = false;
        _highlightsError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsError = e.message;
        _loadingHighlights = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsError = 'Não foi possível carregar os destaques: $e';
        _loadingHighlights = false;
      });
    }
  }

  Future<void> _loadReviewQueue() async {
    final readingApi = widget.readingApi;
    if (readingApi == null) return;
    try {
      final selectedTagId = _resolveSelectedTagId();
      final queue = await readingApi.listHighlightReviewQueue(
        limit: 5,
        collectionId: _selectedCollectionId.isEmpty
            ? null
            : _selectedCollectionId,
        tagIds: selectedTagId == null ? null : <String>[selectedTagId],
      );
      if (!mounted) return;
      setState(() {
        _reviewQueue = queue;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsError ??= e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _highlightsError ??= 'Não foi possível carregar a fila de revisão: $e';
      });
    }
  }

  Future<void> _loadHighlights() async {
    await Future.wait(<Future<void>>[
      _loadHighlightsList(),
      _loadReviewQueue(),
    ]);
  }

  Future<void> _reviewHighlight(HighlightItem item, String action) async {
    final readingApi = widget.readingApi;
    if (readingApi == null || _reviewingHighlightId != null) return;
    setState(() => _reviewingHighlightId = item.id);
    try {
      final updated = await readingApi.reviewHighlight(item.id, action);
      if (!mounted) return;
      setState(() {
        _reviewQueue = _reviewQueue.where((h) => h.id != item.id).toList();
        final matchesFilter =
            _highlightReviewFilter.isEmpty ||
            updated.reviewStatus.toLowerCase() ==
                _highlightReviewFilter.toLowerCase();
        if (matchesFilter) {
          _highlights = _highlights
              .map((h) => h.id == item.id ? updated : h)
              .toList(growable: false);
        } else {
          _highlights = _highlights
              .where((h) => h.id != item.id)
              .toList(growable: false);
        }
        _reviewingHighlightId = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _reviewingHighlightId = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao revisar destaque: ${e.message}')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _reviewingHighlightId = null);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Erro ao revisar destaque: $e')));
    }
  }

  Future<void> _confirmAndDelete(SourceItem source) async {
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir fonte da biblioteca?',
      itemLabel: source.title,
      message:
          'Esta ação oculta a fonte imediatamente, remove índices e '
          'arquivos derivados (transcrições e insights) e mantém blobs '
          'compartilhados com outras fontes ativas.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted) return;

    setState(() => _deletingId = source.id);
    try {
      await widget.apiClient.deleteSource(source.id);
      if (!mounted) return;
      setState(() {
        _sources = _sources.where((s) => s.id != source.id).toList();
        _deletingId = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Fonte "${source.title}" removida.')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _deletingId = null);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Erro ao excluir: ${e.message}')));
    }
  }

  String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'ready':
      case 'succeeded':
        return 'Pronta';
      case 'processing':
      case 'queued':
      case 'ingesting':
      case 'transcribing':
      case 'segmenting':
      case 'extracting':
      case 'indexing':
        return 'Processando';
      case 'partial':
        return 'Parcial';
      case 'failed':
        return 'Falha';
      case 'canceled':
        return 'Cancelada';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    final palette = DestiladorThemeColors.of(context);
    switch (status.toLowerCase()) {
      case 'ready':
      case 'succeeded':
        return palette.action;
      case 'partial':
        return palette.warning;
      case 'failed':
        return palette.danger;
      default:
        return palette.textSecondary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final showingHighlights =
        _viewMode == _LibraryViewMode.highlights && widget.readingApi != null;

    return RefreshIndicator(
      onRefresh: _refreshActiveView,
      color: palette.action,
      backgroundColor: palette.surface,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              DestiladorTokens.space4,
              DestiladorTokens.space4,
              DestiladorTokens.space4,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: DestiladorTokens.space3,
                    runSpacing: DestiladorTokens.space2,
                    children: [
                      Text('Biblioteca', style: textTheme.headlineMedium),
                      Wrap(
                        spacing: DestiladorTokens.space2,
                        runSpacing: DestiladorTokens.space2,
                        children: [
                          if (!showingHighlights &&
                              widget.onExportScope != null &&
                              !_loading &&
                              _sources.isNotEmpty &&
                              !_selectionMode)
                            OutlinedButton.icon(
                              key: const Key('library_toggle_selection_button'),
                              onPressed: _toggleSelectionMode,
                              icon: const Icon(
                                Icons.checklist_outlined,
                                size: 18,
                              ),
                              label: const Text('Selecionar'),
                            ),
                          if (_collectionsApi != null)
                            OutlinedButton.icon(
                              key: const Key('library_manage_groups_button'),
                              onPressed: _openManageGroupsDialog,
                              icon: const Icon(Icons.folder_outlined, size: 18),
                              label: const Text('Gerenciar coleções e tags'),
                            ),
                          FilledButton.icon(
                            key: const Key('library_new_content_button'),
                            onPressed: widget.onNewContent,
                            icon: const Icon(Icons.add),
                            label: const Text('Novo conteúdo'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (widget.readingApi != null) ...[
                    const SizedBox(height: DestiladorTokens.space3),
                    SegmentedButton<_LibraryViewMode>(
                      key: const Key('library_view_mode_toggle'),
                      segments: const <ButtonSegment<_LibraryViewMode>>[
                        ButtonSegment<_LibraryViewMode>(
                          value: _LibraryViewMode.sources,
                          icon: Icon(Icons.library_books_outlined),
                          label: Text('Fontes'),
                        ),
                        ButtonSegment<_LibraryViewMode>(
                          value: _LibraryViewMode.highlights,
                          icon: Icon(Icons.bookmark_outline),
                          label: Text('Destaques'),
                        ),
                      ],
                      selected: <_LibraryViewMode>{_viewMode},
                      onSelectionChanged: (selection) {
                        final next = selection.first;
                        setState(() => _viewMode = next);
                        if (next == _LibraryViewMode.highlights) {
                          _loadHighlights();
                        } else {
                          _loadSources();
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: DestiladorTokens.space4),
                  if (_activeJobVisible &&
                      widget.activeJobId != null &&
                      widget.activeJobId!.isNotEmpty &&
                      widget.onOpenActiveJob != null) ...[
                    _ActiveJobBanner(
                      sourceTitle:
                          widget.activeJobTitle ?? _resolvedActiveJobTitle,
                      onOpen: () =>
                          widget.onOpenActiveJob!(widget.activeJobId!),
                    ),
                    const SizedBox(height: DestiladorTokens.space3),
                  ],
                ],
              ),
            ),
          ),
          if (showingHighlights)
            ..._buildHighlightsSlivers(context, textTheme)
          else
            ..._buildSourcesSlivers(context, textTheme),
        ],
      ),
    );
  }

  List<Widget> _buildSourcesSlivers(BuildContext context, TextTheme textTheme) {
    final palette = DestiladorThemeColors.of(context);
    return <Widget>[
      SliverPadding(
        padding: const EdgeInsets.symmetric(
          horizontal: DestiladorTokens.space4,
        ),
        sliver: SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_connectionError != null) ...[
                _ConnectionBanner(
                  message: _connectionError!,
                  isUnauthorized: _isUnauthorized,
                  onRetry: _loadSources,
                  onConnectOrPair: widget.onConnectOrPair,
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],
              if (_connectionError == null && _groupsError != null) ...[
                InlineErrorBanner(
                  key: const Key('library_groups_error_banner'),
                  message: _groupsError!,
                  onRetry: _loadGroups,
                  retryButtonKey: const Key('library_groups_retry_button'),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],
              if (_connectionError == null && _lensesError != null) ...[
                InlineErrorBanner(
                  key: const Key('library_lenses_error_banner'),
                  message: _lensesError!,
                  onRetry: _loadLenses,
                  retryButtonKey: const Key('library_lenses_retry_button'),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],
              TextField(
                key: const Key('library_search_field'),
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _loadSources(),
                decoration: InputDecoration(
                  hintText: 'Buscar por título ou conteúdo',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: IconButton(
                    tooltip: 'Pesquisar',
                    onPressed: _loadSources,
                    icon: const Icon(Icons.arrow_forward),
                  ),
                ),
              ),
              const SizedBox(height: DestiladorTokens.space3),
              _FilterBar(
                selectedLanguage: _selectedLanguage,
                selectedStatus: _selectedStatus,
                selectedLens: _selectedLens,
                selectedCollectionId: _selectedCollectionId,
                selectedTag: _selectedTag,
                lenses: _lenses,
                collections: _collections,
                tags: _tags,
                onLanguageChanged: (val) {
                  setState(() => _selectedLanguage = val);
                  _loadSources();
                },
                onStatusChanged: (val) {
                  setState(() => _selectedStatus = val);
                  _loadSources();
                },
                onLensChanged: (val) {
                  setState(() => _selectedLens = val);
                  _loadSources();
                },
                onCollectionChanged: (val) {
                  setState(() => _selectedCollectionId = val);
                  _loadSources();
                },
                onTagChanged: (val) {
                  setState(() => _selectedTag = val);
                  _loadSources();
                },
                onClearFilters: _hasActiveFilters ? _clearFilters : null,
                exportFilteredLabel: _exportFilteredLabel(),
                onExportFiltered:
                    widget.onExportScope != null &&
                        _hasActiveFilters &&
                        !_loading &&
                        _sources.isNotEmpty
                    ? _triggerFilteredExport
                    : null,
              ),
              if (_selectionMode && widget.onExportScope != null) ...[
                const SizedBox(height: DestiladorTokens.space3),
                _MultiSelectExportToolbar(
                  selectedCount: _selectedSourceIds.length,
                  totalCount: _sources.length,
                  onToggleSelectAll: _toggleSelectAllSources,
                  onExportSelected: _selectedSourceIds.isNotEmpty
                      ? _triggerSelectedExport
                      : null,
                  onCancel: _toggleSelectionMode,
                ),
              ],
              const SizedBox(height: DestiladorTokens.space4),
            ],
          ),
        ),
      ),
      if (_loading)
        SliverPadding(
          padding: const EdgeInsets.symmetric(vertical: 48),
          sliver: SliverToBoxAdapter(
            child: Center(
              child: CircularProgressIndicator(color: palette.action),
            ),
          ),
        )
      else if (_sources.isEmpty && _connectionError == null)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            DestiladorTokens.space4,
            0,
            DestiladorTokens.space4,
            DestiladorTokens.space4,
          ),
          sliver: SliverToBoxAdapter(
            child: _EmptyLibraryState(
              hasFilters: _hasActiveFilters,
              onNewContent: widget.onNewContent,
              onClearFilters: _clearFilters,
            ),
          ),
        )
      else if (_sources.isNotEmpty)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            DestiladorTokens.space4,
            0,
            DestiladorTokens.space4,
            DestiladorTokens.space4,
          ),
          sliver: SliverList.builder(
            itemCount: _sources.length,
            itemBuilder: (context, index) {
              final item = _sources[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
                child: _SourceTile(
                  item: item,
                  statusLabel: _statusLabel(item.status),
                  statusColor: _statusColor(item.status),
                  isDeleting: _deletingId == item.id,
                  isOrganizing: _organizingIds.contains(item.id),
                  selectionMode: _selectionMode,
                  selected: _selectedSourceIds.contains(item.id),
                  onToggleSelected: () => _toggleSourceSelected(item.id),
                  onTap: () => widget.onOpenSource(item),
                  onOrganize: _collectionsApi != null
                      ? () => _openOrganizeDialog(item)
                      : null,
                  onDelete: () => _confirmAndDelete(item),
                ),
              );
            },
          ),
        ),
    ];
  }

  List<Widget> _buildHighlightsSlivers(
    BuildContext context,
    TextTheme textTheme,
  ) {
    final palette = DestiladorThemeColors.of(context);
    final headerChildren = <Widget>[
      if (_highlightsError != null) ...[
        InlineErrorBanner(
          key: const Key('library_highlights_error_banner'),
          message: _highlightsError!,
          onRetry: _loadHighlights,
          retryButtonKey: const Key('library_highlights_retry_button'),
        ),
        const SizedBox(height: DestiladorTokens.space3),
      ],
      if (!_loadingHighlights) ...[
        if (_reviewQueue.isNotEmpty) ...[
          Container(
            key: const Key('highlights_daily_review_section'),
            padding: const EdgeInsets.all(DestiladorTokens.space4),
            decoration: BoxDecoration(
              color: palette.surfaceLow,
              borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
              border: Border.all(color: palette.action),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Revisão rápida (${_reviewQueue.length})',
                  style: textTheme.titleMedium?.copyWith(color: palette.action),
                ),
                const SizedBox(height: DestiladorTokens.space2),
                ..._reviewQueue.map((item) {
                  final busy = _reviewingHighlightId == item.id;
                  return Container(
                    key: Key('daily_review_card_${item.id}'),
                    margin: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    padding: const EdgeInsets.all(DestiladorTokens.space3),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(
                        DestiladorTokens.radiusSm,
                      ),
                      border: Border.all(color: palette.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (item.sourceTitle != null &&
                            item.sourceTitle!.isNotEmpty)
                          Text(
                            item.sourceTitle!,
                            style: textTheme.labelMedium?.copyWith(
                              color: palette.textSecondary,
                            ),
                          ),
                        const SizedBox(height: DestiladorTokens.space1),
                        Text('“${item.quote}”', style: textTheme.bodyMedium),
                        if (item.note != null &&
                            item.note!.trim().isNotEmpty) ...[
                          const SizedBox(height: DestiladorTokens.space1),
                          Text(
                            item.note!.trim(),
                            style: textTheme.bodySmall?.copyWith(
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: DestiladorTokens.space2),
                        Wrap(
                          spacing: DestiladorTokens.space2,
                          runSpacing: DestiladorTokens.space1,
                          children: [
                            OutlinedButton(
                              key: Key('review_keep_${item.id}'),
                              onPressed: busy
                                  ? null
                                  : () => _reviewHighlight(item, 'keep'),
                              child: const Text('Manter'),
                            ),
                            FilledButton(
                              key: Key('review_master_${item.id}'),
                              onPressed: busy
                                  ? null
                                  : () => _reviewHighlight(item, 'mastered'),
                              child: const Text('Dominado'),
                            ),
                            TextButton(
                              key: Key('review_archive_${item.id}'),
                              onPressed: busy
                                  ? null
                                  : () => _reviewHighlight(item, 'archive'),
                              child: const Text('Arquivar'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
          const SizedBox(height: DestiladorTokens.space4),
        ],
        if (_collections.isNotEmpty ||
            _selectedCollectionId.isNotEmpty ||
            _tags.isNotEmpty ||
            _selectedTag.isNotEmpty ||
            _hasActiveHighlightFilters) ...[
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_collections.isNotEmpty || _selectedCollectionId.isNotEmpty)
                FilterChipDropdown(
                  key: const Key('highlights_filter_collection'),
                  label: _highlightCollectionLabel(),
                  selected: _selectedCollectionId.isNotEmpty,
                  items: <PopupMenuEntry<String>>[
                    const PopupMenuItem(
                      value: '',
                      child: Text('Todas as coleções'),
                    ),
                    ..._collections.map(
                      (col) => PopupMenuItem<String>(
                        value: col.id,
                        child: Text(col.name),
                      ),
                    ),
                  ],
                  onSelected: (val) {
                    setState(() => _selectedCollectionId = val);
                    _loadHighlights();
                  },
                ),
              if (_tags.isNotEmpty || _selectedTag.isNotEmpty)
                FilterChipDropdown(
                  key: const Key('highlights_filter_tag'),
                  label: _highlightTagLabel(),
                  selected: _selectedTag.isNotEmpty,
                  items: <PopupMenuEntry<String>>[
                    const PopupMenuItem(
                      value: '',
                      child: Text('Todas as tags'),
                    ),
                    ..._tags.map(
                      (tag) => PopupMenuItem<String>(
                        value: tag.name,
                        child: Text('#${tag.name}'),
                      ),
                    ),
                  ],
                  onSelected: (val) {
                    setState(() => _selectedTag = val);
                    _loadHighlights();
                  },
                ),
              if (_hasActiveHighlightFilters)
                TextButton(
                  key: const Key('highlights_clear_filters_button'),
                  onPressed: _clearHighlightFilters,
                  child: const Text('Limpar filtros'),
                ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space2),
        ],
        Wrap(
          spacing: DestiladorTokens.space2,
          runSpacing: DestiladorTokens.space2,
          children: [
            ChoiceChip(
              key: const Key('highlights_filter_all'),
              label: const Text('Todos'),
              selected: _highlightReviewFilter.isEmpty,
              onSelected: (_) {
                setState(() => _highlightReviewFilter = '');
                _loadHighlightsList();
              },
            ),
            ChoiceChip(
              key: const Key('highlights_filter_active'),
              label: const Text('Ativos'),
              selected: _highlightReviewFilter == 'active',
              onSelected: (_) {
                setState(() => _highlightReviewFilter = 'active');
                _loadHighlightsList();
              },
            ),
            ChoiceChip(
              key: const Key('highlights_filter_mastered'),
              label: const Text('Dominados'),
              selected: _highlightReviewFilter == 'mastered',
              onSelected: (_) {
                setState(() => _highlightReviewFilter = 'mastered');
                _loadHighlightsList();
              },
            ),
            ChoiceChip(
              key: const Key('highlights_filter_archived'),
              label: const Text('Arquivados'),
              selected: _highlightReviewFilter == 'archived',
              onSelected: (_) {
                setState(() => _highlightReviewFilter = 'archived');
                _loadHighlightsList();
              },
            ),
          ],
        ),
        const SizedBox(height: DestiladorTokens.space3),
      ],
    ];

    return <Widget>[
      SliverPadding(
        padding: const EdgeInsets.symmetric(
          horizontal: DestiladorTokens.space4,
        ),
        sliver: SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: headerChildren,
          ),
        ),
      ),
      if (_loadingHighlights)
        SliverPadding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          sliver: SliverToBoxAdapter(
            child: Center(
              child: CircularProgressIndicator(color: palette.action),
            ),
          ),
        )
      else if (_highlights.isEmpty && _highlightsError == null)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            DestiladorTokens.space4,
            0,
            DestiladorTokens.space4,
            DestiladorTokens.space4,
          ),
          sliver: SliverToBoxAdapter(
            child: Container(
              key: const Key('highlights_empty_state'),
              padding: const EdgeInsets.all(DestiladorTokens.space6),
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.bookmark_border,
                    size: 36,
                    color: palette.textSecondary,
                  ),
                  const SizedBox(height: DestiladorTokens.space2),
                  Text(
                    _hasActiveHighlightFilters
                        ? 'Nenhum destaque corresponde aos filtros'
                        : 'Nenhum destaque salvo ainda',
                    style: textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: DestiladorTokens.space1),
                  Text(
                    _hasActiveHighlightFilters
                        ? 'Ajuste ou limpe os filtros de coleção, tag ou revisão para ver todos os destaques.'
                        : 'Marque trechos na transcrição de uma fonte para revisá-los aqui.',
                    style: textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                  if (_hasActiveHighlightFilters) ...[
                    const SizedBox(height: DestiladorTokens.space3),
                    OutlinedButton(
                      key: const Key('highlights_empty_clear_filters_button'),
                      onPressed: _clearHighlightFilters,
                      child: const Text('Limpar filtros'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        )
      else if (_highlights.isNotEmpty)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            DestiladorTokens.space4,
            0,
            DestiladorTokens.space4,
            DestiladorTokens.space4,
          ),
          sliver: SliverList.builder(
            itemCount: _highlights.length,
            itemBuilder: (context, index) {
              final item = _highlights[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
                child: Material(
                  key: Key('global_highlight_card_${item.id}'),
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusMd,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusMd,
                    ),
                    onTap: widget.onOpenHighlight != null
                        ? () => widget.onOpenHighlight!(item)
                        : null,
                    child: Container(
                      padding: const EdgeInsets.all(DestiladorTokens.space3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          DestiladorTokens.radiusMd,
                        ),
                        border: Border.all(color: palette.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  item.sourceTitle?.isNotEmpty == true
                                      ? item.sourceTitle!
                                      : 'Fonte',
                                  style: textTheme.labelLarge?.copyWith(
                                    color: palette.action,
                                  ),
                                ),
                              ),
                              Text(
                                '${formatDurationMs(item.startMs)}–${formatDurationMs(item.endMs)}',
                                style: textTheme.bodySmall?.copyWith(
                                  fontFeatures: DestiladorTokens.tabularFigures,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: DestiladorTokens.space1),
                          Text('“${item.quote}”', style: textTheme.bodyMedium),
                          if (item.note != null &&
                              item.note!.trim().isNotEmpty) ...[
                            const SizedBox(height: DestiladorTokens.space1),
                            Text(
                              item.note!.trim(),
                              style: textTheme.bodySmall?.copyWith(
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
    ];
  }
}

class _ActiveJobBanner extends StatelessWidget {
  const _ActiveJobBanner({this.sourceTitle, required this.onOpen});

  final String? sourceTitle;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    final trimmed = sourceTitle?.trim();
    final label = (trimmed != null && trimmed.isNotEmpty)
        ? 'Processando: $trimmed'
        : 'Processamento em andamento';
    return Container(
      key: const Key('library_active_job_banner'),
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: palette.accentSurface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(color: palette.action),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: DestiladorTokens.space2,
        runSpacing: DestiladorTokens.space2,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.sync, color: palette.action, size: 20),
              const SizedBox(width: DestiladorTokens.space2),
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          TextButton(onPressed: onOpen, child: const Text('Acompanhar')),
        ],
      ),
    );
  }
}

class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner({
    required this.message,
    required this.onRetry,
    this.isUnauthorized = false,
    this.onConnectOrPair,
  });

  final String message;
  final VoidCallback onRetry;
  final bool isUnauthorized;
  final VoidCallback? onConnectOrPair;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    return Container(
      key: const Key('library_connection_banner'),
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: palette.dangerSurface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(color: palette.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isUnauthorized ? Icons.lock_outline : Icons.cloud_off,
                color: palette.danger,
              ),
              const SizedBox(width: DestiladorTokens.space2),
              Expanded(
                child: Text(
                  isUnauthorized
                      ? 'Autenticação necessária'
                      : 'Sem conexão ao motor local',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: palette.danger),
                ),
              ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space2),
          Text(message, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: DestiladorTokens.space2),
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: [
              if (onConnectOrPair != null)
                FilledButton.icon(
                  key: const Key('library_pair_button'),
                  onPressed: onConnectOrPair,
                  icon: const Icon(Icons.vpn_key_outlined),
                  label: const Text('Conectar / Parear'),
                ),
              OutlinedButton.icon(
                key: const Key('library_retry_button'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Tentar novamente'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.selectedLanguage,
    required this.selectedStatus,
    required this.selectedLens,
    required this.selectedCollectionId,
    required this.selectedTag,
    required this.lenses,
    required this.collections,
    required this.tags,
    required this.onLanguageChanged,
    required this.onStatusChanged,
    required this.onLensChanged,
    required this.onCollectionChanged,
    required this.onTagChanged,
    this.onClearFilters,
    this.exportFilteredLabel = 'Exportar ZIP',
    this.onExportFiltered,
  });

  final String selectedLanguage;
  final String selectedStatus;
  final String selectedLens;
  final String selectedCollectionId;
  final String selectedTag;
  final List<LensItem> lenses;
  final List<CollectionItem> collections;
  final List<TagItem> tags;
  final ValueChanged<String> onLanguageChanged;
  final ValueChanged<String> onStatusChanged;
  final ValueChanged<String> onLensChanged;
  final ValueChanged<String> onCollectionChanged;
  final ValueChanged<String> onTagChanged;
  final VoidCallback? onClearFilters;
  final String exportFilteredLabel;
  final VoidCallback? onExportFiltered;

  String _collectionLabel() {
    if (selectedCollectionId.isEmpty) return 'Coleção';
    for (final c in collections) {
      if (c.id == selectedCollectionId) return 'Coleção: ${c.name}';
    }
    return 'Coleção: selecionada';
  }

  String _tagLabel() {
    if (selectedTag.isEmpty) return 'Tag';
    for (final t in tags) {
      if (t.id == selectedTag ||
          t.name.toLowerCase() == selectedTag.toLowerCase()) {
        return 'Tag: #${t.name}';
      }
    }
    return 'Tag: #$selectedTag';
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: DestiladorTokens.space2,
      runSpacing: DestiladorTokens.space2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (collections.isNotEmpty || selectedCollectionId.isNotEmpty)
          FilterChipDropdown(
            key: const Key('library_filter_collection'),
            label: _collectionLabel(),
            selected: selectedCollectionId.isNotEmpty,
            items: <PopupMenuEntry<String>>[
              const PopupMenuItem(value: '', child: Text('Todas as coleções')),
              ...collections.map(
                (col) =>
                    PopupMenuItem<String>(value: col.id, child: Text(col.name)),
              ),
            ],
            onSelected: onCollectionChanged,
          ),
        if (tags.isNotEmpty || selectedTag.isNotEmpty)
          FilterChipDropdown(
            key: const Key('library_filter_tag'),
            label: _tagLabel(),
            selected: selectedTag.isNotEmpty,
            items: <PopupMenuEntry<String>>[
              const PopupMenuItem(value: '', child: Text('Todas as tags')),
              ...tags.map(
                (tag) => PopupMenuItem<String>(
                  value: tag.name,
                  child: Text('#${tag.name}'),
                ),
              ),
            ],
            onSelected: onTagChanged,
          ),
        FilterChipDropdown(
          key: const Key('library_filter_language'),
          label: selectedLanguage.isEmpty
              ? 'Idioma'
              : 'Idioma: $selectedLanguage',
          selected: selectedLanguage.isNotEmpty,
          items: const <PopupMenuEntry<String>>[
            PopupMenuItem(value: '', child: Text('Todos os idiomas')),
            PopupMenuItem(value: 'pt', child: Text('Português (pt)')),
            PopupMenuItem(value: 'en', child: Text('Inglês (en)')),
            PopupMenuItem(value: 'es', child: Text('Espanhol (es)')),
          ],
          onSelected: onLanguageChanged,
        ),
        FilterChipDropdown(
          key: const Key('library_filter_status'),
          label: selectedStatus.isEmpty ? 'Status' : 'Status: $selectedStatus',
          selected: selectedStatus.isNotEmpty,
          items: const <PopupMenuEntry<String>>[
            PopupMenuItem(value: '', child: Text('Todos os status')),
            PopupMenuItem(value: 'ready', child: Text('Pronta')),
            PopupMenuItem(value: 'processing', child: Text('Processando')),
            PopupMenuItem(value: 'partial', child: Text('Parcial')),
            PopupMenuItem(value: 'failed', child: Text('Falha')),
          ],
          onSelected: onStatusChanged,
        ),
        if (lenses.isNotEmpty)
          FilterChipDropdown(
            key: const Key('library_filter_lens'),
            label: selectedLens.isEmpty ? 'Lente' : 'Lente: $selectedLens',
            selected: selectedLens.isNotEmpty,
            items: <PopupMenuEntry<String>>[
              const PopupMenuItem(value: '', child: Text('Todas as lentes')),
              ...lenses.map(
                (lens) => PopupMenuItem<String>(
                  value: lens.key,
                  child: Text(lens.title),
                ),
              ),
            ],
            onSelected: onLensChanged,
          ),
        if (onClearFilters != null)
          TextButton(
            key: const Key('library_clear_filters_button'),
            onPressed: onClearFilters,
            child: const Text('Limpar filtros'),
          ),
        if (onExportFiltered != null)
          OutlinedButton.icon(
            key: const Key('library_export_filter_button'),
            onPressed: onExportFiltered,
            icon: const Icon(Icons.archive_outlined, size: 18),
            label: Text(exportFilteredLabel),
          ),
      ],
    );
  }
}

class _MultiSelectExportToolbar extends StatelessWidget {
  const _MultiSelectExportToolbar({
    required this.selectedCount,
    required this.totalCount,
    required this.onToggleSelectAll,
    required this.onExportSelected,
    required this.onCancel,
  });

  final int selectedCount;
  final int totalCount;
  final VoidCallback onToggleSelectAll;
  final VoidCallback? onExportSelected;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    final allSelected = totalCount > 0 && selectedCount == totalCount;
    return Container(
      key: const Key('library_selection_toolbar'),
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: palette.action),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: DestiladorTokens.space2,
        runSpacing: DestiladorTokens.space2,
        children: [
          Text(
            selectedCount == 1
                ? '1 fonte selecionada'
                : '$selectedCount fontes selecionadas',
            style: textTheme.titleSmall?.copyWith(color: palette.text),
          ),
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: [
              TextButton(
                key: const Key('library_select_all_button'),
                onPressed: onToggleSelectAll,
                child: Text(
                  allSelected ? 'Limpar seleção' : 'Selecionar todas',
                ),
              ),
              FilledButton.icon(
                key: const Key('library_export_selected_button'),
                onPressed: onExportSelected,
                icon: const Icon(Icons.archive_outlined, size: 18),
                label: const Text('Exportar ZIP'),
              ),
              TextButton(
                key: const Key('library_cancel_selection_button'),
                onPressed: onCancel,
                child: const Text('Cancelar'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyLibraryState extends StatelessWidget {
  const _EmptyLibraryState({
    required this.hasFilters,
    required this.onNewContent,
    required this.onClearFilters,
  });

  final bool hasFilters;
  final VoidCallback onNewContent;
  final VoidCallback onClearFilters;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    return Container(
      key: const Key('library_empty_state'),
      padding: const EdgeInsets.all(DestiladorTokens.space6),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.library_books_outlined,
            size: 40,
            color: palette.textSecondary,
          ),
          const SizedBox(height: DestiladorTokens.space3),
          Text(
            hasFilters
                ? 'Nenhuma fonte corresponde aos filtros'
                : 'Sua biblioteca está vazia',
            style: textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: DestiladorTokens.space2),
          Text(
            hasFilters
                ? 'Limpe os filtros ou ajuste a busca para ver suas fontes.'
                : 'Importe um áudio, vídeo, legenda ou feed RSS autorizado para '
                      'extrair afirmações com origem visível.',
            style: textTheme.bodyMedium?.copyWith(color: palette.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: DestiladorTokens.space4),
          if (hasFilters)
            OutlinedButton(
              onPressed: onClearFilters,
              child: const Text('Limpar filtros'),
            )
          else
            FilledButton.icon(
              onPressed: onNewContent,
              icon: const Icon(Icons.add),
              label: const Text('Importar primeiro conteúdo'),
            ),
        ],
      ),
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.item,
    required this.statusLabel,
    required this.statusColor,
    required this.isDeleting,
    required this.isOrganizing,
    required this.onTap,
    this.selectionMode = false,
    this.selected = false,
    this.onToggleSelected,
    this.onOrganize,
    required this.onDelete,
  });

  final SourceItem item;
  final String statusLabel;
  final Color statusColor;
  final bool isDeleting;
  final bool isOrganizing;
  final VoidCallback onTap;
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onToggleSelected;
  final VoidCallback? onOrganize;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final isBusy = isDeleting || isOrganizing;
    final isTimed = isTimedSourceKind(item.kind);
    return Material(
      color: selected ? palette.accentSurface : palette.surface,
      borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
      child: InkWell(
        onTap: isBusy ? null : (selectionMode ? onToggleSelected : onTap),
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
            border: Border.all(
              color: selectionMode && selected
                  ? palette.action
                  : palette.border,
            ),
          ),
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (selectionMode)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Checkbox(
                        key: Key('source_select_checkbox_${item.id}'),
                        value: selected,
                        onChanged: isBusy
                            ? null
                            : (_) => onToggleSelected?.call(),
                      ),
                    ),
                  Container(
                    width: 4,
                    height: 24,
                    margin: const EdgeInsets.only(right: 10, top: 2),
                    decoration: BoxDecoration(
                      color: statusColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Expanded(
                    child: Text(item.title, style: textTheme.titleMedium),
                  ),
                  PopupMenuButton<String>(
                    key: Key('source_menu_${item.id}'),
                    tooltip: 'Mais opções',
                    enabled: !isBusy,
                    onSelected: (value) {
                      if (value == 'organize') onOrganize?.call();
                      if (value == 'delete') onDelete();
                    },
                    itemBuilder: (_) => <PopupMenuEntry<String>>[
                      if (onOrganize != null)
                        PopupMenuItem<String>(
                          value: 'organize',
                          child: Row(
                            children: [
                              Icon(
                                Icons.folder_outlined,
                                color: palette.action,
                              ),
                              const SizedBox(width: 8),
                              const Text('Coleções e tags'),
                            ],
                          ),
                        ),
                      PopupMenuItem<String>(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline, color: palette.danger),
                            const SizedBox(width: 8),
                            const Text('Excluir'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space2),
              Wrap(
                spacing: DestiladorTokens.space3,
                runSpacing: DestiladorTokens.space1,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    key: Key('source_kind_badge_${item.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surfaceLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    child: Text(
                      item.kindLabel,
                      style: textTheme.labelSmall?.copyWith(
                        color: palette.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (isTimed)
                    Text(
                      item.formattedDuration,
                      style: textTheme.bodySmall?.copyWith(
                        fontFeatures: DestiladorTokens.tabularFigures,
                        color: palette.text,
                      ),
                    ),
                  Text(
                    '${item.insightsCount} insights',
                    style: textTheme.bodySmall,
                  ),
                  Text(item.language.toUpperCase(), style: textTheme.bodySmall),
                  Text(
                    statusLabel,
                    style: textTheme.labelMedium?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              if (item.collections.isNotEmpty || item.tags.isNotEmpty) ...[
                const SizedBox(height: DestiladorTokens.space2),
                Wrap(
                  spacing: DestiladorTokens.space2,
                  runSpacing: DestiladorTokens.space1,
                  children: [
                    ...item.collections.map(
                      (col) => Text(
                        col.name,
                        style: textTheme.labelSmall?.copyWith(
                          color: palette.action,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    ...item.tags.map(
                      (tag) => Text(
                        '#${tag.name}',
                        style: textTheme.labelSmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (isOrganizing) ...[
                const SizedBox(height: DestiladorTokens.space2),
                Row(
                  key: Key('source_organizing_indicator_${item.id}'),
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: palette.action,
                      ),
                    ),
                    const SizedBox(width: DestiladorTokens.space2),
                    Text(
                      'Atualizando vínculos…',
                      style: textTheme.bodySmall?.copyWith(
                        color: palette.action,
                      ),
                    ),
                  ],
                ),
              ],
              if (item.progress != null &&
                  item.progress! > 0 &&
                  item.progress! < 1) ...[
                const SizedBox(height: DestiladorTokens.space3),
                LinearProgressIndicator(
                  value: item.progress!.clamp(0.0, 1.0),
                  color: palette.action,
                  backgroundColor: palette.border,
                  borderRadius: BorderRadius.circular(4),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _OrganizeGroupsDialog extends StatefulWidget {
  const _OrganizeGroupsDialog({
    required this.sourceTitle,
    required this.groupsApi,
    required this.initialCollections,
    required this.initialTags,
    required this.selectedCollectionIds,
    required this.selectedTagIds,
    this.onGroupsMutated,
  });

  final String sourceTitle;
  final DestiladorCollectionsApi groupsApi;
  final List<CollectionItem> initialCollections;
  final List<TagItem> initialTags;
  final Set<String> selectedCollectionIds;
  final Set<String> selectedTagIds;
  final VoidCallback? onGroupsMutated;

  @override
  State<_OrganizeGroupsDialog> createState() => _OrganizeGroupsDialogState();
}

class _OrganizeGroupsDialogState extends State<_OrganizeGroupsDialog> {
  final TextEditingController _newCollectionController =
      TextEditingController();
  final TextEditingController _newTagController = TextEditingController();
  late List<CollectionItem> _collections;
  late List<TagItem> _tags;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _collections = List<CollectionItem>.from(widget.initialCollections);
    _tags = List<TagItem>.from(widget.initialTags);
  }

  @override
  void dispose() {
    _newCollectionController.dispose();
    _newTagController.dispose();
    super.dispose();
  }

  Future<void> _createCollection() async {
    final name = _newCollectionController.text.trim();
    if (name.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = await widget.groupsApi.createCollection(name: name);
      if (!mounted) return;
      widget.onGroupsMutated?.call();
      _newCollectionController.clear();
      setState(() {
        _collections = <CollectionItem>[..._collections, created];
        widget.selectedCollectionIds.add(created.id);
        _saving = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao criar coleção: $e';
        _saving = false;
      });
    }
  }

  Future<void> _createTag() async {
    final name = _newTagController.text.trim();
    if (name.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = await widget.groupsApi.createTag(name: name);
      if (!mounted) return;
      widget.onGroupsMutated?.call();
      _newTagController.clear();
      setState(() {
        _tags = <TagItem>[..._tags, created];
        widget.selectedTagIds.add(created.id);
        _saving = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao criar tag: $e';
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    return AlertDialog(
      title: Text('Organizar "${widget.sourceTitle}"'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_error != null) ...[
                Text(
                  _error!,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: palette.danger),
                ),
                const SizedBox(height: DestiladorTokens.space2),
              ],
              Text('Coleções', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: DestiladorTokens.space2),
              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: TextField(
                      key: const Key('organize_new_collection_field'),
                      controller: _newCollectionController,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _createCollection(),
                      decoration: const InputDecoration(
                        hintText: 'Nova coleção',
                        isDense: true,
                      ),
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('organize_create_collection_button'),
                    onPressed: _saving ? null : _createCollection,
                    child: const Text('Criar'),
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space2),
              if (_collections.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('Nenhuma coleção criada ainda.'),
                )
              else
                ..._collections.map(
                  (col) => CheckboxListTile(
                    key: Key('organize_collection_${col.id}'),
                    contentPadding: EdgeInsets.zero,
                    value: widget.selectedCollectionIds.contains(col.id),
                    title: Text(col.name),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          widget.selectedCollectionIds.add(col.id);
                        } else {
                          widget.selectedCollectionIds.remove(col.id);
                        }
                      });
                    },
                  ),
                ),
              const Divider(),
              Text('Tags', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: DestiladorTokens.space2),
              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: TextField(
                      key: const Key('organize_new_tag_field'),
                      controller: _newTagController,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _createTag(),
                      decoration: const InputDecoration(
                        hintText: 'Nova tag',
                        isDense: true,
                      ),
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('organize_create_tag_button'),
                    onPressed: _saving ? null : _createTag,
                    child: const Text('Criar'),
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space2),
              if (_tags.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('Nenhuma tag criada ainda.'),
                )
              else
                ..._tags.map(
                  (tag) => CheckboxListTile(
                    key: Key('organize_tag_${tag.id}'),
                    contentPadding: EdgeInsets.zero,
                    value: widget.selectedTagIds.contains(tag.id),
                    title: Text('#${tag.name}'),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          widget.selectedTagIds.add(tag.id);
                        } else {
                          widget.selectedTagIds.remove(tag.id);
                        }
                      });
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('organize_save_button'),
          onPressed: _saving ? null : () => Navigator.of(context).pop(true),
          child: const Text('Salvar'),
        ),
      ],
    );
  }
}

class _ManageGroupsDialog extends StatefulWidget {
  const _ManageGroupsDialog({
    required this.groupsApi,
    required this.initialCollections,
    required this.initialTags,
  });

  final DestiladorCollectionsApi groupsApi;
  final List<CollectionItem> initialCollections;
  final List<TagItem> initialTags;

  @override
  State<_ManageGroupsDialog> createState() => _ManageGroupsDialogState();
}

class _ManageGroupsDialogState extends State<_ManageGroupsDialog> {
  late List<CollectionItem> _collections;
  late List<TagItem> _tags;
  bool _mutated = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _collections = List<CollectionItem>.from(widget.initialCollections);
    _tags = List<TagItem>.from(widget.initialTags);
  }

  Future<String?> _promptRename({
    required String title,
    required String currentName,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) =>
          _RenameGroupDialog(title: title, currentName: currentName),
    );
  }

  Future<void> _renameCollection(CollectionItem col) async {
    final nextName = await _promptRename(
      title: 'Renomear coleção',
      currentName: col.name,
    );
    if (nextName == null || nextName == col.name || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await widget.groupsApi.renameCollection(
        col.id,
        name: nextName,
      );
      if (!mounted) return;
      setState(() {
        _collections = _collections
            .map((c) => c.id == col.id ? updated : c)
            .toList(growable: false);
        _mutated = true;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao renomear coleção: $e';
        _busy = false;
      });
    }
  }

  Future<void> _deleteCollection(CollectionItem col) async {
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir coleção?',
      itemLabel: col.name,
      message: 'As fontes vinculadas permanecem intactas na biblioteca.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.groupsApi.deleteCollection(col.id);
      if (!mounted) return;
      setState(() {
        _collections = _collections.where((c) => c.id != col.id).toList();
        _mutated = true;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao excluir coleção: $e';
        _busy = false;
      });
    }
  }

  Future<void> _renameTag(TagItem tag) async {
    final nextName = await _promptRename(
      title: 'Renomear tag',
      currentName: tag.name,
    );
    if (nextName == null || nextName == tag.name || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await widget.groupsApi.renameTag(tag.id, name: nextName);
      if (!mounted) return;
      setState(() {
        _tags = _tags
            .map((t) => t.id == tag.id ? updated : t)
            .toList(growable: false);
        _mutated = true;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao renomear tag: $e';
        _busy = false;
      });
    }
  }

  Future<void> _deleteTag(TagItem tag) async {
    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir tag?',
      itemLabel: '#${tag.name}',
      message: 'As fontes vinculadas permanecem intactas na biblioteca.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.groupsApi.deleteTag(tag.id);
      if (!mounted) return;
      setState(() {
        _tags = _tags.where((t) => t.id != tag.id).toList();
        _mutated = true;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao excluir tag: $e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    return AlertDialog(
      key: const Key('manage_groups_dialog'),
      title: const Text('Gerenciar coleções e tags'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_error != null) ...[
                Text(
                  _error!,
                  style: textTheme.bodySmall?.copyWith(color: palette.danger),
                ),
                const SizedBox(height: DestiladorTokens.space2),
              ],
              Text('Coleções', style: textTheme.titleSmall),
              const SizedBox(height: DestiladorTokens.space1),
              if (_collections.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('Nenhuma coleção criada.'),
                )
              else
                ..._collections.map(
                  (col) => ListTile(
                    key: Key('manage_collection_row_${col.id}'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(col.name),
                    subtitle: Text('${col.sourceCount} fontes'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: Key('manage_rename_collection_${col.id}'),
                          tooltip: 'Renomear coleção',
                          onPressed: _busy
                              ? null
                              : () => _renameCollection(col),
                          icon: const Icon(Icons.edit_outlined, size: 20),
                        ),
                        IconButton(
                          key: Key('manage_delete_collection_${col.id}'),
                          tooltip: 'Excluir coleção',
                          onPressed: _busy
                              ? null
                              : () => _deleteCollection(col),
                          icon: Icon(
                            Icons.delete_outline,
                            size: 20,
                            color: palette.danger,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const Divider(),
              Text('Tags', style: textTheme.titleSmall),
              const SizedBox(height: DestiladorTokens.space1),
              if (_tags.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('Nenhuma tag criada.'),
                )
              else
                ..._tags.map(
                  (tag) => ListTile(
                    key: Key('manage_tag_row_${tag.id}'),
                    contentPadding: EdgeInsets.zero,
                    title: Text('#${tag.name}'),
                    subtitle: Text('${tag.sourceCount} fontes'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: Key('manage_rename_tag_${tag.id}'),
                          tooltip: 'Renomear tag',
                          onPressed: _busy ? null : () => _renameTag(tag),
                          icon: const Icon(Icons.edit_outlined, size: 20),
                        ),
                        IconButton(
                          key: Key('manage_delete_tag_${tag.id}'),
                          tooltip: 'Excluir tag',
                          onPressed: _busy ? null : () => _deleteTag(tag),
                          icon: Icon(
                            Icons.delete_outline,
                            size: 20,
                            color: palette.danger,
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
      actions: [
        FilledButton(
          key: const Key('manage_groups_close_button'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(_mutated),
          child: const Text('Concluir'),
        ),
      ],
    );
  }
}

class _RenameGroupDialog extends StatefulWidget {
  const _RenameGroupDialog({required this.title, required this.currentName});

  final String title;
  final String currentName;

  @override
  State<_RenameGroupDialog> createState() => _RenameGroupDialogState();
}

class _RenameGroupDialogState extends State<_RenameGroupDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('manage_groups_rename_dialog'),
      title: Text(widget.title),
      content: TextField(
        key: const Key('manage_groups_rename_field'),
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Novo nome'),
        onSubmitted: (val) {
          if (val.trim().isNotEmpty) {
            Navigator.of(context).pop(val.trim());
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('manage_groups_rename_confirm_button'),
          onPressed: () {
            final next = _controller.text.trim();
            if (next.isNotEmpty) {
              Navigator.of(context).pop(next);
            }
          },
          child: const Text('Renomear'),
        ),
      ],
    );
  }
}
