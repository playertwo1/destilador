import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/session_store.dart';
import '../../core/theme.dart';
import '../../core/ui_labels.dart';
import '../../shared/actionable_empty_state.dart';
import '../../shared/destructive_confirm_dialog.dart';
import 'custom_lens_dialog.dart';

/// Perfis de modelo disponíveis para seleção na Tela 03.
class _ModelProfileOption {
  const _ModelProfileOption({
    required this.id,
    required this.label,
    required this.description,
    this.isRemote = false,
  });

  final String id;
  final String label;
  final String description;
  final bool isRemote;
}

List<_ModelProfileOption> get _modelProfiles => <_ModelProfileOption>[
  const _ModelProfileOption(
    id: 'local_default',
    label: 'Local no computador (Padrão)',
    description: 'Execução local sem envio de dados para fora do dispositivo.',
  ),
  const _ModelProfileOption(
    id: 'ollama',
    label: 'Ollama (Local)',
    description: 'Usa o servidor Ollama configurado localmente.',
  ),
  if (!kReleaseMode)
    const _ModelProfileOption(
      id: 'mock',
      label: 'Simulação offline (desenvolvimento)',
      description: 'Gera resposta simulada para testes sem consumir modelo.',
    ),
  _ModelProfileOption(
    id: 'remote_openai',
    label: formatProviderProfileLabel('remote_openai'),
    description: 'Envia trechos da transcrição para provedor externo.',
    isRemote: true,
  ),
  _ModelProfileOption(
    id: 'remote_gemini',
    label: formatProviderProfileLabel('remote_gemini'),
    description: 'Envia trechos da transcrição para provedor externo.',
    isRemote: true,
  ),
];

/// Exemplos objetivos curtos caso a API não envie `example_short`.
const Map<String, String> _defaultLensExamples = <String, String>{
  'technical': 'Ex.: Validar argumentos contra schema antes de executar.',
  'tecnica': 'Ex.: Validar argumentos contra schema antes de executar.',
  'practical': 'Ex.: Passo a passo acionável com pré-requisitos claros.',
  'pratica': 'Ex.: Passo a passo acionável com pré-requisitos claros.',
  'knowledge': 'Ex.: Conceito central, definição e relação com o tema.',
  'conhecimento': 'Ex.: Conceito central, definição e relação com o tema.',
  'critical': 'Ex.: Apontar premissa sem prova ou lacuna argumentativa.',
  'critica': 'Ex.: Apontar premissa sem prova ou lacuna argumentativa.',
  'opportunities': 'Ex.: Ideia aplicável a produto, estudo ou automação.',
  'oportunidades': 'Ex.: Ideia aplicável a produto, estudo ou automação.',
};

/// Tela 03 — Seleção de lentes, objetivo, modelo e criação de lente personalizada.
class LensesScreen extends StatefulWidget {
  const LensesScreen({
    super.key,
    required this.api,
    this.readingApi,
    required this.stateStore,
    required this.sourceId,
    this.sourceTitle,
    this.batchSources,
    required this.onJobStarted,
    this.onBatchJobsStarted,
    this.onOpenSettings,
    this.onBack,
  });

  final DestiladorApiClient api;
  final DestiladorReadingApi? readingApi;
  final ClientStateStore stateStore;
  final String? sourceId;
  final String? sourceTitle;
  final List<ImportedSourceRef>? batchSources;
  final void Function(String jobId) onJobStarted;
  final void Function(List<String> jobIds)? onBatchJobsStarted;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onBack;

  @override
  State<LensesScreen> createState() => _LensesScreenState();
}

class _LensesScreenState extends State<LensesScreen> {
  final TextEditingController _objectiveController = TextEditingController();

