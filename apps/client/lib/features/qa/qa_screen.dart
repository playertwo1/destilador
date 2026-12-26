import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/theme.dart';
import '../../shared/inline_error_banner.dart';

class _QaTurn {
  const _QaTurn({required this.question, required this.response});

  final String question;
  final QaResponse response;
}

/// Tela 08 — Consulta Citada (`design.md` e §6).
class QaScreen extends StatefulWidget {
  const QaScreen({
    super.key,
    required this.apiClient,
    required this.readingApi,
    required this.onOpenReference,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi readingApi;
  final void Function(
    String sourceId,
    String sourceTitle,
    String? segmentId,
    int startMs,
    int endMs,
  )
  onOpenReference;

  @override
  State<QaScreen> createState() => _QaScreenState();
}

class _QaScreenState extends State<QaScreen> {
  final TextEditingController _questionController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<SourceItem> _sources = const <SourceItem>[];
  List<CollectionItem> _collections = const <CollectionItem>[];
  List<TagItem> _tags = const <TagItem>[];
  Set<String> _selectedSourceIds = <String>{};
  String? _selectedCollectionId;
  Set<String> _selectedTagIds = <String>{};
  final List<_QaTurn> _history = <_QaTurn>[];

  String? _sessionId;
  bool _loadingSources = true;
  String? _sourcesError;
  bool _sending = false;
  String? _pendingQuestion;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  @override
  void dispose() {
    _questionController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _loadSources() async {
    if (mounted) {
      setState(() {
        _loadingSources = true;
        _sourcesError = null;
      });
    }
    try {
      final futures = <Future<Object>>[
        widget.apiClient.listSources(),
        if (widget.apiClient is DestiladorCollectionsApi) ...[
          (widget.apiClient as DestiladorCollectionsApi).listCollections(),
          (widget.apiClient as DestiladorCollectionsApi).listTags(),
        ],
      ];
      final results = await Future.wait<Object>(futures);
      if (!mounted) return;
      setState(() {
        _sources = results[0] as List<SourceItem>;
        if (results.length >= 3) {
          _collections = results[1] as List<CollectionItem>;
          _tags = results[2] as List<TagItem>;
        }
        _sourcesError = null;
        _loadingSources = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _sourcesError = e.message;
        _loadingSources = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sourcesError = 'Não foi possível carregar o escopo de fontes: $e';
        _loadingSources = false;
      });
    }
  }

  String get _scopeLabel {
    if (_selectedCollectionId != null && _selectedCollectionId!.isNotEmpty) {
      for (final c in _collections) {
        if (c.id == _selectedCollectionId) return 'Coleção: ${c.name}';
      }
      return 'Coleção selecionada';
    }
    if (_selectedTagIds.isNotEmpty) {
      if (_selectedTagIds.length == 1) {
        final id = _selectedTagIds.first;
        for (final t in _tags) {
          if (t.id == id) return 'Tag: #${t.name}';
        }
        return '1 tag selecionada';
      }
      return '${_selectedTagIds.length} tags selecionadas';
    }
    if (_selectedSourceIds.isEmpty) {
      return 'Toda a biblioteca';
    }
    if (_selectedSourceIds.length == 1) {
      final id = _selectedSourceIds.first;
      for (final s in _sources) {
        if (s.id == id) return s.title;
      }
      return '1 fonte selecionada';
    }
    return '${_selectedSourceIds.length} fontes selecionadas';
  }

  Future<void> _openScopeSelector() async {
    final tempSources = Set<String>.from(_selectedSourceIds);
    String? tempCollectionId = _selectedCollectionId;
    final tempTags = Set<String>.from(_selectedTagIds);

    final applied = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final isAll =
              tempCollectionId == null &&
              tempTags.isEmpty &&
              tempSources.isEmpty;
          return AlertDialog(
            title: const Text('Selecionar escopo da consulta'),
            content: SizedBox(
              width: 360,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CheckboxListTile(
                      key: const Key('qa_scope_all_option'),
                      value: isAll,
                      title: const Text('Toda a biblioteca'),
                      subtitle: const Text(
                        'Busca evidências em todas as fontes disponíveis.',
                      ),
                      onChanged: (checked) {
                        if (checked == true) {
                          setDialogState(() {
                            tempCollectionId = null;
                            tempTags.clear();
                            tempSources.clear();
                          });
                        }
                      },
                    ),
                    if (_collections.isNotEmpty) ...[
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Text(
                          'Coleções salvas',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ),
                      ..._collections.map((col) {
                        final selected = tempCollectionId == col.id;
                        return CheckboxListTile(
                          key: Key('qa_scope_collection_${col.id}'),
                          value: selected,
                          title: Text(col.name),
                          subtitle: Text('${col.sourceCount} fontes'),
                          onChanged: (checked) {
                            setDialogState(() {
                              if (checked == true) {
                                tempCollectionId = col.id;
                                tempTags.clear();
                                tempSources.clear();
                              } else {
                                tempCollectionId = null;
                              }
                            });
                          },
                        );
                      }),
                    ],
                    if (_tags.isNotEmpty) ...[
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Text(
                          'Tags',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ),
                      ..._tags.map((tag) {
                        final selected = tempTags.contains(tag.id);
                        return CheckboxListTile(
                          key: Key('qa_scope_tag_${tag.id}'),
                          value: selected,
                          title: Text('#${tag.name}'),
                          subtitle: Text('${tag.sourceCount} fontes'),
                          onChanged: (checked) {
                            setDialogState(() {
                              tempCollectionId = null;
                              tempSources.clear();
                              if (checked == true) {
                                tempTags.add(tag.id);
                              } else {
                                tempTags.remove(tag.id);
                              }
                            });
                          },
                        );
                      }),
                    ],
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Text(
                        'Fontes individuais',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    if (_loadingSources)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_sourcesError != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: InlineErrorBanner(
                          key: const Key('qa_scope_sources_error_banner'),
                          message: _sourcesError!,
                          retryButtonKey: const Key(
                            'qa_scope_sources_retry_button',
                          ),
                          onRetry: () async {
                            setDialogState(() {});
                            await _loadSources();
                            if (context.mounted) {
                              setDialogState(() {});
                            }
                          },
                        ),
                      )
                    else if (_sources.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('Nenhuma fonte cadastrada ainda.'),
                      )
                    else
                      ..._sources.map((source) {
                        final selected = tempSources.contains(source.id);
                        return CheckboxListTile(
                          key: Key('qa_scope_source_${source.id}'),
                          value: selected,
                          title: Text(source.title),
                          subtitle: Text(source.language.toUpperCase()),
                          onChanged: (checked) {
                            setDialogState(() {
                              tempCollectionId = null;
                              tempTags.clear();
                              if (checked == true) {
                                tempSources.add(source.id);
                              } else {
                                tempSources.remove(source.id);
                              }
                            });
                          },
                        );
                      }),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                key: const Key('qa_scope_apply_button'),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Aplicar'),
              ),
            ],
          );
        },
      ),
    );
    if (applied == true && mounted) {
      setState(() {
        _selectedCollectionId = tempCollectionId;
        _selectedTagIds = tempTags;
        _selectedSourceIds = tempSources;
      });
    }
  }

  Future<void> _sendQuestion() async {
    final question = _questionController.text.trim();
    if (question.isEmpty || _sending) return;

    setState(() {
      _sending = true;
      _pendingQuestion = question;
      _error = null;
    });
    _scrollToBottom();

    try {
      final res = await widget.readingApi.askQa(
        question: question,
        scopeSourceIds: _selectedSourceIds.isEmpty
            ? null
            : _selectedSourceIds.toList(growable: false),
        collectionId: _selectedCollectionId,
        tagIds: _selectedTagIds.isEmpty
            ? null
            : _selectedTagIds.toList(growable: false),
        sessionId: _sessionId,
      );
      if (!mounted) return;
      setState(() {
        _sessionId = res.sessionId.isNotEmpty ? res.sessionId : _sessionId;
        _history.add(_QaTurn(question: question, response: res));
        _questionController.clear();
        _pendingQuestion = null;
        _sending = false;
      });
      _scrollToBottom();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _pendingQuestion = null;
        _sending = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erro ao consultar biblioteca: $e';
        _pendingQuestion = null;
        _sending = false;
      });
    }
  }

  String _formatReferenceRange(QaReference ref) {
    if (ref.formattedRange.trim().isNotEmpty) {
      return ref.formattedRange.trim();
    }
    return '${formatDurationMs(ref.startMs)}–${formatDurationMs(ref.endMs)}';
  }

  String _buildCopyText(QaResponse response) {
    final buffer = StringBuffer(response.answer.trim());
    if (response.references.isNotEmpty) {
      buffer.writeln();
      buffer.writeln();
      buffer.writeln('Citações:');
      for (final ref in response.references) {
        final range = _formatReferenceRange(ref);
        buffer.writeln('[$range] ${ref.sourceTitle} — "${ref.quote}"');
      }
    }
    return buffer.toString();
  }

  Future<void> _copyWithCitations(QaResponse response) async {
    final text = _buildCopyText(response);
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Resposta copiada com citações.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.all(DestiladorTokens.space4),
            children: [
              Text('Consulta citada', style: textTheme.headlineMedium),
              const SizedBox(height: DestiladorTokens.space3),
              // Seletor de escopo sempre visível
              Container(
                key: const Key('qa_scope_bar'),
                padding: const EdgeInsets.all(DestiladorTokens.space3),
                decoration: BoxDecoration(
                  color: DestiladorColors.surface,
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusSm,
                  ),
                  border: Border.all(color: DestiladorColors.border),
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
                        const Icon(
                          Icons.filter_list,
                          size: 18,
                          color: DestiladorColors.action,
                        ),
                        const SizedBox(width: DestiladorTokens.space2),
                        Flexible(
                          child: Text(
                            'Escopo: $_scopeLabel',
                            style: textTheme.labelLarge,
                          ),
                        ),
                      ],
                    ),
                    OutlinedButton(
                      key: const Key('qa_scope_button'),
                      onPressed: _openScopeSelector,
                      child: const Text('Alterar escopo'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: DestiladorTokens.space4),
              if (_sourcesError != null) ...[
                InlineErrorBanner(
                  key: const Key('qa_sources_error_banner'),
                  message: _sourcesError!,
                  onRetry: _loadSources,
                  retryButtonKey: const Key('qa_sources_retry_button'),
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],
              if (_error != null) ...[
                InlineErrorBanner(
                  key: const Key('qa_error_banner'),
                  message: _error!,
                ),
                const SizedBox(height: DestiladorTokens.space3),
              ],
              if (_history.isEmpty && _pendingQuestion == null)
                Container(
                  key: const Key('qa_empty_state'),
                  padding: const EdgeInsets.all(DestiladorTokens.space6),
                  decoration: BoxDecoration(
                    color: DestiladorColors.surface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusLg,
                    ),
                    border: Border.all(color: DestiladorColors.border),
                  ),
                  child: Column(
                    children: [
                      const Icon(
                        Icons.question_answer_outlined,
                        size: 40,
                        color: DestiladorColors.textSecondary,
                      ),
                      const SizedBox(height: DestiladorTokens.space3),
                      Text(
                        'Faça uma pergunta com citações',
                        style: textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Text(
                        'As respostas mostram apenas trechos presentes no escopo '
                        'selecionado. Sem evidência suficiente, o app avisa sem '
                        'inventar citações.',
                        style: textTheme.bodySmall,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              else
                ...List<Widget>.generate(_history.length, (index) {
                  final turn = _history[index];
                  final isInsufficient =
                      turn.response.status.toLowerCase() ==
                      'insufficient_evidence';
                  return Padding(
                    padding: const EdgeInsets.only(
                      bottom: DestiladorTokens.space4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Pergunta do usuário
                        Container(
                          padding: const EdgeInsets.all(
                            DestiladorTokens.space3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A2D21),
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
                            border: Border.all(color: DestiladorColors.border),
                          ),
                          child: Text(
                            turn.question,
                            style: textTheme.bodyLarge,
                          ),
                        ),
                        const SizedBox(height: DestiladorTokens.space2),
                        // Resposta
                        if (isInsufficient)
                          _InsufficientEvidenceCard(
                            key: Key('qa_insufficient_card_$index'),
                            answer: turn.response.answer,
                          )
                        else
                          _AnsweredCard(
                            key: Key('qa_answered_card_$index'),
                            response: turn.response,
                            formatRange: _formatReferenceRange,
                            onCopy: () => _copyWithCitations(turn.response),
                            onOpenReference: widget.onOpenReference,
                          ),
                      ],
                    ),
                  );
                }),
              if (_pendingQuestion != null)
                Padding(
                  padding: const EdgeInsets.only(
                    bottom: DestiladorTokens.space4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        key: const Key('qa_pending_question'),
                        padding: const EdgeInsets.all(DestiladorTokens.space3),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A2D21),
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(color: DestiladorColors.border),
                        ),
                        child: Text(
                          _pendingQuestion!,
                          style: textTheme.bodyLarge,
                        ),
                      ),
                      const SizedBox(height: DestiladorTokens.space2),
                      Container(
                        key: const Key('qa_pending_progress'),
                        padding: const EdgeInsets.all(DestiladorTokens.space4),
                        decoration: BoxDecoration(
                          color: DestiladorColors.surface,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusLg,
                          ),
                          border: Border.all(color: DestiladorColors.border),
                        ),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: DestiladorColors.action,
                              ),
                            ),
                            const SizedBox(width: DestiladorTokens.space3),
                            Expanded(
                              child: Text(
                                'Buscando evidências no escopo selecionado…',
                                style: textTheme.bodyMedium?.copyWith(
                                  color: DestiladorColors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        // Barra de entrada de pergunta
        Container(
          padding: const EdgeInsets.all(DestiladorTokens.space3),
          decoration: const BoxDecoration(
            color: DestiladorColors.bg,
            border: Border(top: BorderSide(color: DestiladorColors.border)),
          ),
          child: SafeArea(
            top: false,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('qa_question_field'),
                    controller: _questionController,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendQuestion(),
                    decoration: const InputDecoration(
                      hintText: 'Pergunte sobre suas fontes…',
                    ),
                  ),
                ),
                const SizedBox(width: DestiladorTokens.space2),
                FilledButton.icon(
                  key: const Key('qa_send_button'),
                  onPressed: _sending ? null : _sendQuestion,
                  icon: _sending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: DestiladorColors.bg,
                          ),
                        )
                      : const Icon(Icons.send),
                  label: const Text('Enviar'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _InsufficientEvidenceCard extends StatelessWidget {
  const _InsufficientEvidenceCard({super.key, required this.answer});

  final String answer;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: const Color(0xFF2B2518),
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: DestiladorColors.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(Icons.info_outline, color: DestiladorColors.warning),
              Text(
                'Evidência insuficiente',
                style: textTheme.titleMedium?.copyWith(
                  color: DestiladorColors.warning,
                ),
              ),
            ],
          ),
          if (answer.trim().isNotEmpty) ...[
            const SizedBox(height: DestiladorTokens.space2),
            Text(answer, style: textTheme.bodyMedium),
          ],
          const SizedBox(height: DestiladorTokens.space2),
          Text(
            'Sugestão: reformule a pergunta com termos específicos ou amplie o '
            'escopo para toda a biblioteca.',
            style: textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _AnsweredCard extends StatelessWidget {
  const _AnsweredCard({
    super.key,
    required this.response,
    required this.formatRange,
    required this.onCopy,
    required this.onOpenReference,
  });

  final QaResponse response;
  final String Function(QaReference ref) formatRange;
  final VoidCallback onCopy;
  final void Function(
    String sourceId,
    String sourceTitle,
    String? segmentId,
    int startMs,
    int endMs,
  )
  onOpenReference;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: DestiladorColors.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: DestiladorColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(response.answer, style: textTheme.bodyLarge),
          if (response.references.isNotEmpty) ...[
            const SizedBox(height: DestiladorTokens.space3),
            Text(
              'Referências',
              style: textTheme.labelLarge?.copyWith(
                color: DestiladorColors.textSecondary,
              ),
            ),
            const SizedBox(height: DestiladorTokens.space2),
            ...List<Widget>.generate(response.references.length, (i) {
              final ref = response.references[i];
              final range = formatRange(ref);
              return Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
                child: Material(
                  color: const Color(0xFF16201A),
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusSm,
                  ),
                  child: InkWell(
                    key: Key('qa_ref_${ref.segmentId}_$i'),
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusSm,
                    ),
                    onTap: () => onOpenReference(
                      ref.sourceId,
                      ref.sourceTitle,
                      ref.segmentId,
                      ref.startMs,
                      ref.endMs,
                    ),
                    child: Container(
                      constraints: const BoxConstraints(
                        minHeight: DestiladorTokens.minTouchTarget,
                      ),
                      padding: const EdgeInsets.all(DestiladorTokens.space3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          DestiladorTokens.radiusSm,
                        ),
                        border: Border.all(color: DestiladorColors.border),
                      ),
                      child: Text(
                        '[$range] ${ref.sourceTitle} — "${ref.quote}"',
                        style: textTheme.bodyMedium?.copyWith(
                          color: DestiladorColors.action,
                          fontFeatures: DestiladorTokens.tabularFigures,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ],
          const SizedBox(height: DestiladorTokens.space2),
          OutlinedButton.icon(
            key: const Key('qa_copy_citations_button'),
            onPressed: onCopy,
            icon: const Icon(Icons.copy),
            label: const Text('Copiar com citações'),
          ),
        ],
      ),
    );
  }
}
