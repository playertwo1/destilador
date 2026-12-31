import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/platform_file_service.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';

enum ImportInputMode { file, url }

String _sanitizePermissionAndFallbackText(String raw) {
  final trimmed = raw.trim();
  if (trimmed == 'confirm_permission' ||
      trimmed.toLowerCase().contains('confirm_permission')) {
    return 'Confirme que você tem direito de processar esta fonte.';
  }
  if (trimmed == 'upload_file') {
    return 'Envie um arquivo de áudio ou vídeo local autorizado.';
  }
  if (trimmed == 'upload_subtitle') {
    return 'Ou importe a legenda em formato SRT ou VTT.';
  }
  var sanitized = trimmed
      .replaceAll(
        RegExp(r'\s*\((?:upload_file|upload_subtitle)\)', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'\bupload_file\s*/\s*upload_subtitle\b', caseSensitive: false),
        'arquivo local ou legenda SRT/VTT',
      )
      .replaceAll(
        RegExp(r'\bupload_file\b', caseSensitive: false),
        'arquivo local',
      )
      .replaceAll(
        RegExp(r'\bupload_subtitle\b', caseSensitive: false),
        'legenda SRT/VTT',
      );
  sanitized = sanitized.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  return sanitized;
}

/// Tela 02 — Importar (`design.md` e §6).
///
/// Suporta entrada única ou em lote (até 50 arquivos/legendas, URLs ou feeds
/// RSS), confirmação única de direito de uso, preflight por item, tratamento
/// de duplicatas e alternativa legal para URLs recusadas.
class ImportScreen extends StatefulWidget {
  const ImportScreen({
    super.key,
    required this.apiClient,
    required this.onImported,
    this.onBatchImported,
    this.onOpenExistingSource,
    this.onBack,
    this.fileService,
    this.initialUrl,
  });

  final DestiladorApiClient apiClient;
  final void Function(String sourceId, String title) onImported;
  final void Function(List<ImportedSourceRef> sources)? onBatchImported;
  final ValueChanged<String>? onOpenExistingSource;
  final VoidCallback? onBack;
  final PlatformFileService? fileService;
  final String? initialUrl;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  static const int _maxBatchItems = 50;
  static const List<String> _allowedExtensions = <String>[
    'mp3',
    'mp4',
    'm4a',
    'wav',
    'ogg',
    'flac',
    'webm',
    'mkv',
    'mov',
    'srt',
    'vtt',
    'pdf',
    'epub',
    'docx',
    'md',
    'txt',
  ];

  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _filePathController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _maxEpisodesController = TextEditingController(
    text: '10',
  );

  List<PickedLocalFile> _pickedFiles = const <PickedLocalFile>[];
  ImportInputMode _mode = ImportInputMode.file;
  String _language = 'pt-BR';
  bool _permissionConfirmed = false;
  bool _isChecking = false;
  bool _isSubmitting = false;