  List<LensItem> _lenses = const <LensItem>[];
  final Set<String> _selectedLensIds = <String>{};
  String _modelProfile = 'local_default';
  bool _loading = true;
  bool _starting = false;
  bool _mutatingLens = false;
  bool _remoteEnabled = false;
  bool _remoteConsentLoaded = false;
  bool _enablingRemote = false;
  String? _loadError;
  String? _actionError;
  String? _pendingIdempotencyKey;
  String? _pendingAttemptSignature;

  List<String> get _effectiveSourceIds {
    final batch = widget.batchSources;
    if (batch != null && batch.isNotEmpty) {
      return batch
          .map((s) => s.sourceId.trim())
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
    }
    final single = widget.sourceId?.trim() ?? '';
    return single.isEmpty ? const <String>[] : <String>[single];
  }

  bool get _isBatch => _effectiveSourceIds.length > 1;

  bool get _hasValidSource => _effectiveSourceIds.isNotEmpty;

  bool get _needsRemoteConsent =>
      widget.readingApi != null &&
      _remoteConsentLoaded &&
      _activeProfile.isRemote &&
      !_remoteEnabled;

  bool get _canStart =>
      _hasValidSource &&
      _selectedLensIds.isNotEmpty &&
      !_starting &&
      !_needsRemoteConsent;

  _ModelProfileOption get _activeProfile => _modelProfiles.firstWhere(
    (p) => p.id == _modelProfile,
    orElse: () => _modelProfiles.first,
  );

  @override
  void initState() {
    super.initState();
    _loadLenses();
    _loadRemoteConsent();
  }

  Future<void> _loadRemoteConsent() async {
    final readingApi = widget.readingApi;
    if (readingApi == null) return;
    try {
      final settings = await readingApi.getSettings();
      if (!mounted) return;
      setState(() {
        _remoteEnabled = settings['remote_enabled'] == true;
        _remoteConsentLoaded = true;
      });
    } catch (_) {
      // Se /v1/settings não estiver disponível, não bloqueia o fluxo local.
    }
  }

  Future<void> _enableRemoteConsentInline() async {
    final readingApi = widget.readingApi;
    if (readingApi == null || _enablingRemote) return;
    setState(() {
      _enablingRemote = true;
      _actionError = null;
    });
    try {
      await readingApi.patchSettings(<String, dynamic>{'remote_enabled': true});
      if (!mounted) return;
      setState(() {
        _remoteEnabled = true;
        _remoteConsentLoaded = true;
        _enablingRemote = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = e.message;
        _enablingRemote = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = 'Não foi possível ativar provedores remotos: $e';
        _enablingRemote = false;
      });
    }
  }

  @override
  void dispose() {
    _objectiveController.dispose();
    super.dispose();
  }

