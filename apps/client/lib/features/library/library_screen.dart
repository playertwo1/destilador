import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../../shared/destructive_confirm_dialog.dart';
import '../../shared/inline_error_banner.dart';

/// Tela 01 — Biblioteca do Destilador (`design.md` e §6).
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.apiClient,
    required this.onNewContent,
    required this.onOpenSource,
    this.onOpenActiveJob,
    this.onConnectOrPair,
    this.activeJobId,
    this.refreshToken = 0,
  });

  final DestiladorApiClient apiClient;
  final VoidCallback onNewContent;
  final ValueChanged<SourceItem> onOpenSource;
  final ValueChanged<String>? onOpenActiveJob;
  final VoidCallback? onConnectOrPair;
  final String? activeJobId;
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
  String? _deletingId;
  final Set<String> _organizingIds = <String>{};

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
      _loadSources(),
      _verifyActiveJob(),
    ]);
  }

  DestiladorCollectionsApi? get _collectionsApi =>
      widget.apiClient is DestiladorCollectionsApi
      ? widget.apiClient as DestiladorCollectionsApi
      : null;

  Future<void> _loadGroups() async {
    final groupsApi = _collectionsApi;
    if (groupsApi == null) return;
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
      setState(() => _activeJobVisible = !terminalDone);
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
      setState(() {
        _sources = items;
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

  bool get _hasActiveFilters =>
      _searchController.text.trim().isNotEmpty ||
      _selectedLanguage.isNotEmpty ||
      _selectedStatus.isNotEmpty ||
      _selectedLens.isNotEmpty ||
      _selectedCollectionId.isNotEmpty ||
      _selectedTag.isNotEmpty;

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
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _OrganizeGroupsDialog(
        sourceTitle: source.title,
        groupsApi: groupsApi,
        initialCollections: _collections,
        initialTags: _tags,
        selectedCollectionIds: selectedCollectionIds,
        selectedTagIds: selectedTagIds,
      ),
    );

    if (saved != true || !mounted || _organizingIds.contains(source.id)) return;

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
    switch (status.toLowerCase()) {
      case 'ready':
      case 'succeeded':
        return DestiladorColors.action;
      case 'partial':
        return DestiladorColors.warning;
      case 'failed':
        return DestiladorColors.danger;
      default:
        return DestiladorColors.textSecondary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return RefreshIndicator(
      onRefresh: _loadSources,
      color: DestiladorColors.action,
      backgroundColor: DestiladorColors.surface,
      child: ListView(
        padding: const EdgeInsets.all(DestiladorTokens.space4),
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: DestiladorTokens.space3,
            runSpacing: DestiladorTokens.space2,
            children: [
              Text('Biblioteca', style: textTheme.headlineMedium),
              FilledButton.icon(
                key: const Key('library_new_content_button'),
                onPressed: widget.onNewContent,
                icon: const Icon(Icons.add),
                label: const Text('Novo conteúdo'),
              ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space4),

          if (_activeJobVisible &&
              widget.activeJobId != null &&
              widget.activeJobId!.isNotEmpty &&
              widget.onOpenActiveJob != null) ...[
            _ActiveJobBanner(
              jobId: widget.activeJobId!,
              onOpen: () => widget.onOpenActiveJob!(widget.activeJobId!),
            ),
            const SizedBox(height: DestiladorTokens.space3),
          ],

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
          ),
          const SizedBox(height: DestiladorTokens.space4),

          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(
                child: CircularProgressIndicator(
                  color: DestiladorColors.action,
                ),
              ),
            )
          else if (_sources.isEmpty && _connectionError == null)
            _EmptyLibraryState(
              hasFilters: _hasActiveFilters,
              onNewContent: widget.onNewContent,
              onClearFilters: _clearFilters,
            )
          else if (_sources.isNotEmpty)
            ...List<Widget>.generate(_sources.length, (index) {
              final item = _sources[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space3),
                child: _SourceTile(
                  item: item,
                  statusLabel: _statusLabel(item.status),
                  statusColor: _statusColor(item.status),
                  isDeleting: _deletingId == item.id,
                  isOrganizing: _organizingIds.contains(item.id),
                  onTap: () => widget.onOpenSource(item),
                  onOrganize: _collectionsApi != null
                      ? () => _openOrganizeDialog(item)
                      : null,
                  onDelete: () => _confirmAndDelete(item),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _ActiveJobBanner extends StatelessWidget {
  const _ActiveJobBanner({required this.jobId, required this.onOpen});

  final String jobId;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2D21),
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(color: DestiladorColors.action),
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
              const Icon(Icons.sync, color: DestiladorColors.action, size: 20),
              const SizedBox(width: DestiladorTokens.space2),
              Flexible(
                child: Text(
                  'Processamento em andamento ($jobId)',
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
    return Container(
      key: const Key('library_connection_banner'),
      padding: const EdgeInsets.all(DestiladorTokens.space3),
      decoration: BoxDecoration(
        color: const Color(0xFF2D1E1E),
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        border: Border.all(color: DestiladorColors.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isUnauthorized ? Icons.lock_outline : Icons.cloud_off,
                color: DestiladorColors.danger,
              ),
              const SizedBox(width: DestiladorTokens.space2),
              Expanded(
                child: Text(
                  isUnauthorized
                      ? 'Autenticação necessária'
                      : 'Sem conexão ao motor local',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: DestiladorColors.danger),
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
          _FilterChipDropdown(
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
          _FilterChipDropdown(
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
        _FilterChipDropdown(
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
        _FilterChipDropdown(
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
          _FilterChipDropdown(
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
      ],
    );
  }
}

class _FilterChipDropdown extends StatelessWidget {
  const _FilterChipDropdown({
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
    return Container(
      key: const Key('library_empty_state'),
      padding: const EdgeInsets.all(DestiladorTokens.space6),
      decoration: BoxDecoration(
        color: DestiladorColors.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: DestiladorColors.border),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.library_books_outlined,
            size: 40,
            color: DestiladorColors.textSecondary,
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
            style: textTheme.bodyMedium?.copyWith(
              color: DestiladorColors.textSecondary,
            ),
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
    this.onOrganize,
    required this.onDelete,
  });

  final SourceItem item;
  final String statusLabel;
  final Color statusColor;
  final bool isDeleting;
  final bool isOrganizing;
  final VoidCallback onTap;
  final VoidCallback? onOrganize;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isBusy = isDeleting || isOrganizing;
    return Material(
      color: DestiladorColors.surface,
      borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
      child: InkWell(
        onTap: isBusy ? null : onTap,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
            border: Border.all(color: DestiladorColors.border),
          ),
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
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
                        const PopupMenuItem<String>(
                          value: 'organize',
                          child: Row(
                            children: [
                              Icon(
                                Icons.folder_outlined,
                                color: DestiladorColors.action,
                              ),
                              SizedBox(width: 8),
                              Text('Coleções e tags'),
                            ],
                          ),
                        ),
                      const PopupMenuItem<String>(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline,
                              color: DestiladorColors.danger,
                            ),
                            SizedBox(width: 8),
                            Text('Excluir'),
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
                  Text(
                    item.formattedDuration,
                    style: textTheme.bodySmall?.copyWith(
                      fontFeatures: DestiladorTokens.tabularFigures,
                      color: DestiladorColors.text,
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
                          color: DestiladorColors.action,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    ...item.tags.map(
                      (tag) => Text(
                        '#${tag.name}',
                        style: textTheme.labelSmall?.copyWith(
                          color: DestiladorColors.textSecondary,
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
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: DestiladorColors.action,
                      ),
                    ),
                    const SizedBox(width: DestiladorTokens.space2),
                    Text(
                      'Atualizando vínculos…',
                      style: textTheme.bodySmall?.copyWith(
                        color: DestiladorColors.action,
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
                  color: DestiladorColors.action,
                  backgroundColor: DestiladorColors.border,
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
  });

  final String sourceTitle;
  final DestiladorCollectionsApi groupsApi;
  final List<CollectionItem> initialCollections;
  final List<TagItem> initialTags;
  final Set<String> selectedCollectionIds;
  final Set<String> selectedTagIds;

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
                      ?.copyWith(color: DestiladorColors.danger),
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