  PreflightResult? _preflight;
  BatchPreflightResult? _batchPreflight;
  BatchImportResult? _batchResult;
  String? _errorMessage;
  List<String> _rejectedAlternatives = const <String>[];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl?.trim();
    if (initial != null && initial.isNotEmpty) {
      _mode = ImportInputMode.url;
      _urlController.text = initial;
    }
  }

  @override
  void didUpdateWidget(covariant ImportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextUrl = widget.initialUrl?.trim();
    if (nextUrl != null &&
        nextUrl.isNotEmpty &&
        nextUrl != oldWidget.initialUrl?.trim()) {
      setState(() {
        _mode = ImportInputMode.url;
        _urlController.text = nextUrl;
        _preflight = null;
        _batchPreflight = null;
        _batchResult = null;
        _errorMessage = null;
      });
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _filePathController.dispose();
    _urlController.dispose();
    _maxEpisodesController.dispose();
    super.dispose();
  }

  PlatformFileService get _fileService =>
      widget.fileService ?? const DefaultPlatformFileService();

  Future<void> _pickLocalFiles() async {
    try {
      final picked = await _fileService.pickMediaFiles(
        allowedExtensions: _allowedExtensions,
      );
      if (!mounted || picked.isEmpty) return;
      final combined = <PickedLocalFile>[..._pickedFiles, ...picked];
      final syncedPaths = combined
          .map((f) => f.hasLocalPath ? f.path! : f.name)
          .join('\n');
      setState(() {
        _pickedFiles = combined;
        _filePathController.text = syncedPaths;
        _preflight = null;
        _batchPreflight = null;
        _batchResult = null;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Não foi possível abrir o seletor de arquivos: $e';
      });
    }
  }

  void _removePickedFileAt(int index) {
    if (index < 0 || index >= _pickedFiles.length) return;
    final updated = List<PickedLocalFile>.from(_pickedFiles)..removeAt(index);
    setState(() {
      _pickedFiles = updated;
      _filePathController.text = updated
          .map((f) => f.hasLocalPath ? f.path! : f.name)
          .join('\n');
      _preflight = null;
      _batchPreflight = null;
      _batchResult = null;
    });
  }

  void _switchMode(ImportInputMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _preflight = null;
      _batchPreflight = null;
      _batchResult = null;
      _errorMessage = null;
      _rejectedAlternatives = const <String>[];
    });
  }

  List<String> get _parsedEntries {
    final raw = _mode == ImportInputMode.file
        ? _filePathController.text
        : _urlController.text;
    return raw
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  bool get _isMultiEntry => _parsedEntries.length > 1;

  bool get _exceedsBatchLimit => _parsedEntries.length > _maxBatchItems;

  bool get _hasRssEntry =>
      _mode == ImportInputMode.url &&
      _parsedEntries.any((entry) => _inferKindFor(entry) == 'rss');

  int get _resolvedMaxEpisodes {
    final parsed = int.tryParse(_maxEpisodesController.text.trim()) ?? 10;
    return parsed.clamp(1, _maxBatchItems);
  }

  bool get _hasRequiredInput => _parsedEntries.isNotEmpty;

  bool get _canImport {
    if (!_permissionConfirmed || _isSubmitting || _isChecking) return false;
    if (!_hasRequiredInput || _exceedsBatchLimit) return false;
    if (!_isMultiEntry && _preflight != null && !_preflight!.supported) {
      return false;
    }
    if (_isMultiEntry &&
        _batchPreflight != null &&
        _batchPreflight!.supportedCount == 0) {
      return false;
    }
    return true;
  }

  String _resolvedTitle() {
    final typed = _titleController.text.trim();
    if (typed.isNotEmpty) return typed;
    if (_mode == ImportInputMode.file) {
      final path = _filePathController.text.trim();
      return path.isEmpty ? 'Sem título' : path.split(RegExp(r'[/\\]')).last;
    }
    final url = _urlController.text.trim();
    final uri = Uri.tryParse(url);
    return (uri != null && uri.host.isNotEmpty) ? uri.host : url;
  }

  String _inferKindFor(String entry) {
    final lower = entry.trim().toLowerCase();
    if (_mode == ImportInputMode.file) {
      if (lower.endsWith('.srt') || lower.endsWith('.vtt')) {
        return 'subtitle';
      }
      if (lower.endsWith('.pdf') ||
          lower.endsWith('.epub') ||
          lower.endsWith('.docx') ||
          lower.endsWith('.md') ||
          lower.endsWith('.txt')) {
        return 'document';
      }
      return 'media';
    }
    final parsedUri = Uri.tryParse(entry.trim());
    final host = (parsedUri?.host ?? '').toLowerCase();
    final isYoutubeHost =
        host == 'youtube.com' ||
        host == 'www.youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtu.be' ||
        host == 'www.youtu.be' ||
        host == 'youtube-nocookie.com' ||
        host == 'www.youtube-nocookie.com';
    final uriPath = parsedUri?.path.toLowerCase() ?? lower;
    if (isYoutubeHost && !uriPath.endsWith('.xml')) {
      return 'youtube';
    }
    if (lower.endsWith('.xml') ||
        lower.contains('rss') ||
        lower.contains('feed')) {
      return 'rss';
    }
    final path = uriPath;
    const mediaExts = <String>[
      '.mp3',
      '.mp4',
      '.m4a',
      '.wav',
      '.ogg',
      '.flac',
      '.webm',
      '.mkv',
      '.mov',
      '.srt',
      '.vtt',
    ];
    if (mediaExts.any(path.endsWith)) {
      return 'url';
    }
    if (lower.startsWith('https://') || lower.startsWith('http://')) {
      return 'article';
    }
    return 'url';
  }

  String _inferKind() {
    final entries = _parsedEntries;
    return _inferKindFor(entries.isEmpty ? '' : entries.first);
  }

  String _translatePermissionText(String raw) =>
      _sanitizePermissionAndFallbackText(raw);

  void _setPermissionConfirmed(bool confirmed) {
    setState(() {
      _permissionConfirmed = confirmed;
      if (confirmed) {
        if (_errorMessage != null &&
            (_errorMessage!.toLowerCase().contains('confirm_permission') ||
                _errorMessage ==
                    'Confirme que você tem direito de processar esta fonte.')) {
          _errorMessage = null;
        }
        if (_preflight != null && !_preflight!.supported) {
          final isPermissionBlock =
              _preflight!.warnings.any(
                (w) => w.toLowerCase().contains('confirm_permission'),
              ) ||
              _preflight!.alternatives.any(
                (a) => a.toLowerCase().contains('confirm_permission'),
              );
          if (isPermissionBlock) {
            _preflight = null;
            _rejectedAlternatives = const <String>[];
          }
        }
        if (_batchPreflight != null && _batchPreflight!.supportedCount == 0) {
          _batchPreflight = null;
        }
      }
    });
  }

  Future<void> _runPreflight() async {
    final entries = _parsedEntries;
    if (entries.isEmpty || _exceedsBatchLimit) return;

    setState(() {
      _isChecking = true;
      _errorMessage = null;
      _rejectedAlternatives = const <String>[];
      _preflight = null;
      _batchPreflight = null;
    });

    try {
      if (entries.length > 1) {
        final items = entries
            .map((entry) {
              final kind = _inferKindFor(entry);
              if (_mode == ImportInputMode.file) {
                return <String, dynamic>{
                  'kind': kind,
                  'filename': entry.split(RegExp(r'[/\\]')).last,
                };
              }
              return <String, dynamic>{'kind': kind, 'url': entry};
            })
            .toList(growable: false);

        final batchResult = await widget.apiClient.preflightBatch(
          items: items,
          language: _language,
          permissionConfirmed: _permissionConfirmed,
        );
        if (!mounted) return;
        final collectedAlternatives = <String>{};
        for (final item in batchResult.items) {
          if (!item.supported) {
            for (final alt in item.alternatives) {
              collectedAlternatives.add(_translatePermissionText(alt));
            }
          }
        }
        setState(() {
          _batchPreflight = batchResult;
          _isChecking = false;
          if (batchResult.unsupportedCount > 0) {
            _rejectedAlternatives = collectedAlternatives.isNotEmpty
                ? collectedAlternatives.toList(growable: false)
                : const <String>[
                    'Envie um arquivo de áudio ou vídeo local que você possui direito de uso.',
                    'Ou importe a legenda em formato SRT ou VTT.',
                  ];
          }
        });
        return;
      }

      final sizeBytes = _pickedFiles.length == 1
          ? _pickedFiles.first.sizeBytes
          : null;
      final result = await widget.apiClient.preflight(
        kind: _inferKind(),
        filename: _mode == ImportInputMode.file
            ? entries.first.split(RegExp(r'[/\\]')).last
            : null,
        sizeBytes: _mode == ImportInputMode.file ? sizeBytes : null,
        language: _language,
        permissionConfirmed: _permissionConfirmed,
        url: _mode == ImportInputMode.url ? entries.first : null,
      );
      if (!mounted) return;
      setState(() {
        _preflight = result;
        _isChecking = false;
        if (!result.supported) {
          _rejectedAlternatives = result.alternatives.isNotEmpty
              ? result.alternatives.map(_translatePermissionText).toList()
              : const <String>[
                  'Envie um arquivo de áudio ou vídeo local que você possui direito de uso.',
                  'Ou importe a legenda em formato SRT ou VTT.',
                ];
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isChecking = false;
        _errorMessage = _translatePermissionText(e.message);
        if (e.statusCode == 422 && _mode == ImportInputMode.url) {
          _rejectedAlternatives = const <String>[
            'Envie um arquivo de áudio ou vídeo local autorizado.',
            'Ou importe a legenda SRT/VTT diretamente.',
          ];
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isChecking = false;
        _errorMessage = 'Erro ao verificar entrada: $e';
      });
    }
  }

  void _finishWithBatchSources(List<ImportedSourceRef> sources) {
    if (sources.isEmpty) return;
    if (widget.onBatchImported != null) {
      widget.onBatchImported!(sources);
      return;
    }
    widget.onImported(sources.first.sourceId, sources.first.title);
  }

  Future<void> _submitImport() async {
    if (!_canImport) return;
    final entries = _parsedEntries;
    if (entries.isEmpty) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
      _batchResult = null;
      _rejectedAlternatives = const <String>[];
    });

    final useBatch = entries.length > 1 || _hasRssEntry;
    final title = _resolvedTitle();
    try {
      if (useBatch) {
        final BatchImportResult result;
        if (_mode == ImportInputMode.file) {
          final client = widget.apiClient;
          if (client is HttpDestiladorApiClient && _pickedFiles.isNotEmpty) {
            result = await client.uploadPickedFilesBatch(
              pickedFiles: _pickedFiles,
              language: _language,
              permissionConfirmed: _permissionConfirmed,
            );
          } else {
            result = await widget.apiClient.uploadFilesBatch(
              filePaths: entries,
              language: _language,
              permissionConfirmed: _permissionConfirmed,
            );
          }
        } else {
          final items = entries
              .map((entry) {
                final kind = _inferKindFor(entry);
                return <String, dynamic>{
                  'kind': kind,
                  'url': entry,
                  if (entries.length == 1 &&
                      _titleController.text.trim().isNotEmpty)
                    'title': _titleController.text.trim(),
                };
              })
              .toList(growable: false);
          result = await widget.apiClient.createUrlSourcesBatch(
            items: items,
            language: _language,
            permissionConfirmed: _permissionConfirmed,
            maxEpisodes: _resolvedMaxEpisodes,
            expandRss: true,
          );
        }
        if (!mounted) return;
        setState(() {
          _isSubmitting = false;
          _batchResult = result;
        });

        final created = result.createdSources;
        if (created.isNotEmpty &&
            result.duplicateCount == 0 &&
            result.errorCount == 0) {
          _finishWithBatchSources(created);
        }
        return;
      }

      if (_mode == ImportInputMode.file) {
        final picked = _pickedFiles.length == 1 ? _pickedFiles.first : null;
        final result = await widget.apiClient.uploadFile(
          filePath: picked?.path ?? entries.first,
          title: title,
          language: _language,
          permissionConfirmed: _permissionConfirmed,
          bytes: picked?.bytes,
          filename: picked?.name,
        );
        if (!mounted) return;
        setState(() => _isSubmitting = false);
        widget.onImported(result.sourceId, title);
      } else {
        final typedTitle = _titleController.text.trim();
        final source = await widget.apiClient.createUrlSource(
          kind: _inferKind(),
          url: entries.first,
          title: typedTitle.isEmpty ? null : typedTitle,
          language: _language,
          permissionConfirmed: _permissionConfirmed,
        );
        if (!mounted) return;
        setState(() => _isSubmitting = false);
        widget.onImported(
          source.id,
          source.title.isNotEmpty ? source.title : title,
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      if (e.isConflict) {
        await _showDuplicateDialog(e.existingSourceId, e.message);
        return;
      }
      setState(() {
        _errorMessage = _translatePermissionText(e.message);
        if (e.statusCode == 422 && _mode == ImportInputMode.url) {
          _rejectedAlternatives = const <String>[
            'Use o modo Arquivo para enviar um arquivo local autorizado.',
            'Ou importe uma legenda SRT/VTT UTF-8.',
          ];
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMessage = 'Falha ao importar conteúdo: $e';
      });
    }
  }

  Future<void> _showDuplicateDialog(
    String? existingSourceId,
    String message,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Fonte já cadastrada'),
        content: Text(
          message.isNotEmpty
              ? message
              : 'Este conteúdo já existe na sua biblioteca.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Fechar'),
          ),
          if (existingSourceId != null && existingSourceId.isNotEmpty)
            FilledButton(
              key: const Key('import_open_existing_button'),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onOpenExistingSource?.call(existingSourceId);
              },
              child: const Text('Abrir existente'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: DestiladorTokens.maxReadingWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (widget.onBack != null)
                    IconButton(
                      tooltip: 'Voltar',
                      onPressed: widget.onBack,
                      icon: const Icon(Icons.arrow_back),
                    ),
                  Expanded(
                    child: Text('Importar', style: textTheme.headlineMedium),
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                'Envie arquivos ou links (1 por linha, até 50) e confirme o direito de uso.',
                style: textTheme.bodyMedium?.copyWith(
                  color: palette.textSecondary,
                ),
              ),
              const SizedBox(height: DestiladorTokens.space3),

              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    key: const Key('import_mode_file'),
                    avatar: Icon(
                      Icons.description_outlined,
                      size: 18,
                      color: _mode == ImportInputMode.file
                          ? palette.action
                          : palette.textSecondary,
                    ),
                    label: const Text('Arquivo'),
                    selected: _mode == ImportInputMode.file,
                    onSelected: (_) => _switchMode(ImportInputMode.file),
                  ),
                  ChoiceChip(
                    key: const Key('import_mode_url'),
                    avatar: Icon(
                      Icons.link,
                      size: 18,
                      color: _mode == ImportInputMode.url
                          ? palette.action
                          : palette.textSecondary,
                    ),
                    label: const Text('Link da web'),
                    selected: _mode == ImportInputMode.url,
                    onSelected: (_) => _switchMode(ImportInputMode.url),
                  ),
                  if (_isMultiEntry)
                    Container(
                      key: const Key('import_batch_count_badge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: DestiladorTokens.space2,
                        vertical: DestiladorTokens.space1,
                      ),
                      decoration: BoxDecoration(
                        color: _exceedsBatchLimit
                            ? palette.dangerSurface
                            : palette.surface,
                        borderRadius: BorderRadius.circular(
                          DestiladorTokens.radiusSm,
                        ),
                        border: Border.all(
                          color: _exceedsBatchLimit
                              ? palette.danger
                              : palette.border,
                        ),
                      ),
                      child: Text(
                        _exceedsBatchLimit
                            ? '${_parsedEntries.length} itens (limite: $_maxBatchItems)'
                            : '${_parsedEntries.length} ${_parsedEntries.length == 1 ? 'item' : 'itens'} (máx. $_maxBatchItems)',
                        style: textTheme.bodySmall?.copyWith(
                          color: _exceedsBatchLimit
                              ? palette.danger
                              : palette.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space3),

              if (_mode == ImportInputMode.file) ...[
                Text(
                  'Arquivo de áudio, vídeo, legenda ou documento (PDF, EPUB, DOCX, MD, TXT)',
                  style: textTheme.labelLarge,
                ),
                const SizedBox(height: DestiladorTokens.space2),
                if (_pickedFiles.isNotEmpty) ...[
                  Wrap(
                    key: const Key('import_picked_files_list'),
                    spacing: DestiladorTokens.space2,
                    runSpacing: DestiladorTokens.space2,
                    children: [
                      for (var i = 0; i < _pickedFiles.length; i++)
                        InputChip(
                          key: Key('import_picked_file_$i'),
                          label: Text(
                            _pickedFiles[i].sizeBytes != null
                                ? '${_pickedFiles[i].name} (${formatByteSize(_pickedFiles[i].sizeBytes!)})'
                                : _pickedFiles[i].name,
                          ),
                          onDeleted: _isSubmitting
                              ? null
                              : () => _removePickedFileAt(i),
                        ),
                    ],
                  ),
                  const SizedBox(height: DestiladorTokens.space3),
                ],
                TextField(
                  key: const Key('import_file_path_field'),
                  controller: _filePathController,
                  minLines: 1,
                  maxLines: 6,
                  onChanged: (_) => setState(() {
                    _pickedFiles = const <PickedLocalFile>[];
                    _preflight = null;
                    _batchPreflight = null;
                    _batchResult = null;
                  }),
                  decoration: InputDecoration(
                    hintText: r'Ex.: relatorio.pdf, aula.mp3 ou legenda.srt',
                    suffixIcon: IconButton(
                      key: const Key('import_pick_files_button'),
                      tooltip: 'Selecionar arquivos',
                      onPressed: _isSubmitting ? null : _pickLocalFiles,
                      icon: const Icon(Icons.folder_open_outlined),
                    ),
                  ),
                ),
              ] else ...[
                Text(
                  'Link de artigo da web, YouTube, áudio, vídeo ou feed RSS',
                  style: textTheme.labelLarge,
                ),
                const SizedBox(height: DestiladorTokens.space2),
                TextField(
                  key: const Key('import_url_field'),
                  controller: _urlController,
                  keyboardType: TextInputType.multiline,
                  minLines: 1,
                  maxLines: 6,
                  onChanged: (_) => setState(() {
                    _preflight = null;
                    _batchPreflight = null;
                    _batchResult = null;
                    _rejectedAlternatives = const <String>[];
                  }),
                  decoration: const InputDecoration(
                    hintText: 'https://exemplo.com/artigo, https://www.youtube.com/watch?v=... ou .../feed.xml',
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space2),
                Row(
                  key: const Key('import_youtube_guidance'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.info_outline,
                        size: 16,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(width: DestiladorTokens.space2),
                    Expanded(
                      child: Text(
                        'YouTube: importa apenas legendas públicas de vídeos individuais (sem playlists ou download de mídia).',
                        style: textTheme.bodySmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_hasRssEntry) ...[
                  const SizedBox(height: DestiladorTokens.space3),
                  TextField(
                    key: const Key('import_max_episodes_field'),
                    controller: _maxEpisodesController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Máximo de episódios por feed RSS (1 a 50)',
                      hintText: '10',
                    ),
                  ),
                ],
              ],

              const SizedBox(height: DestiladorTokens.space3),
              LayoutBuilder(
                builder: (context, constraints) {
                  final languageField = DropdownButtonFormField<String>(
                    key: const Key('import_language_field'),
                    initialValue: _language,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Idioma principal',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'pt-BR',
                        child: Text(
                          'Português (pt-BR)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'en',
                        child: Text(
                          'Inglês (en)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'es',
                        child: Text(
                          'Espanhol (es)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) setState(() => _language = val);
                    },
                  );
                  if (_isMultiEntry) {
                    return languageField;
                  }
                  final titleField = TextField(
                    key: const Key('import_title_field'),
                    controller: _titleController,
                    decoration: const InputDecoration(
                      labelText: 'Título (opcional)',
                      hintText:
                          'Se vazio, usa o título do vídeo ou nome do arquivo',
                    ),
                  );
                  if (constraints.maxWidth >= 520) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: titleField),
                        const SizedBox(width: DestiladorTokens.space3),
                        Expanded(child: languageField),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      titleField,
                      const SizedBox(height: DestiladorTokens.space3),
                      languageField,
                    ],
                  );
                },
              ),
              const SizedBox(height: DestiladorTokens.space4),

              InkWell(
                borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
                onTap: () => _setPermissionConfirmed(!_permissionConfirmed),
                child: Container(
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(
                      color: _permissionConfirmed
                          ? palette.action
                          : palette.border,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Checkbox(
                        key: const Key('import_permission_checkbox'),
                        value: _permissionConfirmed,
                        onChanged: (val) =>
                            _setPermissionConfirmed(val ?? false),
                      ),
                      const SizedBox(width: DestiladorTokens.space2),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            'Confirmo que possuo direito de uso ou permissão '
                            'para processar este conteúdo localmente.',
                            style: textTheme.bodyMedium,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: DestiladorTokens.space4),

              if (_preflight != null) ...[
                _PreflightCard(result: _preflight!, language: _language),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              if (_batchPreflight != null) ...[
                _BatchPreflightCard(
                  result: _batchPreflight!,
                  onOpenExistingSource: widget.onOpenExistingSource,
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              if (_batchResult != null) ...[
                _BatchResultCard(
                  result: _batchResult!,
                  onOpenExistingSource: widget.onOpenExistingSource,
                  onContinueToLenses: _batchResult!.createdSources.isNotEmpty
                      ? () => _finishWithBatchSources(
                          _batchResult!.createdSources,
                        )
                      : null,
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              if (_rejectedAlternatives.isNotEmpty) ...[
                _RejectedUrlCard(
                  alternatives: _rejectedAlternatives,
                  onSwitchToFile: () => _switchMode(ImportInputMode.file),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              if (_errorMessage != null) ...[
                Container(
                  key: const Key('import_error_banner'),
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: palette.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: palette.danger),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.error_outline,
                          size: 18,
                          color: palette.danger,
                        ),
                      ),
                      const SizedBox(width: DestiladorTokens.space2),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: textTheme.bodyMedium?.copyWith(
                            color: palette.danger,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              Wrap(
                spacing: DestiladorTokens.space3,
                runSpacing: DestiladorTokens.space2,
                children: [
                  OutlinedButton.icon(
                    key: const Key('import_preflight_button'),
                    onPressed:
                        (_isChecking ||
                            !_hasRequiredInput ||
                            _exceedsBatchLimit)
                        ? null
                        : _runPreflight,
                    icon: _isChecking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined),
                    label: Text(_isMultiEntry ? 'Verificar lote' : 'Verificar'),
                  ),
                  FilledButton.icon(
                    key: const Key('import_submit_button'),
                    onPressed: _canImport ? _submitImport : null,
                    icon: _isSubmitting
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: palette.onAction,
                            ),
                          )
                        : const Icon(Icons.file_upload_outlined),
                    label: Text(
                      _isMultiEntry
                          ? 'Importar (${_parsedEntries.length})'
                          : 'Importar',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreflightCard extends StatelessWidget {
  const _PreflightCard({required this.result, required this.language});

  final PreflightResult result;
  final String language;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final borderColor = result.supported ? palette.action : palette.warning;

    return Container(
      key: const Key('import_preflight_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                result.supported
                    ? Icons.check_circle_outline
                    : Icons.warning_amber_rounded,
                color: borderColor,
              ),
              const SizedBox(width: DestiladorTokens.space2),
              Expanded(
                child: Text(
                  result.supported
                      ? 'Verificação concluída'
                      : 'Entrada não suportada automaticamente',
                  style: textTheme.titleMedium?.copyWith(color: borderColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space2),
          Wrap(
            spacing: DestiladorTokens.space4,
            runSpacing: DestiladorTokens.space1,
            children: [
              Text('Idioma: $language', style: textTheme.bodySmall),
              Text(
                result.requiresAsr
                    ? 'Transcrição automática: necessária'
                    : 'Transcrição automática: não necessária',
                style: textTheme.bodySmall,
              ),
              Text(
                'Custo estimado: US\$ ${result.estimatedCost.toStringAsFixed(2)}',
                style: textTheme.bodySmall?.copyWith(
                  fontFeatures: DestiladorTokens.tabularFigures,
                ),
              ),
            ],
          ),
          if (result.isRemote) ...[
            const SizedBox(height: DestiladorTokens.space2),
            Text(
              'Aviso: processamento envolve envio para serviço remoto.',
              style: textTheme.bodySmall?.copyWith(color: palette.warning),
            ),
          ],
          for (final warning in result.warnings) ...[
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              '• ${_sanitizePermissionAndFallbackText(warning)}',
              style: textTheme.bodySmall?.copyWith(color: palette.warning),
            ),
          ],
        ],
      ),
    );
  }
}

class _RejectedUrlCard extends StatelessWidget {
  const _RejectedUrlCard({
    required this.alternatives,
    required this.onSwitchToFile,
  });

  final List<String> alternatives;
  final VoidCallback onSwitchToFile;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    return Container(
      key: const Key('import_url_rejected_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.warningSurface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: palette.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Alternativa legal recomendada',
            style: textTheme.titleMedium?.copyWith(color: palette.warning),
          ),
          const SizedBox(height: DestiladorTokens.space2),
          for (final alt in alternatives) ...[
            Text('• $alt', style: textTheme.bodyMedium),
            const SizedBox(height: DestiladorTokens.space1),
          ],
          const SizedBox(height: DestiladorTokens.space2),
          OutlinedButton.icon(
            onPressed: onSwitchToFile,
            icon: const Icon(Icons.upload_file),
            label: const Text('Alternar para Arquivo'),
          ),
        ],
      ),
    );
  }
}

class _BatchPreflightCard extends StatelessWidget {
  const _BatchPreflightCard({required this.result, this.onOpenExistingSource});

  final BatchPreflightResult result;
  final ValueChanged<String>? onOpenExistingSource;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final hasIssues = result.unsupportedCount > 0 || result.duplicateCount > 0;
    final borderColor = hasIssues ? palette.warning : palette.action;

    return Container(
      key: const Key('import_batch_preflight_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Verificação do lote: ${result.supportedCount} prontos, '
            '${result.duplicateCount} duplicados, '
            '${result.unsupportedCount} recusados',
            style: textTheme.titleMedium?.copyWith(color: borderColor),
          ),
          const SizedBox(height: DestiladorTokens.space2),
          for (final item in result.items) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    !item.supported
                        ? Icons.error_outline
                        : item.duplicate
                        ? Icons.copy_all_outlined
                        : Icons.check_circle_outline,
                    size: 18,
                    color: !item.supported
                        ? palette.danger
                        : item.duplicate
                        ? palette.warning
                        : palette.action,
                  ),
                  const SizedBox(width: DestiladorTokens.space2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.displayLabel, style: textTheme.bodyMedium),
                        if (item.duplicate)
                          Text(
                            'Duplicata detectada',
                            style: textTheme.bodySmall?.copyWith(
                              color: palette.warning,
                            ),
                          ),
                        for (final warning in item.warnings)
                          Text(
                            '• ${_sanitizePermissionAndFallbackText(warning)}',
                            style: textTheme.bodySmall?.copyWith(
                              color: palette.warning,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (item.existingSourceId != null &&
                      item.existingSourceId!.isNotEmpty &&
                      onOpenExistingSource != null)
                    TextButton(
                      onPressed: () =>
                          onOpenExistingSource!(item.existingSourceId!),
                      child: const Text('Abrir existente'),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BatchResultCard extends StatelessWidget {
  const _BatchResultCard({
    required this.result,
    this.onOpenExistingSource,
    this.onContinueToLenses,
  });

  final BatchImportResult result;
  final ValueChanged<String>? onOpenExistingSource;
  final VoidCallback? onContinueToLenses;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);
    final hasWarnings = result.duplicateCount > 0 || result.errorCount > 0;
    final borderColor = hasWarnings ? palette.warning : palette.action;

    return Container(
      key: const Key('import_batch_result_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Resultado do lote: ${result.createdCount} criadas, '
            '${result.duplicateCount} duplicadas, '
            '${result.errorCount} erros',
            style: textTheme.titleMedium?.copyWith(color: borderColor),
          ),
          const SizedBox(height: DestiladorTokens.space2),
          for (final item in result.items) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    item.isCreated
                        ? Icons.check_circle_outline
                        : item.isDuplicate
                        ? Icons.copy_all_outlined
                        : Icons.error_outline,
                    size: 18,
                    color: item.isCreated
                        ? palette.action
                        : item.isDuplicate
                        ? palette.warning
                        : palette.danger,
                  ),
                  const SizedBox(width: DestiladorTokens.space2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.displayLabel, style: textTheme.bodyMedium),
                        if (item.errorMessage != null &&
                            item.errorMessage!.isNotEmpty)
                          Text(
                            _sanitizePermissionAndFallbackText(
                              item.errorMessage!,
                            ),
                            style: textTheme.bodySmall?.copyWith(
                              color: item.isError
                                  ? palette.danger
                                  : palette.warning,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (item.isDuplicate &&
                      item.existingSourceId != null &&
                      item.existingSourceId!.isNotEmpty &&
                      onOpenExistingSource != null)
                    TextButton(
                      key: Key('batch_open_existing_${item.existingSourceId}'),
                      onPressed: () =>
                          onOpenExistingSource!(item.existingSourceId!),
                      child: const Text('Abrir existente'),
                    ),
                ],
              ),
            ),
          ],
          if (onContinueToLenses != null) ...[
            const SizedBox(height: DestiladorTokens.space3),
            FilledButton.icon(
              key: const Key('import_continue_to_lenses_button'),
              onPressed: onContinueToLenses,
              icon: const Icon(Icons.arrow_forward),
              label: Text(
                'Continuar para lentes (${result.createdSources.length} '
                '${result.createdSources.length == 1 ? 'fonte' : 'fontes'})',
              ),
            ),
          ],
        ],
      ),
    );
  }
}
