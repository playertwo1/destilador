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

/// Tela 09 — Exportação segura MD/TXT/JSON/SRT com prévia real e gravação em
/// destino local escolhido pelo usuário (sem exibir caminhos do servidor).
class ExportScreen extends StatefulWidget {
  const ExportScreen({
    super.key,
    required this.readingApi,
    required this.sourceId,
    required this.sourceTitle,
    this.onBack,
    this.fileService,
  });

  final DestiladorReadingApi readingApi;
  final String sourceId;
  final String sourceTitle;
  final VoidCallback? onBack;
  final PlatformFileService? fileService;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  static const List<String> _formats = <String>['md', 'txt', 'json', 'srt'];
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
  String? _error;
  String? _saveStatus;
  String? _lastAutoSuggestedFilename;
  ExportResult? _result;
  List<int>? _downloadedBytes;
  String? _previewText;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExportPreferences());
  }

  @override
  void dispose() {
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

  void _invalidatePreview() {
    _result = null;
    _downloadedBytes = null;
    _previewText = null;
    _saveStatus = null;
    _error = null;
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
    return widget.readingApi.createExport(
      sourceId: widget.sourceId,
      format: _format,
      includeTranscript: _includeTranscript,
      includeTimestamps: _includeTimestamps,
      includeInsights: true,
      includeHighlights: _includeHighlights,
      includeNotes: _includeNotes,
      markdownPreset: _format == 'md' ? _markdownPreset : null,
      includeFrontmatter: _format == 'md' ? _includeFrontmatter : null,
      filenamePattern: _format == 'md' ? _filenamePattern : 'export_id',
    );
  }

  Future<void> _generatePreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _saveStatus = null;
    });
    try {
      final result = await _requestExport();
      final bytes = await widget.readingApi.downloadExportBytes(
        result.exportId,
      );
      final preview = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      setState(() {
        _result = result;
        _downloadedBytes = bytes;
        _previewText = preview;
        _applySuggestedFilename(result);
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
        _error = 'Falha ao gerar exportação: $e';
        _busy = false;
      });
    }
  }

  void _onMarkdownOptionChanged(VoidCallback updateState) {
    final hadPreview = _previewText != null;
    setState(() {
      updateState();
      _invalidatePreview();
    });
    unawaited(_persistExportPreferences());
    if (hadPreview) {
      unawaited(_generatePreview());
    }
  }

  void _onExportOptionChanged(VoidCallback updateState) {
    final hadPreview = _previewText != null;
    setState(() {
      updateState();
      _invalidatePreview();
    });
    if (hadPreview) {
      unawaited(_generatePreview());
    }
  }

  Future<void> _copyMarkdownToClipboard() async {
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
      case 'json':
        return 'application/json';
      case 'srt':
        return 'application/x-subrip';
      default:
        return 'text/plain';
    }
  }

  Future<void> _saveOrShareWithNativePicker() async {
    setState(() {
      _busy = true;
      _error = null;
      _saveStatus = null;
    });
    try {
      if (_result == null || _downloadedBytes == null) {
        final result = await _requestExport();
        final bytes = await widget.readingApi.downloadExportBytes(
          result.exportId,
        );
        _result = result;
        _downloadedBytes = bytes;
        _previewText = utf8.decode(bytes, allowMalformed: true);
        _applySuggestedFilename(result);
      }
      final suggested = _result?.suggestedFilename?.trim().isNotEmpty == true
          ? _result!.suggestedFilename!.trim()
          : 'destilador_${widget.sourceId}.$_format';
      final savedPath = await _fileService.saveOrShareExport(
        suggestedFilename: suggested,
        bytes: _downloadedBytes!,
        mimeType: _mimeTypeForFormat(_format),
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (savedPath != null && savedPath.isNotEmpty) {
          _saveStatus = (Platform.isAndroid || Platform.isIOS)
              ? 'Exportação pronta para compartilhar ($suggested).'
              : 'Exportação salva em: $savedPath';
        }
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
        _error = 'Não foi possível salvar ou compartilhar a exportação: $e';
        _busy = false;
      });
    }
  }

  Future<void> _saveToLocalPath() async {
    final targetRaw = _destinationController.text.trim();
    if (targetRaw.isEmpty) {
      setState(() {
        _error = 'Informe um caminho local de destino antes de salvar.';
      });
      return;
    }

    final targetFile = File(targetRaw);
    if (targetFile.existsSync()) {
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

    setState(() {
      _busy = true;
      _error = null;
      _saveStatus = null;
    });

    try {
      if (_result == null || _downloadedBytes == null) {
        final result = await _requestExport();
        final bytes = await widget.readingApi.downloadExportBytes(
          result.exportId,
        );
        _result = result;
        _downloadedBytes = bytes;
        _previewText = utf8.decode(bytes, allowMalformed: true);
      }

      final parent = targetFile.parent;
      if (!parent.existsSync()) {
        parent.createSync(recursive: true);
      }
      final tmpFile = File('${targetFile.path}.tmp');
      tmpFile.writeAsBytesSync(_downloadedBytes!, flush: true);
      tmpFile.renameSync(targetFile.path);

      if (!mounted) return;
      setState(() {
        _saveStatus =
            'Exportação salva em destino local (${_downloadedBytes!.length} bytes).';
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
        _error = 'Não foi possível salvar o arquivo local: $e';
        _busy = false;
      });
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
          'Exportar — ${widget.sourceTitle}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(DestiladorTokens.space4),
          children: <Widget>[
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
                                onSelected: _busy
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
                    if (_format == 'md') ...<Widget>[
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
                                  onSelected: _busy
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
                        onChanged: _busy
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
                                  onSelected: _busy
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
                          color: DestiladorColors.warning,
                        ),
                      ),
                    ],
                    const SizedBox(height: DestiladorTokens.space3),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _includeTranscript,
                      onChanged: _busy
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
                          onChanged: _busy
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
                          onChanged: _busy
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
                          onChanged: _busy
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
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.danger,
                ),
              ),
            ],
            if (_saveStatus != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              Text(
                _saveStatus!,
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.action,
                ),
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
                      Text('Prévia real', style: textTheme.titleMedium),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'Formato: ${_result!.format.toUpperCase()} • ${_result!.bytes} bytes',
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
                          style: textTheme.bodySmall,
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
                      if (_result!.subtitleOrigin != null &&
                          _result!.subtitleOrigin!.isNotEmpty)
                        Text(
                          'Origem da legenda: ${_result!.subtitleOrigin}',
                          style: textTheme.bodySmall?.copyWith(
                            color: DestiladorColors.warning,
                          ),
                        ),
                      const SizedBox(height: DestiladorTokens.space3),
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
                        child: SelectableText(
                          _previewText ?? '',
                          style: textTheme.bodySmall?.copyWith(
                            color: DestiladorColors.text,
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
