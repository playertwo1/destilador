import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/platform_file_service.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';

/// Tela 09 — Exportação segura MD/ZIP/TXT/JSON/SRT com prévia real e gravação em
/// destino local escolhido pelo usuário (sem exibir caminhos do servidor).
class ExportScreen extends StatefulWidget {
  const ExportScreen({
    super.key,
    required this.readingApi,
    this.sourceId,
    this.sourceTitle,
    this.scopeSourceIds,
    this.collectionId,
    this.collectionName,
    this.tagIds,
    this.tagLabels,
    this.onBack,
    this.fileService,
  });

  final DestiladorReadingApi readingApi;
  final String? sourceId;
  final String? sourceTitle;
  final List<String>? scopeSourceIds;
  final String? collectionId;
  final String? collectionName;
  final List<String>? tagIds;
  final List<String>? tagLabels;
  final VoidCallback? onBack;
  final PlatformFileService? fileService;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  static const List<String> _formats = <String>[
    'md',
    'zip',
    'txt',
    'json',
    'srt',
  ];
  static const List<(String, String)> _markdownPresets = <(String, String)>[
    ('default', 'Padrão'),
    ('obsidian', 'Obsidian'),
    ('logseq', 'Logseq'),
    ('minimal', 'Minimal'),
  ];
  static const List<String> _filenamePatternKeys = <String>[
    'title_slug',
    'date_title_slug',
    'export_id',
  ];

  static const Duration _previewDebounceDuration = Duration(milliseconds: 250);

  final TextEditingController _destinationController = TextEditingController();

  String _format = 'md';
  String _markdownPreset = 'default';
  bool _includeFrontmatter = false;
  String _filenamePattern = 'title_slug';
  // AC-12: transcrição integral vem desmarcada por padrão.
  bool _includeTranscript = false;
  bool _includeTimestamps = true;
  bool _includeHighlights = true;
  bool _includeNotes = true;
  bool _busy = false;
  bool _previewInFlight = false;
  bool _saving = false;
  int _requestGeneration = 0;
  Timer? _previewDebounceTimer;
  String? _error;
  String? _saveStatus;
  String? _lastAutoSuggestedFilename;
  ExportResult? _result;
  List<int>? _downloadedBytes;
  String? _previewText;

  bool get _hasCollectionScope =>
      widget.collectionId != null && widget.collectionId!.trim().isNotEmpty;

  bool get _hasTagScope =>
      widget.tagIds != null &&
      widget.tagIds!.any((tag) => tag.trim().isNotEmpty);

  bool get _isMultiSourceScope =>
      _hasCollectionScope ||
      _hasTagScope ||
      (widget.scopeSourceIds != null && widget.scopeSourceIds!.length > 1) ||
      ((widget.sourceId == null || widget.sourceId!.trim().isEmpty) &&
          (widget.scopeSourceIds != null && widget.scopeSourceIds!.isNotEmpty));

  bool get _usesMarkdownOptions => _format == 'md' || _format == 'zip';

  String get _resolvedTitle {
    final explicit = widget.sourceTitle?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return LibraryExportScope(
      scopeSourceIds: widget.scopeSourceIds,
      collectionId: widget.collectionId,
      collectionName: widget.collectionName,
      tagIds: widget.tagIds,
      tagLabels: widget.tagLabels,
    ).displayTitle;
  }

  String _scopeSummaryText() {
    final parts = <String>[];
    if (_hasCollectionScope) {
      final colName = widget.collectionName?.trim();
      parts.add(
        colName != null && colName.isNotEmpty
            ? 'Coleção "$colName"'
            : 'Coleção selecionada',
      );
    }
    if (_hasTagScope) {
      final labels = (widget.tagLabels ?? widget.tagIds ?? const <String>[])
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .map((t) => t.startsWith('#') ? t : '#$t')
          .toList(growable: false);
      if (labels.isNotEmpty) {
        parts.add(
          labels.length == 1
              ? 'Tag ${labels.first}'
              : 'Tags ${labels.join(', ')}',
        );
      }
    }
    if (widget.scopeSourceIds != null && widget.scopeSourceIds!.isNotEmpty) {
      final count = widget.scopeSourceIds!.length;
      parts.add(
        count == 1 ? '1 fonte selecionada' : '$count fontes selecionadas',
      );
    }
    if (parts.isEmpty) {
      return 'Fonte: $_resolvedTitle';
    }
    return parts.join(' • ');
  }

