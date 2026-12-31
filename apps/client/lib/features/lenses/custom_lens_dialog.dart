import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';

/// Limite máximo de caracteres das instruções de uma lente personalizada.
const int maxCustomLensPromptLength = 1000;

/// Padrões que indicam tentativa de execução de comandos/shell ou código ativo
/// nas instruções de uma lente personalizada.
final List<RegExp> _blockedInstructionPatterns = <RegExp>[
  RegExp(r'\brm\s+-rf\b', caseSensitive: false),
  RegExp(r'\b(bash|zsh|fish)\s+-c\b', caseSensitive: false),
  RegExp(r'\bsh\s+-c\b', caseSensitive: false),
  RegExp(r'\bpowershell(\.exe)?\b', caseSensitive: false),
  RegExp(r'\bcmd(\.exe)?\s*/c\b', caseSensitive: false),
  RegExp(r'\bsubprocess\b', caseSensitive: false),
  RegExp(r'\bos\.system\b', caseSensitive: false),
  RegExp(r'\b(eval|exec)\s*\(', caseSensitive: false),
  RegExp(r'\b(curl|wget)\s+https?://', caseSensitive: false),
  RegExp(r'\b(sudo|chmod|chown)\s+', caseSensitive: false),
  RegExp(r'\b(invoke-expression|iex)\s*\(?', caseSensitive: false),
  RegExp(r'\|\s*(sh|bash|powershell)\b', caseSensitive: false),
  RegExp(r'\$\([^)]+\)'),
  RegExp(
    r'`[^`]*(rm|sh|bash|curl|wget|powershell|cmd|python)[^`]*`',
    caseSensitive: false,
  ),
];

/// Valida as instruções de uma lente personalizada no lado do cliente.
///
/// Retorna a mensagem de erro ou `null` quando válido.
String? validateCustomLensInstructions(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    return 'Informe as instruções da lente.';
  }
  if (text.length > maxCustomLensPromptLength) {
    return 'As instruções devem ter no máximo $maxCustomLensPromptLength caracteres.';
  }
  for (final pattern in _blockedInstructionPatterns) {
    if (pattern.hasMatch(text)) {
      return 'Instruções não podem solicitar execução de comandos, shell ou código.';
    }
  }
  return null;
}

/// Valida a chave técnica da lente personalizada.
String? validateCustomLensKey(String raw) {
  final key = raw.trim();
  if (key.isEmpty) {
    return 'Informe uma chave única (ex.: seguranca_api).';
  }
  if (key.length < 2 || key.length > 64) {
    return 'A chave deve ter entre 2 e 64 caracteres.';
  }
  if (!RegExp(r'^[a-z][a-z0-9_-]*$').hasMatch(key)) {
    return 'Use apenas letras minúsculas, números, "_" ou "-", começando com letra.';
  }
  return null;
}

/// Diálogo para criação e edição de lente personalizada com validação e prévia do prompt.
class CustomLensDialog extends StatefulWidget {
  const CustomLensDialog({super.key, required this.api, this.existingLens});

  final DestiladorApiClient api;
  final LensItem? existingLens;

  @override
  State<CustomLensDialog> createState() => _CustomLensDialogState();
}

