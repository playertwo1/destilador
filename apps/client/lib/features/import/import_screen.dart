import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/theme.dart';

enum ImportInputMode { file, url }

/// Tela 02 — Importar (`design.md` e §6).
///
/// Uma entrada por vez (Arquivo/Legenda ou URL/RSS), confirmação explícita de
/// direito de uso, preflight antes do envio, tratamento de duplicata 409 e
/// alternativa legal para URL recusada.
class ImportScreen extends StatefulWidget {
  const ImportScreen({
    super.key,
    required this.apiClient,
    required this.onImported,
    this.onOpenExistingSource,
    this.onBack,
  });

  final DestiladorApiClient apiClient;
  final void Function(String sourceId, String title) onImported;
  final ValueChanged<String>? onOpenExistingSource;
  final VoidCallback? onBack;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _filePathController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _sizeBytesController = TextEditingController();

  ImportInputMode _mode = ImportInputMode.file;
  String _language = 'pt-BR';
  bool _permissionConfirmed = false;
  bool _isChecking = false;
  bool _isSubmitting = false;

  PreflightResult? _preflight;
  String? _errorMessage;
  List<String> _rejectedAlternatives = const <String>[];

  @override
  void dispose() {
    _titleController.dispose();
    _filePathController.dispose();
    _urlController.dispose();
    _sizeBytesController.dispose();
    super.dispose();
  }