  String? _decodePreviewIfText(ExportResult result, List<int> bytes) {
    if (result.format.toLowerCase() == 'zip') {
      return null;
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  @override
  void initState() {
    super.initState();
    _format = _isMultiSourceScope ? 'zip' : 'md';
    unawaited(_loadExportPreferences());
  }

  @override
  void dispose() {
    _cancelPendingPreviewDebounce();
    _destinationController.dispose();
    super.dispose();
  }

  Future<void> _loadExportPreferences() async {
    try {
      final settings = await widget.readingApi.getSettings();
      if (!mounted) return;
      final savedPreset = settings['export_markdown_preset']?.toString();
      final savedFrontmatter = settings['export_include_frontmatter'];
      final savedPattern = settings['export_filename_pattern']?.toString();
      setState(() {
        if (savedPreset != null &&
            _markdownPresets.any((entry) => entry.$1 == savedPreset)) {
          _markdownPreset = savedPreset;
        }
        if (savedFrontmatter is bool) {
          _includeFrontmatter = savedFrontmatter;
        } else if (_markdownPreset == 'obsidian' ||
            _markdownPreset == 'logseq') {
          _includeFrontmatter = true;
        }
        if (savedPattern != null &&
            _filenamePatternKeys.contains(savedPattern)) {
          _filenamePattern = savedPattern;
        }
      });
    } catch (_) {
      // Mantém padrões locais caso configurações não estejam disponíveis.
    }
  }

  Future<void> _persistExportPreferences() async {
    try {
      await widget.readingApi.patchSettings(<String, dynamic>{
        'export_markdown_preset': _markdownPreset,
        'export_include_frontmatter': _includeFrontmatter,
        'export_filename_pattern': _filenamePattern,
      });
    } catch (_) {
      // Persistência de preferência é best-effort e não bloqueia a exportação.
    }
  }

  void _cancelPendingPreviewDebounce() {
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = null;
  }

  void _invalidatePreview() {
    _cancelPendingPreviewDebounce();
    _requestGeneration += 1;
    _result = null;
    _downloadedBytes = null;
    _previewText = null;
    _saveStatus = null;
    _error = null;
    _busy = false;
    _previewInFlight = false;
  }

  void _scheduleDebouncedPreview() {
    _cancelPendingPreviewDebounce();
    _previewDebounceTimer = Timer(_previewDebounceDuration, () {
      _previewDebounceTimer = null;
      if (!mounted) return;
      unawaited(_generatePreview());
    });
  }

  void _applySuggestedFilename(ExportResult result) {
    final suggested = result.suggestedFilename?.trim();
    if (suggested == null || suggested.isEmpty) return;
    final current = _destinationController.text.trim();
    if (current.isEmpty || current == _lastAutoSuggestedFilename) {
      _destinationController.text = suggested;
      _lastAutoSuggestedFilename = suggested;
    }
  }

  Future<ExportResult> _requestExport() {
    final cleanSourceId = widget.sourceId?.trim();
    final hasSingleSource = cleanSourceId != null && cleanSourceId.isNotEmpty;
    return widget.readingApi.createExport(
      sourceId: hasSingleSource ? cleanSourceId : null,
      scopeSourceIds: widget.scopeSourceIds,
      collectionId: widget.collectionId,
      tagIds: widget.tagIds,
      format: _format,
      includeTranscript: _includeTranscript,
      includeTimestamps: _includeTimestamps,
      includeInsights: true,
      includeHighlights: _includeHighlights,
      includeNotes: _includeNotes,
      markdownPreset: _usesMarkdownOptions ? _markdownPreset : null,
      includeFrontmatter: _usesMarkdownOptions ? _includeFrontmatter : null,
      filenamePattern: _usesMarkdownOptions ? _filenamePattern : 'export_id',
    );
  }

  Future<void> _generatePreview() async {
    _cancelPendingPreviewDebounce();
    final generation = ++_requestGeneration;
    setState(() {
      _busy = true;
      _previewInFlight = true;
      _error = null;
      _saveStatus = null;
    });
    try {
      final result = await _requestExport();
      if (!mounted || generation != _requestGeneration) return;
      final isZip = result.format.toLowerCase() == 'zip';
      final List<int>? bytes = isZip
          ? null
          : await widget.readingApi.downloadExportBytes(result.exportId);
      if (!mounted || generation != _requestGeneration) return;
      final preview = bytes != null
          ? _decodePreviewIfText(result, bytes)
          : null;
      setState(() {
        _result = result;
        _downloadedBytes = bytes;
        _previewText = preview;
        _applySuggestedFilename(result);
        _busy = false;
        _previewInFlight = false;
      });
    } on ApiException catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.message;
        _busy = false;
        _previewInFlight = false;
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = 'Falha ao gerar exportação: $e';
        _busy = false;
        _previewInFlight = false;
      });
    }
  }

  void _onMarkdownOptionChanged(VoidCallback updateState) {
    final hadPreview =
        _result != null || _previewDebounceTimer != null || _previewInFlight;
    setState(() {
      updateState();
      _invalidatePreview();
    });
    unawaited(_persistExportPreferences());
    if (hadPreview) {
      _scheduleDebouncedPreview();
    }
  }

  void _onExportOptionChanged(VoidCallback updateState) {
    final hadPreview =
        _result != null || _previewDebounceTimer != null || _previewInFlight;
    setState(() {
      updateState();
      _invalidatePreview();
    });
    if (hadPreview) {
      _scheduleDebouncedPreview();
    }
  }

  Future<void> _copyMarkdownToClipboard() async {
    _cancelPendingPreviewDebounce();
    if (_previewText == null) {
      await _generatePreview();
    }
    final content = _previewText;
    if (!mounted || content == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: content));
      if (!mounted) return;
      setState(() {
        _error = null;
        _saveStatus = 'Markdown copiado para a área de transferência.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Não foi possível copiar para a área de transferência: $e';
      });
    }
  }

  PlatformFileService get _fileService =>
      widget.fileService ?? const DefaultPlatformFileService();

  String _mimeTypeForFormat(String format) {
    switch (format.toLowerCase()) {
      case 'md':
        return 'text/markdown';
      case 'zip':
        return 'application/zip';
      case 'json':
        return 'application/json';
      case 'srt':
        return 'application/x-subrip';
      default:
        return 'text/plain';
    }
  }

  String _fallbackSuggestedFilename() {
    final cleanId = widget.sourceId?.trim();
    if (cleanId != null && cleanId.isNotEmpty) {
      return 'destilador_$cleanId.$_format';
    }
    return 'destilador_lote.$_format';
  }

  Future<void> _downloadExportToFileOrThrow(
    String exportId,
    File destination,
  ) async {
    final downloaded = await widget.readingApi.downloadExportToFile(
      exportId,
      destination,
    );
    if (downloaded == null) {
      throw const ApiException(
        404,
        'EXPORT_NOT_FOUND',
        'Arquivo de exportação não encontrado no motor local.',
      );
    }
  }

  Future<void> _saveOrShareWithNativePicker() async {
    _cancelPendingPreviewDebounce();
    final generation = ++_requestGeneration;
    setState(() {
      _busy = true;
      _saving = true;
      _previewInFlight = false;
      _error = null;
      _saveStatus = null;
    });
    try {
      var result = _result;
      if (result == null) {
        result = await _requestExport();
        if (!mounted || generation != _requestGeneration) return;
        _result = result;
        _applySuggestedFilename(result);
      }
      final exportResult = result;
      final suggested =
          exportResult.suggestedFilename?.trim().isNotEmpty == true
          ? exportResult.suggestedFilename!.trim()
          : _fallbackSuggestedFilename();
      final mimeType = _mimeTypeForFormat(exportResult.format);
      final cachedBytes = _downloadedBytes;
      final String? savedPath;
      if (cachedBytes != null) {
        savedPath = await _fileService.saveOrShareExport(
          suggestedFilename: suggested,
          bytes: cachedBytes,
          mimeType: mimeType,
        );
      } else {
        savedPath = await _fileService.saveOrShareExportStream(
          suggestedFilename: suggested,
          mimeType: mimeType,
          writeToFile: (destination) =>
              _downloadExportToFileOrThrow(exportResult.exportId, destination),
          loadBytesFallback: () =>
              widget.readingApi.downloadExportBytes(exportResult.exportId),
        );
      }
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _busy = false;
        _saving = false;
        if (savedPath != null && savedPath.isNotEmpty) {
          _saveStatus = (Platform.isAndroid || Platform.isIOS)
              ? 'Exportação pronta para compartilhar ($suggested).'
              : 'Exportação salva em: $savedPath';
        }
      });
    } on ApiException catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.message;
        _busy = false;
        _saving = false;
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = 'Não foi possível salvar ou compartilhar a exportação: $e';
        _busy = false;
        _saving = false;
      });
    }
  }

  Future<void> _saveToLocalPath() async {
    _cancelPendingPreviewDebounce();
    final targetRaw = _destinationController.text.trim();
    if (targetRaw.isEmpty) {
      setState(() {
        _error = 'Informe um caminho local de destino antes de salvar.';
      });
      return;
    }

    final targetFile = File(targetRaw);
    if (await targetFile.exists()) {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Sobrescrever arquivo existente?'),
          content: Text(
            'O arquivo "$targetRaw" já existe. Deseja substituí-lo?',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Sobrescrever'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    final generation = ++_requestGeneration;
    setState(() {
      _busy = true;
      _saving = true;
      _previewInFlight = false;
      _error = null;
      _saveStatus = null;
    });

    try {
      var result = _result;
      if (result == null) {
        result = await _requestExport();
        if (!mounted || generation != _requestGeneration) return;
        _result = result;
      }

      final parent = targetFile.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      final tmpFile = File('${targetFile.path}.tmp');
      final int writtenBytes;
      try {
        final cachedBytes = _downloadedBytes;
        if (cachedBytes != null) {
          await tmpFile.writeAsBytes(cachedBytes, flush: true);
          writtenBytes = cachedBytes.length;
        } else {
          await _downloadExportToFileOrThrow(result.exportId, tmpFile);
          writtenBytes = await tmpFile.length();
        }
        await tmpFile.rename(targetFile.path);
      } catch (_) {
        try {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {}
        rethrow;
      }

      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _saveStatus =
            'Exportação salva em destino local ($writtenBytes bytes).';
        _busy = false;
        _saving = false;
      });
    } on ApiException catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.message;
        _busy = false;
        _saving = false;
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = 'Não foi possível salvar o arquivo local: $e';
        _busy = false;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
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
          'Exportar — $_resolvedTitle',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          children: <Widget>[
            if (_isMultiSourceScope) ...<Widget>[
              Card(
                key: const Key('export_scope_summary_card'),
                child: Padding(
                  padding: const EdgeInsets.all(DestiladorTokens.space4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.folder_zip_outlined,
                        color: palette.action,
                        size: 24,
                      ),
                      const SizedBox(width: DestiladorTokens.space3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Escopo da exportação',
                              style: textTheme.titleSmall,
                            ),
                            const SizedBox(height: DestiladorTokens.space1),
                            Text(
                              _scopeSummaryText(),
                              style: textTheme.bodyMedium?.copyWith(
                                color: palette.text,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: DestiladorTokens.space4),
            ],
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DestiladorTokens.space4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('Formato de saída', style: textTheme.titleMedium),
                    const SizedBox(height: DestiladorTokens.space2),
                    Wrap(
                      spacing: DestiladorTokens.space2,
                      runSpacing: DestiladorTokens.space2,
                      children: <Widget>[
                        for (final fmt in _formats)
                          ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: DestiladorTokens.minTouchTarget,
                              minWidth: DestiladorTokens.minTouchTarget,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: ChoiceChip(
                                label: Text(fmt.toUpperCase()),
                                selected: _format == fmt,
                                onSelected: _saving
                                    ? null
                                    : (_) => setState(() {
                                        _format = fmt;
                                        _invalidatePreview();
                                      }),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (_format == 'zip') ...<Widget>[
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'Empacota cada fonte em uma nota Markdown individual (.md) dentro de um único arquivo .zip.',
                        style: textTheme.bodySmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                    if (_usesMarkdownOptions) ...<Widget>[
                      const SizedBox(height: DestiladorTokens.space3),
                      Text('Preset Markdown', style: textTheme.titleSmall),
                      const SizedBox(height: DestiladorTokens.space2),
                      Wrap(
                        spacing: DestiladorTokens.space2,
                        runSpacing: DestiladorTokens.space2,
                        children: <Widget>[
                          for (final preset in _markdownPresets)
                            ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: DestiladorTokens.minTouchTarget,
                                minWidth: DestiladorTokens.minTouchTarget,
                              ),
                              child: Center(
                                widthFactor: 1.0,
                                child: ChoiceChip(
                                  label: Text(preset.$2),
                                  selected: _markdownPreset == preset.$1,
                                  onSelected: _saving
                                      ? null
                                      : (_) => _onMarkdownOptionChanged(() {
                                          _markdownPreset = preset.$1;
                                          _includeFrontmatter =
                                              preset.$1 == 'obsidian' ||
                                              preset.$1 == 'logseq';
                                        }),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _includeFrontmatter,
                        onChanged: _saving
                            ? null
                            : (val) => _onMarkdownOptionChanged(() {
                                _includeFrontmatter = val ?? false;
                              }),
                        title: const Text('Incluir frontmatter YAML'),
                        subtitle: const Text(
                          'Adiciona propriedades YAML no topo da nota para Obsidian e Logseq.',
                        ),
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'Padrão de nome do arquivo',
                        style: textTheme.titleSmall,
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Wrap(
                        spacing: DestiladorTokens.space2,
                        runSpacing: DestiladorTokens.space2,
                        children: <Widget>[
                          for (final pattern in _filenamePatternKeys)
                            ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: DestiladorTokens.minTouchTarget,
                                minWidth: DestiladorTokens.minTouchTarget,
                              ),
                              child: Center(
                                widthFactor: 1.0,
                                child: ChoiceChip(
                                  label: Text(
                                    formatExportFilenamePatternLabel(pattern),
                                  ),
                                  selected: _filenamePattern == pattern,
                                  onSelected: _saving
                                      ? null
                                      : (_) => _onMarkdownOptionChanged(() {
                                          _filenamePattern = pattern;
                                        }),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (_format == 'srt') ...<Widget>[
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'Nota: o formato SRT exporta apenas as legendas temporizadas da transcrição.',
                        style: textTheme.bodySmall?.copyWith(
                          color: palette.warning,
                        ),
                      ),
                    ],
                    const SizedBox(height: DestiladorTokens.space3),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _includeTranscript,
                      onChanged: _saving
                          ? null
                          : (val) => setState(() {
                              _includeTranscript = val ?? false;
                              _invalidatePreview();
                            }),
                      title: const Text('Incluir transcrição integral'),
                      subtitle: const Text(
                        'Desmarcado por padrão para manter a exportação objetiva.',
                      ),
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final timestampsTile = CheckboxListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _includeTimestamps,
                          onChanged: _saving
                              ? null
                              : (val) => setState(() {
                                  _includeTimestamps = val ?? true;
                                  _invalidatePreview();
                                }),
                          title: const Text('Incluir timestamps'),
                        );
                        if (_format == 'srt') {
                          return timestampsTile;
                        }
                        final highlightsTile = CheckboxListTile(
                          key: const Key('export_include_highlights_checkbox'),
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _includeHighlights,
                          onChanged: _saving
                              ? null
                              : (val) => _onExportOptionChanged(() {
                                  _includeHighlights = val ?? true;
                                }),
                          title: const Text('Incluir destaques manuais'),
                        );
                        final notesTile = CheckboxListTile(
                          key: const Key('export_include_notes_checkbox'),
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _includeNotes,
                          onChanged: _saving
                              ? null
                              : (val) => _onExportOptionChanged(() {
                                  _includeNotes = val ?? true;
                                }),
                          title: const Text('Incluir notas pessoais'),
                        );
                        if (constraints.maxWidth >= 600) {
                          return Row(
                            children: <Widget>[
                              Expanded(child: timestampsTile),
                              const SizedBox(width: DestiladorTokens.space2),
                              Expanded(child: highlightsTile),
                              const SizedBox(width: DestiladorTokens.space2),
                              Expanded(child: notesTile),
                            ],
                          );
                        }
                        return Column(
                          children: <Widget>[
                            timestampsTile,
                            highlightsTile,
                            notesTile,
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: DestiladorTokens.space4),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DestiladorTokens.space4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'Destino local escolhido',
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: DestiladorTokens.space2),
                    TextField(
                      controller: _destinationController,
                      decoration: InputDecoration(
                        labelText: 'Caminho local do arquivo',
                        hintText:
                            'Ex.: ${_result?.suggestedFilename ?? 'C:\\MeusDocumentos\\saida.$_format'}',
                      ),
                    ),
                    const SizedBox(height: DestiladorTokens.space3),
                    Wrap(
                      spacing: DestiladorTokens.space2,
                      runSpacing: DestiladorTokens.space2,
                      children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _generatePreview,
                          icon: const Icon(Icons.visibility_outlined, size: 18),
                          label: const Text('Gerar prévia'),
                        ),
                        if (_format == 'md')
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _copyMarkdownToClipboard,
                            icon: const Icon(Icons.copy_outlined, size: 18),
                            label: const Text('Copiar Markdown'),
                          ),
                        FilledButton.icon(
                          key: const Key('export_native_save_share_button'),
                          onPressed: _busy
                              ? null
                              : _saveOrShareWithNativePicker,
                          icon: Icon(
                            (Platform.isAndroid || Platform.isIOS)
                                ? Icons.share_outlined
                                : Icons.save_alt_outlined,
                            size: 18,
                          ),
                          label: Text(
                            (Platform.isAndroid || Platform.isIOS)
                                ? 'Compartilhar arquivo'
                                : 'Salvar como…',
                          ),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _busy ? null : _saveToLocalPath,
                          icon: const Icon(Icons.save_outlined, size: 18),
                          label: const Text('Salvar exportação'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (_busy) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              const LinearProgressIndicator(),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              Text(
                _error!,
                style: textTheme.bodyMedium?.copyWith(color: palette.danger),
              ),
            ],
            if (_saveStatus != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              Text(
                _saveStatus!,
                style: textTheme.bodyMedium?.copyWith(color: palette.action),
              ),
            ],
            if (_result != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space4),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(DestiladorTokens.space4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _result!.format.toLowerCase() == 'zip'
                            ? 'Conteúdo do arquivo ZIP'
                            : 'Prévia real',
                        style: textTheme.titleMedium,
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'Formato: ${_result!.format.toUpperCase()} • '
                        '${_result!.sourceCount == 1 ? '1 fonte' : '${_result!.sourceCount} fontes'} • '
                        '${_result!.bytes} bytes',
                        style: textTheme.bodySmall?.copyWith(
                          fontFeatures: DestiladorTokens.tabularFigures,
                        ),
                      ),
                      if (_result!.suggestedFilename != null &&
                          _result!.suggestedFilename!.isNotEmpty)
                        Text(
                          'Arquivo sugerido: ${_result!.suggestedFilename}',
                          style: textTheme.bodySmall,
                        ),
                      if (_result!.subtitleOrigin != null &&
                          _result!.subtitleOrigin!.isNotEmpty)
                        Text(
                          'Origem da legenda: ${_result!.subtitleOrigin}',
                          style: textTheme.bodySmall?.copyWith(
                            color: palette.warning,
                          ),
                        ),
                      ExpansionTile(
                        key: const Key('export_technical_details'),
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(
                          top: DestiladorTokens.space1,
                        ),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        initiallyExpanded: false,
                        title: Text(
                          'Detalhes técnicos',
                          style: textTheme.labelMedium?.copyWith(
                            color: palette.textSecondary,
                          ),
                        ),
                        children: <Widget>[
                          Align(
                            alignment: Alignment.centerLeft,
                            child: SelectableText(
                              'SHA-256: ${_result!.contentHash}',
                              style: textTheme.bodySmall?.copyWith(
                                fontFeatures: DestiladorTokens.tabularFigures,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: DestiladorTokens.space3),
                      if (_result!.format.toLowerCase() == 'zip')
                        Container(
                          key: const Key('export_zip_entries_preview'),
                          width: double.infinity,
                          padding: const EdgeInsets.all(
                            DestiladorTokens.space3,
                          ),
                          decoration: BoxDecoration(
                            color: palette.bg,
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
                            border: Border.all(color: palette.border),
                          ),
                          child: _result!.archiveEntries.isEmpty
                              ? Text(
                                  'Arquivo ZIP pronto para salvar ou compartilhar.',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: palette.textSecondary,
                                  ),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      '${_result!.archiveEntries.length == 1 ? '1 nota Markdown incluída' : '${_result!.archiveEntries.length} notas Markdown incluídas'}:',
                                      style: textTheme.labelMedium?.copyWith(
                                        color: palette.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(
                                      height: DestiladorTokens.space2,
                                    ),
                                    for (final entry in _result!.archiveEntries)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 3,
                                        ),
                                        child: Row(
                                          children: <Widget>[
                                            Icon(
                                              Icons.description_outlined,
                                              size: 16,
                                              color: palette.action,
                                            ),
                                            const SizedBox(
                                              width: DestiladorTokens.space2,
                                            ),
                                            Expanded(
                                              child: Text(
                                                entry,
                                                style: textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: palette.text,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                        )
                      else
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(
                            DestiladorTokens.space3,
                          ),
                          decoration: BoxDecoration(
                            color: palette.bg,
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
                            border: Border.all(color: palette.border),
                          ),
                          child: SelectableText(
                            _previewText ?? '',
                            style: textTheme.bodySmall?.copyWith(
                              color: palette.text,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: DestiladorTokens.space4),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DestiladorTokens.space4),
                child: Text(
                  'Integrações externas (Lúmen / Segundamente) permanecem desativadas por padrão e exigem ativação manual nas Configurações.',
                  style: textTheme.bodySmall,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