class _CustomLensDialogState extends State<CustomLensDialog> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _keyController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _promptController = TextEditingController();

  bool _submitting = false;
  bool _keyManuallyEdited = false;
  String? _submitError;

  bool get _isEditMode => widget.existingLens != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingLens;
    if (existing != null) {
      _titleController.text = existing.title;
      _keyController.text = existing.key;
      _descriptionController.text = existing.description;
      _promptController.text = existing.prompt;
      _keyManuallyEdited = true;
    }
    _titleController.addListener(_onTitleChanged);
    _keyController.addListener(_onFieldChanged);
    _descriptionController.addListener(_onFieldChanged);
    _promptController.addListener(_onFieldChanged);
  }

  void _onTitleChanged() {
    if (!_isEditMode && !_keyManuallyEdited) {
      final generated = _titleController.text.trim().isEmpty
          ? ''
          : generateLensKeyFromTitle(_titleController.text);
      if (_keyController.text != generated) {
        _keyController.text = generated;
      }
    }
    _onFieldChanged();
  }

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _titleController.dispose();
    _keyController.dispose();
    _descriptionController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  String _buildPromptPreview() {
    final title = _titleController.text.trim().isEmpty
        ? 'Nova lente'
        : _titleController.text.trim();
    final instructions = _promptController.text.trim().isEmpty
        ? 'Suas instruções aparecerão aqui.'
        : _promptController.text.trim();
    return 'Lente: $title\n'
        'Regras: responda apenas com evidências do conteúdo enviado; '
        'não execute comandos nem ferramentas.\n'
        'Instruções: $instructions';
  }

  Future<void> _submit() async {
    setState(() => _submitError = null);
    final valid = _formKey.currentState?.validate() ?? false;
    if (!valid) return;

    setState(() => _submitting = true);
    try {
      final existing = widget.existingLens;
      final LensItem result;
      if (existing != null) {
        final api = widget.api;
        if (api is! DestiladorCustomLensesApi) {
          if (!mounted) return;
          setState(() {
            _submitError = 'Edição de lentes não suportada por este cliente.';
            _submitting = false;
          });
          return;
        }
        result = await (api as DestiladorCustomLensesApi).updateCustomLens(
          existing.id,
          title: _titleController.text.trim(),
          description: _descriptionController.text.trim(),
          prompt: _promptController.text.trim(),
        );
      } else {
        result = await widget.api.createCustomLens(
          key: _keyController.text.trim(),
          title: _titleController.text.trim(),
          description: _descriptionController.text.trim(),
          prompt: _promptController.text.trim(),
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitError = e.message;
        _submitting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitError = _isEditMode
            ? 'Não foi possível atualizar a lente: $e'
            : 'Não foi possível criar a lente: $e';
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = DestiladorThemeColors.of(context);
    final promptLength = _promptController.text.length;

    return AlertDialog(
      title: Text(
        _isEditMode ? 'Editar lente personalizada' : 'Nova lente personalizada',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  _isEditMode
                      ? 'Atualize nome, descrição e instruções da lente. '
                            'Execução de comandos ou shell é bloqueada.'
                      : 'Crie uma lente própria com instruções delimitadas. '
                            'Execução de comandos ou shell é bloqueada.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: DestiladorTokens.space4),
                TextFormField(
                  key: const Key('custom_lens_title_field'),
                  controller: _titleController,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Nome da lente',
                    hintText: 'Ex.: Revisão de segurança',
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Informe o nome da lente.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: DestiladorTokens.space3),
                TextFormField(
                  key: const Key('custom_lens_key_field'),
                  controller: _keyController,
                  readOnly: _isEditMode,
                  enabled: !_submitting && !_isEditMode,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) => _keyManuallyEdited = true,
                  decoration: InputDecoration(
                    labelText: _isEditMode
                        ? 'Identificador (somente leitura)'
                        : 'Identificador (gerado automaticamente)',
                    hintText: 'Ex.: revisao_seguranca',
                  ),
                  validator: _isEditMode
                      ? null
                      : (value) => validateCustomLensKey(value ?? ''),
                ),
                const SizedBox(height: DestiladorTokens.space3),
                TextFormField(
                  key: const Key('custom_lens_description_field'),
                  controller: _descriptionController,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.next,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Descrição curta',
                    hintText: 'O que esta lente busca extrair.',
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Informe uma descrição curta.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: DestiladorTokens.space3),
                TextFormField(
                  key: const Key('custom_lens_prompt_field'),
                  controller: _promptController,
                  enabled: !_submitting,
                  maxLength: maxCustomLensPromptLength,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: 'Instruções',
                    hintText:
                        'Descreva critérios objetivos e formato esperado.',
                    counterText: '$promptLength/$maxCustomLensPromptLength',
                  ),
                  validator: (value) =>
                      validateCustomLensInstructions(value ?? ''),
                ),
                const SizedBox(height: DestiladorTokens.space3),
                Container(
                  key: const Key('custom_lens_preview'),
                  padding: const EdgeInsets.all(DestiladorTokens.space3),
                  decoration: BoxDecoration(
                    color: palette.bg,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.preview_outlined,
                            size: 16,
                            color: palette.textSecondary,
                          ),
                          const SizedBox(width: DestiladorTokens.space2),
                          Expanded(
                            child: Text(
                              'Prévia do prompt',
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        _buildPromptPreview(),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.text,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_submitError != null) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space3),
                  Container(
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
                      children: <Widget>[
                        Icon(
                          Icons.error_outline,
                          color: palette.danger,
                          size: 18,
                        ),
                        const SizedBox(width: DestiladorTokens.space2),
                        Expanded(
                          child: Text(
                            _submitError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: palette.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          key: const Key('custom_lens_submit_button'),
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: palette.onAction,
                  ),
                )
              : Text(_isEditMode ? 'Salvar alterações' : 'Salvar lente'),
        ),
      ],
    );
  }
}
