import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';

/// Tela 09 — Exportação segura MD/TXT/JSON/SRT com prévia real e gravação em
/// destino local escolhido pelo usuário (sem exibir caminhos do servidor).
class ExportScreen extends StatefulWidget {
  const ExportScreen({
    super.key,
    required this.readingApi,
    required this.sourceId,
    required this.sourceTitle,
    this.onBack,
  });

  final DestiladorReadingApi readingApi;
  final String sourceId;
  final String sourceTitle;
  final VoidCallback? onBack;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  static const List<String> _formats = <String>['md', 'txt', 'json', 'srt'];

  final TextEditingController _destinationController = TextEditingController();

  String _format = 'md';
  // AC-12: transcrição integral vem desmarcada por padrão.
  bool _includeTranscript = false;
  bool _includeTimestamps = true;
  bool _busy = false;
  String? _error;
  String? _saveStatus;
  ExportResult? _result;
  List<int>? _downloadedBytes;
  String? _previewText;

  @override
  void dispose() {
    _destinationController.dispose();
    super.dispose();
  }

  void _invalidatePreview() {
    _result = null;
    _downloadedBytes = null;
    _previewText = null;
    _saveStatus = null;
    _error = null;
  }

  Future<void> _generatePreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _saveStatus = null;
    });
    try {
      final result = await widget.readingApi.createExport(
        sourceId: widget.sourceId,
        format: _format,
        includeTranscript: _includeTranscript,
        includeTimestamps: _includeTimestamps,
        includeInsights: true,
      );
      final bytes = await widget.readingApi.downloadExportBytes(result.exportId);
      final preview = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      setState(() {
        _result = result;
        _downloadedBytes = bytes;
        _previewText = preview;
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
        final result = await widget.readingApi.createExport(
          sourceId: widget.sourceId,
          format: _format,
          includeTranscript: _includeTranscript,
          includeTimestamps: _includeTimestamps,
          includeInsights: true,
        );
        final bytes =
            await widget.readingApi.downloadExportBytes(result.exportId);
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
                    CheckboxListTile(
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
                        hintText: 'Ex.: C:\\MeusDocumentos\\saida.$_format',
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
                        FilledButton.icon(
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
                      Text(
                        'SHA-256: ${_result!.contentHash}',
                        style: textTheme.bodySmall,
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
                          borderRadius:
                              BorderRadius.circular(DestiladorTokens.radiusSm),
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