  Future<void> _loadLenses() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final items = await widget.api.listLenses();
      if (!mounted) return;
      setState(() {
        _lenses = items.where((l) => l.enabled).toList(growable: false);
        _selectedLensIds.removeWhere(
          (id) => !_lenses.any((lens) => lens.id == id),
        );
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Não foi possível carregar as lentes: $e';
        _loading = false;
      });
    }
  }

  void _toggleLens(String lensId) {
    setState(() {
      _actionError = null;
      if (_selectedLensIds.contains(lensId)) {
        _selectedLensIds.remove(lensId);
      } else {
        _selectedLensIds.add(lensId);
      }
    });
  }

  DestiladorCustomLensesApi? get _customLensesApi {
    final api = widget.api;
    return api is DestiladorCustomLensesApi
        ? api as DestiladorCustomLensesApi
        : null;
  }

  Future<void> _openCreateCustomLensDialog() async {
    final created = await showDialog<LensItem>(
      context: context,
      builder: (_) => CustomLensDialog(api: widget.api),
    );
    if (created == null || !mounted) return;
    setState(() {
      _actionError = null;
      final replacedIds = _lenses
          .where((l) => l.key == created.key && l.id != created.id)
          .map((l) => l.id)
          .toSet();
      _selectedLensIds.removeAll(replacedIds);
      final filtered = _lenses
          .where((l) => !replacedIds.contains(l.id))
          .toList(growable: true);
      final existingIdx = filtered.indexWhere((l) => l.id == created.id);
      if (existingIdx >= 0) {
        filtered[existingIdx] = created;
      } else {
        filtered.add(created);
      }
      _lenses = List<LensItem>.unmodifiable(filtered);
      _selectedLensIds.add(created.id);
    });
  }

  Future<void> _openEditCustomLensDialog(LensItem lens) async {
    if (_starting || _mutatingLens) return;
    final updated = await showDialog<LensItem>(
      context: context,
      builder: (_) => CustomLensDialog(api: widget.api, existingLens: lens),
    );
    if (updated == null || !mounted) return;
    setState(() {
      _actionError = null;
      final wasSelected = _selectedLensIds.contains(lens.id);
      if (wasSelected && updated.id != lens.id) {
        _selectedLensIds
          ..remove(lens.id)
          ..add(updated.id);
      }
      _lenses = _lenses
          .map((item) => item.id == lens.id ? updated : item)
          .toList(growable: false);
    });
  }

  Future<void> _deleteCustomLens(LensItem lens) async {
    final customApi = _customLensesApi;
    if (customApi == null || _starting || _mutatingLens) return;

    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir lente personalizada?',
      itemLabel: lens.title,
      message:
          'A lente deixará de aparecer para novas destilações. '
          'Insights já gerados com ela permanecem preservados.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _mutatingLens = true;
      _actionError = null;
    });
    try {
      await customApi.deleteCustomLens(lens.id);
      if (!mounted) return;
      setState(() {
        _lenses = _lenses
            .where((item) => item.id != lens.id)
            .toList(growable: false);
        _selectedLensIds.remove(lens.id);
        _mutatingLens = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = e.message;
        _mutatingLens = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = 'Não foi possível excluir a lente: $e';
        _mutatingLens = false;
      });
    }
  }

  Future<void> _startDistill() async {
    if (!_canStart) return;
    setState(() {
      _starting = true;
      _actionError = null;
    });
    try {
      final sourceIds = _effectiveSourceIds;
      final objective = _objectiveController.text.trim();
      final selectedKeys =
          _lenses
              .where((l) => _selectedLensIds.contains(l.id))
              .map((l) => l.key)
              .toList()
            ..sort();
      final signature =
          '${sourceIds.join(",")}|${selectedKeys.join(",")}|$_modelProfile|$objective';
      if (_pendingIdempotencyKey == null ||
          _pendingAttemptSignature != signature) {
        _pendingAttemptSignature = signature;
        _pendingIdempotencyKey = _isBatch
            ? 'distill-batch-${sourceIds.length}-${selectedKeys.join(",")}-${DateTime.now().millisecondsSinceEpoch}'
            : 'distill-${sourceIds.first}-${selectedKeys.join(",")}-${DateTime.now().millisecondsSinceEpoch}';
      }
      if (_isBatch) {
        final batchResult = await widget.api.startDistillBatch(
          sourceIds: sourceIds,
          lensIds: _selectedLensIds.toList(growable: false),
          modelProfile: _modelProfile,
          objective: objective.isEmpty ? null : objective,
          idempotencyKey: _pendingIdempotencyKey,
        );
        _pendingIdempotencyKey = null;
        _pendingAttemptSignature = null;
        if (batchResult.jobIds.isEmpty) {
          if (!mounted) return;
          setState(() {
            _actionError = 'Nenhum job pôde ser enfileirado para este lote.';
            _starting = false;
          });
          return;
        }
        await widget.stateStore.saveActiveJobId(batchResult.jobIds.first);
        if (!mounted) return;
        setState(() => _starting = false);
        if (widget.onBatchJobsStarted != null) {
          widget.onBatchJobsStarted!(batchResult.jobIds);
        } else {
          widget.onJobStarted(batchResult.jobIds.first);
        }
        return;
      }

      final job = await widget.api.startDistill(
        sourceId: sourceIds.first,
        lensIds: _selectedLensIds.toList(growable: false),
        modelProfile: _modelProfile,
        objective: objective.isEmpty ? null : objective,
        idempotencyKey: _pendingIdempotencyKey,
      );
      _pendingIdempotencyKey = null;
      _pendingAttemptSignature = null;
      await widget.stateStore.saveActiveJobId(job.jobId);
      if (!mounted) return;
      setState(() => _starting = false);
      widget.onJobStarted(job.jobId);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = e.message;
        _starting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _actionError = 'Não foi possível iniciar a destilação: $e';
        _starting = false;
      });
    }
  }

  String _blockedReason() {
    if (!_hasValidSource) {
      return 'Selecione ou importe uma fonte antes de iniciar a destilação.';
    }
    if (_selectedLensIds.isEmpty) {
      return 'Selecione pelo menos uma lente para iniciar a destilação.';
    }
    if (_needsRemoteConsent) {
      return 'Ative o consentimento para provedores remotos antes de iniciar a destilação.';
    }
    return '';
  }

  String _exampleFor(LensItem lens) {
    if (lens.exampleShort.trim().isNotEmpty) return lens.exampleShort.trim();
    return _defaultLensExamples[lens.key.toLowerCase()] ??
        'Ex.: Destaca trechos verificáveis com intervalo de tempo.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(DestiladorTokens.space4),
              children: <Widget>[
                Row(
                  children: <Widget>[
                    if (widget.onBack != null)
                      IconButton(
                        key: const Key('lenses_back_button'),
                        tooltip: 'Voltar',
                        constraints: const BoxConstraints(
                          minWidth: DestiladorTokens.minTouchTarget,
                          minHeight: DestiladorTokens.minTouchTarget,
                        ),
                        onPressed: widget.onBack,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    Expanded(
                      child: Text(
                        'Lentes',
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space1),
                Text(
                  _isBatch
                      ? 'Lote: ${_effectiveSourceIds.length} fontes selecionadas'
                      : _hasValidSource
                      ? 'Fonte: ${widget.sourceTitle?.trim().isNotEmpty == true ? widget.sourceTitle!.trim() : widget.sourceId}'
                      : 'Nenhuma fonte selecionada.',
                  key: const Key('lenses_source_summary'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _hasValidSource
                        ? DestiladorThemeColors.of(context).textSecondary
                        : DestiladorThemeColors.of(context).warning,
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space4),
                Wrap(
                  spacing: DestiladorTokens.space2,
                  runSpacing: DestiladorTokens.space2,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      'Selecione uma ou mais lentes',
                      style: theme.textTheme.titleMedium,
                    ),
                    OutlinedButton.icon(
                      key: const Key('new_custom_lens_button'),
                      onPressed: _openCreateCustomLensDialog,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Nova lente personalizada'),
                    ),
                  ],
                ),
                const SizedBox(height: DestiladorTokens.space3),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: DestiladorTokens.space6,
                    ),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_loadError != null)
                  _buildLoadError(theme)
                else if (_lenses.isEmpty)
                  _buildEmptyLenses(theme)
                else
                  ..._lenses.map((lens) => _buildLensTile(theme, lens)),
                const SizedBox(height: DestiladorTokens.space4),
                TextField(
                  key: const Key('distill_objective_field'),
                  controller: _objectiveController,
                  enabled: !_starting,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Objetivo da destilação (opcional)',
                    hintText: 'Ex.: Focar em decisões arquiteturais e riscos.',
                  ),
                ),
                const SizedBox(height: DestiladorTokens.space4),
                _buildModelProfileSection(theme),
                if (_actionError != null) ...<Widget>[
                  const SizedBox(height: DestiladorTokens.space3),
                  Container(
                    padding: const EdgeInsets.all(DestiladorTokens.space3),
                    decoration: BoxDecoration(
                      color: DestiladorThemeColors.of(context).dangerSurface,
                      borderRadius: BorderRadius.circular(
                        DestiladorTokens.radiusSm,
                      ),
                      border: Border.all(
                        color: DestiladorThemeColors.of(context).danger,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.error_outline,
                          color: DestiladorThemeColors.of(context).danger,
                          size: 18,
                        ),
                        const SizedBox(width: DestiladorTokens.space2),
                        Expanded(
                          child: Text(
                            _actionError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: DestiladorThemeColors.of(context).text,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: DestiladorTokens.space4),
                if (!_canStart && !_starting)
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space2,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.info_outline,
                          size: 18,
                          color: DestiladorThemeColors.of(context).warning,
                        ),
                        const SizedBox(width: DestiladorTokens.space2),
                        Expanded(
                          child: Text(
                            _blockedReason(),
                            key: const Key('start_distill_blocked_reason'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: DestiladorThemeColors.of(context)
                                  .textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('start_distill_button'),
                    onPressed: _canStart ? _startDistill : null,
                    icon: _starting
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: DestiladorThemeColors.of(context).onAction,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      _starting
                          ? 'Iniciando...'
                          : _isBatch
                          ? 'Iniciar destilação (${_effectiveSourceIds.length} fontes)'
                          : 'Iniciar destilação',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadError(ThemeData theme) {
    final palette = DestiladorThemeColors.of(context);
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: palette.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.error_outline, color: palette.danger),
              const SizedBox(width: DestiladorTokens.space2),
              Expanded(
                child: Text(
                  'Falha ao carregar lentes',
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: DestiladorTokens.space2),
          Text(_loadError!, style: theme.textTheme.bodySmall),
          const SizedBox(height: DestiladorTokens.space3),
          OutlinedButton(
            onPressed: _loadLenses,
            child: const Text('Tentar novamente'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyLenses(ThemeData theme) {
    return ActionableEmptyState(
      key: const Key('lenses_empty_state'),
      icon: Icons.tune,
      title: 'Nenhuma lente disponível',
      message: 'Crie uma lente personalizada para começar a destilação.',
      actionLabel: 'Criar lente personalizada',
      actionIcon: Icons.add,
      actionButtonKey: const Key('empty_create_custom_lens_button'),
      onAction: _openCreateCustomLensDialog,
    );
  }

  Widget _buildLensTile(ThemeData theme, LensItem lens) {
    final palette = DestiladorThemeColors.of(context);
    final selected = _selectedLensIds.contains(lens.id);
    final example = _exampleFor(lens);

    return Padding(
      padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
      child: Semantics(
        checked: selected,
        label: '${lens.title}. ${lens.description}',
        button: true,
        child: Material(
          color: selected ? palette.selectedSurface : palette.surface,
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
          child: InkWell(
            key: Key('lens_item_${lens.id}'),
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
            onTap: _starting ? null : () => _toggleLens(lens.id),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: DestiladorTokens.minTouchTarget,
              ),
              padding: const EdgeInsets.all(DestiladorTokens.space3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(DestiladorTokens.radiusMd),
                border: Border.all(
                  color: selected ? palette.action : palette.border,
                  width: selected ? 1.5 : 1,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: selected,
                      onChanged: _starting ? null : (_) => _toggleLens(lens.id),
                    ),
                  ),
                  const SizedBox(width: DestiladorTokens.space3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: DestiladorTokens.space2,
                          runSpacing: DestiladorTokens.space1,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            Text(
                              lens.title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                decoration: selected
                                    ? TextDecoration.underline
                                    : TextDecoration.none,
                                decorationColor: palette.action,
                              ),
                            ),
                            if (selected)
                              Text(
                                'Selecionada',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: palette.action,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: DestiladorTokens.space1),
                        Text(
                          lens.description,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: DestiladorTokens.space1),
                        Text(example, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                  if (lens.isCustom && _customLensesApi != null) ...<Widget>[
                    const SizedBox(width: DestiladorTokens.space2),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        IconButton(
                          key: Key('edit_lens_${lens.id}'),
                          tooltip: 'Editar lente',
                          constraints: const BoxConstraints(
                            minWidth: DestiladorTokens.minTouchTarget,
                            minHeight: DestiladorTokens.minTouchTarget,
                          ),
                          onPressed: (_starting || _mutatingLens)
                              ? null
                              : () => _openEditCustomLensDialog(lens),
                          icon: const Icon(Icons.edit_outlined, size: 20),
                        ),
                        IconButton(
                          key: Key('delete_lens_${lens.id}'),
                          tooltip: 'Excluir lente',
                          constraints: const BoxConstraints(
                            minWidth: DestiladorTokens.minTouchTarget,
                            minHeight: DestiladorTokens.minTouchTarget,
                          ),
                          onPressed: (_starting || _mutatingLens)
                              ? null
                              : () => _deleteCustomLens(lens),
                          icon: Icon(
                            Icons.delete_outline,
                            size: 20,
                            color: palette.danger,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModelProfileSection(ThemeData theme) {
    final active = _activeProfile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('Perfil de modelo', style: theme.textTheme.titleMedium),
        const SizedBox(height: DestiladorTokens.space2),
        DropdownButtonFormField<String>(
          key: const Key('model_profile_dropdown'),
          initialValue: _modelProfile,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Motor de extração'),
          items: _modelProfiles
              .map(
                (profile) => DropdownMenuItem<String>(
                  value: profile.id,
                  child: Text(profile.label, overflow: TextOverflow.ellipsis),
                ),
              )
              .toList(growable: false),
          onChanged: _starting
              ? null
              : (value) {
                  if (value != null) {
                    setState(() => _modelProfile = value);
                  }
                },
        ),
        const SizedBox(height: DestiladorTokens.space2),
        Text(active.description, style: theme.textTheme.bodySmall),
        if (active.isRemote) ...<Widget>[
          const SizedBox(height: DestiladorTokens.space2),
          Container(
            key: const Key('remote_profile_warning'),
            padding: const EdgeInsets.all(DestiladorTokens.space3),
            decoration: BoxDecoration(
              color: DestiladorThemeColors.of(context).warningSurface,
              borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
              border: Border.all(
                color: DestiladorThemeColors.of(context).warning,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  color: DestiladorThemeColors.of(context).warning,
                  size: 18,
                ),
                const SizedBox(width: DestiladorTokens.space2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Aviso de privacidade: este perfil é remoto e envia trechos '
                        'da transcrição para fora do dispositivo. Exige consentimento '
                        'explícito.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: DestiladorThemeColors.of(context).text,
                        ),
                      ),
                      if (_needsRemoteConsent) ...<Widget>[
                        const SizedBox(height: DestiladorTokens.space2),
                        Wrap(
                          key: const Key('lenses_remote_consent_card'),
                          spacing: DestiladorTokens.space2,
                          runSpacing: DestiladorTokens.space2,
                          children: <Widget>[
                            FilledButton.icon(
                              key: const Key('lenses_enable_remote_button'),
                              onPressed: _enablingRemote
                                  ? null
                                  : _enableRemoteConsentInline,
                              icon: const Icon(
                                Icons.check_circle_outline,
                                size: 18,
                              ),
                              label: Text(
                                _enablingRemote
                                    ? 'Ativando…'
                                    : 'Permitir provedores remotos',
                              ),
                            ),
                            if (widget.onOpenSettings != null)
                              OutlinedButton(
                                key: const Key('lenses_open_settings_button'),
                                onPressed: widget.onOpenSettings,
                                child: const Text('Abrir Ajustes'),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