  void _switchMode(ImportInputMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _preflight = null;
      _errorMessage = null;
      _rejectedAlternatives = const <String>[];
    });
  }

  bool get _hasRequiredInput {
    final target = _mode == ImportInputMode.file
        ? _filePathController.text.trim()
        : _urlController.text.trim();
    return target.isNotEmpty;
  }

  bool get _canImport {
    if (!_permissionConfirmed || _isSubmitting || _isChecking) return false;
    if (!_hasRequiredInput) return false;
    if (_preflight != null && !_preflight!.supported) return false;
    return true;
  }

  String _resolvedTitle() {
    final typed = _titleController.text.trim();
    if (typed.isNotEmpty) return typed;
    if (_mode == ImportInputMode.file) {
      final path = _filePathController.text.trim();
      return path.isEmpty
          ? 'Sem título'
          : path.split(RegExp(r'[/\\]')).last;
    }
    final url = _urlController.text.trim();
    final uri = Uri.tryParse(url);
    return (uri != null && uri.host.isNotEmpty) ? uri.host : url;
  }

  String _inferKind() {
    if (_mode == ImportInputMode.file) {
      final lower = _filePathController.text.trim().toLowerCase();
      if (lower.endsWith('.srt') || lower.endsWith('.vtt')) {
        return 'subtitle';
      }
      return 'media';
    }
    final lower = _urlController.text.trim().toLowerCase();
    if (lower.endsWith('.xml') || lower.contains('rss') || lower.contains('feed')) {
      return 'rss';
    }
    return 'url';
  }

  String _translatePermissionText(String raw) {
    final trimmed = raw.trim();
    if (trimmed == 'confirm_permission' ||
        trimmed.toLowerCase().contains('confirm_permission')) {
      return 'Confirme que você tem direito de processar esta fonte.';
    }
    return trimmed;
  }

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
      }
    });
  }

  Future<void> _runPreflight() async {
    setState(() {
      _isChecking = true;
      _errorMessage = null;
      _rejectedAlternatives = const <String>[];
      _preflight = null;
    });

    try {
      final sizeBytes = int.tryParse(_sizeBytesController.text.trim());
      final result = await widget.apiClient.preflight(
        kind: _inferKind(),
        filename: _mode == ImportInputMode.file
            ? _filePathController.text.trim().split(RegExp(r'[/\\]')).last
            : null,
        sizeBytes: _mode == ImportInputMode.file ? sizeBytes : null,
        language: _language,
        permissionConfirmed: _permissionConfirmed,
        url: _mode == ImportInputMode.url ? _urlController.text.trim() : null,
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
        _errorMessage = 'Erro ao verificar preflight: $e';
      });
    }
  }

  Future<void> _submitImport() async {
    if (!_canImport) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
      _rejectedAlternatives = const <String>[];
    });

    final title = _resolvedTitle();
    try {
      if (_mode == ImportInputMode.file) {
        final result = await widget.apiClient.uploadFile(
          filePath: _filePathController.text.trim(),
          title: title,
          language: _language,
          permissionConfirmed: _permissionConfirmed,
        );
        if (!mounted) return;
        setState(() => _isSubmitting = false);
        widget.onImported(result.sourceId, title);
      } else {
        final source = await widget.apiClient.createUrlSource(
          kind: _inferKind(),
          url: _urlController.text.trim(),
          title: title,
          language: _language,
          permissionConfirmed: _permissionConfirmed,
        );
        if (!mounted) return;
        setState(() => _isSubmitting = false);
        widget.onImported(source.id, title);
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
            'Use o modo Arquivo / Legenda para enviar mídia local autorizada.',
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
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space2,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onBack != null)
                        IconButton(
                          tooltip: 'Voltar',
                          onPressed: widget.onBack,
                          icon: const Icon(Icons.arrow_back),
                        ),
                      Text('Importar', style: textTheme.headlineMedium),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space2),
              Text(
                'Envie uma entrada por vez e confirme que você possui direito '
                'de uso sobre o material.',
                style: textTheme.bodyMedium?.copyWith(
                  color: DestiladorColors.textSecondary,
                ),
              ),
              const SizedBox(height: DestiladorTokens.space4),

              Wrap(
                spacing: DestiladorTokens.space2,
                runSpacing: DestiladorTokens.space2,
                children: [
                  ChoiceChip(
                    key: const Key('import_mode_file'),
                    label: const Text('Arquivo / Legenda'),
                    selected: _mode == ImportInputMode.file,
                    onSelected: (_) => _switchMode(ImportInputMode.file),
                  ),
                  ChoiceChip(
                    key: const Key('import_mode_url'),
                    label: const Text('URL / RSS'),
                    selected: _mode == ImportInputMode.url,
                    onSelected: (_) => _switchMode(ImportInputMode.url),
                  ),
                ],
              ),
              const SizedBox(height: DestiladorTokens.space4),

              if (_mode == ImportInputMode.file) ...[
                TextField(
                  key: const Key('import_file_path_field'),
                  controller: _filePathController,
                  onChanged: (_) => setState(() => _preflight = null),
                  decoration: const InputDecoration(
                    labelText: 'Caminho do arquivo ou legenda (.mp3, .mp4, .wav, .srt, .vtt)',
                    hintText: r'C:\midia\aula-01.srt',
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space3),
                TextField(
                  key: const Key('import_size_bytes_field'),
                  controller: _sizeBytesController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Tamanho em bytes (opcional para preflight)',
                    hintText: 'Ex.: 2048000',
                  ),
                ),
              ] else ...[
                TextField(
                  key: const Key('import_url_field'),
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  onChanged: (_) => setState(() {
                    _preflight = null;
                    _rejectedAlternatives = const <String>[];
                  }),
                  decoration: const InputDecoration(
                    labelText: 'URL direta de áudio/vídeo ou feed RSS autorizado',
                    hintText: 'https://exemplo.com/podcast/feed.xml',
                  ),
                ),
              ],

              const SizedBox(height: DestiladorTokens.space3),
              TextField(
                key: const Key('import_title_field'),
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Título (opcional)',
                  hintText: 'Se vazio, usa o nome do arquivo ou domínio',
                ),
              ),
              const SizedBox(height: DestiladorTokens.space3),

              DropdownButtonFormField<String>(
                key: const Key('import_language_field'),
                initialValue: _language,
                decoration: const InputDecoration(labelText: 'Idioma principal'),
                items: const [
                  DropdownMenuItem(value: 'pt-BR', child: Text('Português (pt-BR)')),
                  DropdownMenuItem(value: 'en', child: Text('Inglês (en)')),
                  DropdownMenuItem(value: 'es', child: Text('Espanhol (es)')),
                ],
                onChanged: (val) {
                  if (val != null) setState(() => _language = val);
                },
              ),
              const SizedBox(height: DestiladorTokens.space4),

              InkWell(
                borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
                onTap: () => _setPermissionConfirmed(!_permissionConfirmed),
                child: Container(
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: DestiladorColors.surface,
                    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
                    border: Border.all(
                      color: _permissionConfirmed
                          ? DestiladorColors.action
                          : DestiladorColors.border,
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

              if (_rejectedAlternatives.isNotEmpty) ...[
                _RejectedUrlCard(
                  alternatives: _rejectedAlternatives,
                  onSwitchToFile: () => _switchMode(ImportInputMode.file),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],

              if (_errorMessage != null) ...[
                Container(
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2D1E1E),
                    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
                    border: Border.all(color: DestiladorColors.danger),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: textTheme.bodyMedium?.copyWith(
                      color: DestiladorColors.danger,
                    ),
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
                        (_isChecking || !_hasRequiredInput) ? null : _runPreflight,
                    icon: _isChecking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined),
                    label: const Text('Verificar (Preflight)'),
                  ),
                  FilledButton.icon(
                    key: const Key('import_submit_button'),
                    onPressed: _canImport ? _submitImport : null,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: DestiladorColors.bg,
                            ),
                          )
                        : const Icon(Icons.file_upload_outlined),
                    label: const Text('Importar'),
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
    final borderColor = result.supported
        ? DestiladorColors.action
        : DestiladorColors.warning;

    return Container(
      key: const Key('import_preflight_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: DestiladorColors.surface,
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
                      ? 'Preflight aprovado'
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
                    ? 'Transcrição (ASR): necessária'
                    : 'Transcrição (ASR): não necessária',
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
              style: textTheme.bodySmall?.copyWith(
                color: DestiladorColors.warning,
              ),
            ),
          ],
          for (final warning in result.warnings) ...[
            const SizedBox(height: DestiladorTokens.space1),
            Text(
              '• ${warning.toLowerCase().contains('confirm_permission') ? 'Confirme que você tem direito de processar esta fonte.' : warning}',
              style: textTheme.bodySmall?.copyWith(
                color: DestiladorColors.warning,
              ),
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
    return Container(
      key: const Key('import_url_rejected_card'),
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: const Color(0xFF2B2418),
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
        border: Border.all(color: DestiladorColors.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Alternativa legal recomendada',
            style: textTheme.titleMedium?.copyWith(
              color: DestiladorColors.warning,
            ),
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
            label: const Text('Alternar para Arquivo / Legenda'),
          ),
        ],
      ),
    );
  }
}
