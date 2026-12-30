import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client.dart';
import '../../core/api_client_pr08.dart';
import '../../core/models.dart';
import '../../core/models_pr08.dart';
import '../../core/session_store.dart';
import '../../core/theme.dart';
import '../../shared/destructive_confirm_dialog.dart';
import '../../shared/inline_error_banner.dart';

class _QaTurn {
  const _QaTurn({required this.question, required this.response});

  final String question;
  final QaResponse response;
}

class _NoteTargetSource {
  const _NoteTargetSource({required this.id, required this.title});

  final String id;
  final String title;
}

/// Tela 08 — Consulta Citada (`design.md` e §6).
class QaScreen extends StatefulWidget {
  const QaScreen({
    super.key,
    required this.apiClient,
    required this.readingApi,
    required this.onOpenReference,
    this.stateStore,
  });

  final DestiladorApiClient apiClient;
  final DestiladorReadingApi readingApi;
  final ClientStateStore? stateStore;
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
  static const int _maxNoteLength = 10000;

  final List<_QaTurn> _history = <_QaTurn>[];
  final Set<String> _savingNoteTurns = <String>{};
  final Set<String> _savedNoteTurns = <String>{};
  bool _pickingNoteSource = false;

  List<QaSessionSummary> _sessions = const <QaSessionSummary>[];
  String? _sessionId;
  String? _sessionTitle;
  bool _loadingSessions = false;
  bool _loadingSources = true;
  String? _sourcesError;
  bool _sending = false;
  String? _pendingQuestion;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    await _loadSources();
    await _loadSessionsAndResume();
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

  void _applyRestoredScope(QaSessionScope scope) {
    final validSourceIds = _sources.map((s) => s.id).toSet();
    final validCollectionIds = _collections.map((c) => c.id).toSet();
    final validTagIds = _tags.map((t) => t.id).toSet();

    final restoredCollection =
        scope.collectionId != null &&
            (validCollectionIds.isEmpty ||
                validCollectionIds.contains(scope.collectionId))
        ? scope.collectionId
        : null;
    final restoredTags = scope.tagIds
        .where((id) => validTagIds.isEmpty || validTagIds.contains(id))
        .toSet();
    final restoredSources = scope.sourceIds
        .where((id) => validSourceIds.isEmpty || validSourceIds.contains(id))
        .toSet();

    _selectedCollectionId = restoredCollection;
    _selectedTagIds = restoredTags;
    _selectedSourceIds = restoredSources;
  }

  List<_QaTurn> _hydrateTurns(QaSessionDetail detail) {
    final turns = <_QaTurn>[];
    String? pendingUserQuestion;
    for (final msg in detail.messages) {
      final role = msg.role.toLowerCase();
      if (role == 'user') {
        pendingUserQuestion = msg.content;
      } else if (role == 'assistant') {
        final question = pendingUserQuestion ?? '';
        pendingUserQuestion = null;
        final status = (msg.status != null && msg.status!.isNotEmpty)
            ? msg.status!
            : (msg.citations.isEmpty ? 'insufficient_evidence' : 'answered');
        turns.add(
          _QaTurn(
            question: question,
            response: QaResponse(
              sessionId: detail.sessionId,
              messageId: msg.id,
              status: status,
              answer: msg.content,
              references: msg.citations,
              searchMode: 'lexical',
            ),
          ),
        );
      }
    }
    return turns;
  }

  Future<void> _loadSessionsAndResume() async {
    if (mounted) {
      setState(() => _loadingSessions = true);
    }
    try {
      final sessions = await widget.readingApi.listQaSessions(limit: 50);
      if (!mounted) return;
      final savedId = await widget.stateStore?.loadQaSessionId();
      if (!mounted) return;

      String? targetId;
      if (savedId != null && sessions.any((s) => s.sessionId == savedId)) {
        targetId = savedId;
      } else if (sessions.isNotEmpty) {
        targetId = sessions.first.sessionId;
      }

      setState(() {
        _sessions = sessions;
      });

      if (targetId != null) {
        await _selectSession(targetId, persist: targetId != savedId);
      } else {
        if (savedId != null) {
          unawaited(widget.stateStore?.saveQaSessionId(null));
        }
        if (mounted) {
          setState(() => _loadingSessions = false);
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingSessions = false);
    }
  }

  Future<void> _refreshSessionList() async {
    try {
      final sessions = await widget.readingApi.listQaSessions(limit: 50);
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        if (_sessionId != null) {
          for (final s in sessions) {
            if (s.sessionId == _sessionId) {
              _sessionTitle = s.title;
              break;
            }
          }
        }
      });
    } catch (_) {
      // Atualização em segundo plano não bloqueia a conversa atual.
    }
  }

  Future<void> _selectSession(String sessionId, {bool persist = true}) async {
    if (mounted) {
      setState(() {
        _loadingSessions = true;
        _error = null;
      });
    }
    try {
      final detail = await widget.readingApi.getQaSession(sessionId);
      if (!mounted) return;
      final hydrated = _hydrateTurns(detail);
      setState(() {
        _sessionId = detail.sessionId;
        _sessionTitle = detail.title;
        _history
          ..clear()
          ..addAll(hydrated);
        _savingNoteTurns.clear();
        _savedNoteTurns.clear();
        _applyRestoredScope(detail.scope);
        _loadingSessions = false;
      });
      if (persist) {
        unawaited(widget.stateStore?.saveQaSessionId(detail.sessionId));
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loadingSessions = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Não foi possível carregar a sessão: $e';
        _loadingSessions = false;
      });
    }
  }

  void _startNewSession() {
    setState(() {
      _sessionId = null;
      _sessionTitle = null;
      _history.clear();
      _savingNoteTurns.clear();
      _savedNoteTurns.clear();
      _error = null;
      _pendingQuestion = null;
    });
    unawaited(widget.stateStore?.saveQaSessionId(null));
  }

  Future<void> _deleteCurrentSession() async {
    final currentId = _sessionId;
    if (currentId == null) return;

    final confirmed = await showDestructiveConfirmDialog(
      context,
      title: 'Excluir conversa?',
      itemLabel: _sessionTitle ?? 'Conversa atual',
      message: 'Todas as perguntas e respostas desta sessão de Q&A serão removidas permanentemente.',
      confirmLabel: 'Excluir',
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _loadingSessions = true;
      _error = null;
    });
    try {
      await widget.readingApi.deleteQaSession(currentId);
      if (!mounted) return;
      final remaining = await widget.readingApi.listQaSessions(limit: 50);
      if (!mounted) return;
      setState(() {
        _sessions = remaining;
      });
      if (remaining.isNotEmpty) {
        await _selectSession(remaining.first.sessionId);
      } else {
        setState(() {
          _sessionId = null;
          _sessionTitle = null;
          _history.clear();
          _savingNoteTurns.clear();
          _savedNoteTurns.clear();
          _loadingSessions = false;
        });
        unawaited(widget.stateStore?.saveQaSessionId(null));
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loadingSessions = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Não foi possível excluir a conversa: $e';
        _loadingSessions = false;
      });
    }
  }

  Future<void> _openSessionSwitcher() async {
    await _refreshSessionList();
    if (!mounted) return;

    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('qa_session_picker_dialog'),
        title: const Text('Conversas salvas'),
        content: SizedBox(
          width: 380,
          child: _sessions.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Nenhuma conversa salva ainda.'),
                )
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: _sessions.map((session) {
                      final isActive = session.sessionId == _sessionId;
                      final turns = session.turnCount;
                      final turnsLabel = turns == 1
                          ? '1 turno'
                          : '$turns turnos';
                      return ListTile(
                        key: Key('qa_session_item_${session.sessionId}'),
                        selected: isActive,
                        leading: Icon(
                          isActive
                              ? Icons.chat_bubble
                              : Icons.chat_bubble_outline,
                          size: 18,
                        ),
                        title: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(turnsLabel),
                        trailing: isActive
                            ? Icon(
                                Icons.check,
                                size: 18,
                                color: DestiladorThemeColors.of(dialogContext)
                                    .action,
                              )
                            : null,
                        onTap: () =>
                            Navigator.of(dialogContext).pop(session.sessionId),
                      );
                    }).toList(),
                  ),
                ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      await _selectSession(picked);
    }
  }

  String _describeScope({
    required String? collectionId,
    required Set<String> tagIds,
    required Set<String> sourceIds,
  }) {
    final parts = <String>[];
    if (collectionId != null && collectionId.isNotEmpty) {
      String colLabel = 'Coleção selecionada';
      for (final c in _collections) {
        if (c.id == collectionId) {
          colLabel = 'Coleção: ${c.name}';
          break;
        }
      }
      parts.add(colLabel);
    }
    if (tagIds.isNotEmpty) {
      if (tagIds.length == 1) {
        final id = tagIds.first;
        String tagLabel = '1 tag selecionada';
        for (final t in _tags) {
          if (t.id == id) {
            tagLabel = 'Tag: #${t.name}';
            break;
          }
        }
        parts.add(tagLabel);
      } else {
        parts.add('${tagIds.length} tags');
      }
    }
    if (sourceIds.isNotEmpty) {
      if (sourceIds.length == 1) {
        final id = sourceIds.first;
        String srcLabel = '1 fonte selecionada';
        for (final s in _sources) {
          if (s.id == id) {
            srcLabel = s.title;
            break;
          }
        }
        parts.add(srcLabel);
      } else {
        parts.add('${sourceIds.length} fontes');
      }
    }
    if (parts.isEmpty) {
      return 'Toda a biblioteca';
    }
    return parts.join(' · ');
  }

  String get _scopeLabel => _describeScope(
    collectionId: _selectedCollectionId,
    tagIds: _selectedTagIds,
    sourceIds: _selectedSourceIds,
  );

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
          final liveSummary = _describeScope(
            collectionId: tempCollectionId,
            tagIds: tempTags,
            sourceIds: tempSources,
          );
          return AlertDialog(
            title: const Text('Selecionar escopo da consulta'),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      key: const Key('qa_scope_live_summary'),
                      width: double.infinity,
                      padding: const EdgeInsets.all(DestiladorTokens.space2),
                      margin: const EdgeInsets.only(
                        bottom: DestiladorTokens.space2,
                      ),
                      decoration: BoxDecoration(
                        color: DestiladorThemeColors.of(context).surface,
                        borderRadius: BorderRadius.circular(
                          DestiladorTokens.radiusSm,
                        ),
                        border: Border.all(
                          color: DestiladorThemeColors.of(context).border,
                        ),
                      ),
                      child: Text(
                        'Escopo ativo: $liveSummary',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: DestiladorThemeColors.of(context).action,
                        ),
                      ),
                    ),
                    CheckboxListTile(
                      key: const Key('qa_scope_all_option'),
                      value: isAll,
                      title: const Text('Toda a biblioteca'),
                      subtitle: const Text(
                        'Limpa filtros combinados e busca em todas as fontes.',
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
                              tempCollectionId = checked == true
                                  ? col.id
                                  : null;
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
        _sessionTitle ??= question.length > 60
            ? '${question.substring(0, 57)}...'
            : question;
        _history.add(_QaTurn(question: question, response: res));
        _questionController.clear();
        _pendingQuestion = null;
        _sending = false;
      });
      if (_sessionId != null) {
        unawaited(widget.stateStore?.saveQaSessionId(_sessionId));
        unawaited(_refreshSessionList());
      }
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

  String _turnKey(_QaTurn turn, int index) {
    final messageId = turn.response.messageId.trim();
    if (messageId.isNotEmpty) return messageId;
    return 'turn_$index';
  }

  String _sourceTitleById(String sourceId) {
    for (final source in _sources) {
      if (source.id == sourceId && source.title.trim().isNotEmpty) {
        return source.title.trim();
      }
    }
    return sourceId;
  }

  String _buildNoteText(_QaTurn turn) {
    final copyText = _buildCopyText(turn.response).trim();
    final question = turn.question.trim();
    final combined = question.isEmpty
        ? copyText
        : copyText.isEmpty
        ? 'Pergunta: $question'
        : 'Pergunta: $question\n\n$copyText';
    if (combined.length <= _maxNoteLength) {
      return combined;
    }
    const ellipsis = '…';
    var cut = _maxNoteLength - ellipsis.length;
    if (cut > 0) {
      final lastUnit = combined.codeUnitAt(cut - 1);
      if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
        cut--;
      }
    }
    final prefix = combined.substring(0, cut).trimRight();
    return '$prefix$ellipsis';
  }

  List<_NoteTargetSource> _collectCitedSources(QaResponse response) {
    final seen = <String, _NoteTargetSource>{};
    for (final ref in response.references) {
      final id = ref.sourceId.trim();
      if (id.isEmpty || seen.containsKey(id)) continue;
      final title = ref.sourceTitle.trim().isNotEmpty
          ? ref.sourceTitle.trim()
          : _sourceTitleById(id);
      seen[id] = _NoteTargetSource(id: id, title: title);
    }
    return seen.values.toList(growable: false);
  }

  List<_NoteTargetSource> _collectFallbackSources() {
    if (_selectedSourceIds.isNotEmpty) {
      return _selectedSourceIds
          .map((id) => _NoteTargetSource(id: id, title: _sourceTitleById(id)))
          .toList(growable: false);
    }
    return _sources
        .map(
          (source) => _NoteTargetSource(
            id: source.id,
            title: source.title.trim().isNotEmpty
                ? source.title.trim()
                : source.id,
          ),
        )
        .toList(growable: false);
  }

  Future<_NoteTargetSource?> _openNoteSourcePicker(
    List<_NoteTargetSource> targets,
  ) async {
    return showDialog<_NoteTargetSource>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('qa_save_note_source_picker_dialog'),
        title: const Text('Salvar nota em qual fonte?'),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: targets
                  .map((target) {
                    return ListTile(
                      key: Key('qa_save_note_source_item_${target.id}'),
                      leading: const Icon(Icons.description_outlined, size: 18),
                      title: Text(
                        target.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(dialogContext).pop(target),
                    );
                  })
                  .toList(growable: false),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveAnswerAsNote(_QaTurn turn, int index) async {
    final turnKey = _turnKey(turn, index);
    if (_savingNoteTurns.contains(turnKey) || _pickingNoteSource) return;

    final noteText = _buildNoteText(turn);
    if (noteText.isEmpty) return;

    final citedSources = _collectCitedSources(turn.response);
    _NoteTargetSource? target;

    if (citedSources.length == 1) {
      target = citedSources.first;
    } else {
      final candidates = citedSources.isNotEmpty
          ? citedSources
          : _collectFallbackSources();
      if (candidates.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Nenhuma fonte disponível para salvar a nota.'),
          ),
        );
        return;
      }
      _pickingNoteSource = true;
      try {
        target = await _openNoteSourcePicker(candidates);
      } finally {
        _pickingNoteSource = false;
      }
      if (target == null || !mounted) return;
    }

    if (_savingNoteTurns.contains(turnKey)) return;
    final activeSessionId = _sessionId;

    setState(() {
      _savingNoteTurns.add(turnKey);
      _error = null;
    });

    try {
      await widget.readingApi.createNote(target.id, note: noteText);
      if (!mounted) return;
      setState(() {
        _savingNoteTurns.remove(turnKey);
        if (_sessionId == activeSessionId) {
          _savedNoteTurns.add(turnKey);
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nota salva em "${target.title}".')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _savingNoteTurns.remove(turnKey);
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingNoteTurns.remove(turnKey);
        _error = 'Não foi possível salvar a nota: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final palette = DestiladorThemeColors.of(context);

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.all(DestiladorTokens.space4),
            children: [
              Text('Consulta citada', style: textTheme.headlineMedium),
              const SizedBox(height: DestiladorTokens.space3),
              // Barra de sessões persistidas (trocar / nova / excluir)
              Container(
                key: const Key('qa_session_bar'),
                padding: const EdgeInsets.symmetric(
                  horizontal: DestiladorTokens.space3,
                  vertical: DestiladorTokens.space2,
                ),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusSm,
                  ),
                  border: Border.all(color: palette.border),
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
                        Icon(
                          Icons.history,
                          size: 18,
                          color: palette.textSecondary,
                        ),
                        const SizedBox(width: DestiladorTokens.space2),
                        Flexible(
                          child: Text(
                            _sessionTitle ?? 'Nova conversa',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelLarge,
                          ),
                        ),
                        if (_loadingSessions) ...[
                          const SizedBox(width: DestiladorTokens.space2),
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ],
                      ],
                    ),
                    Wrap(
                      spacing: DestiladorTokens.space2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('qa_session_switcher_button'),
                          onPressed: _sending ? null : _openSessionSwitcher,
                          icon: const Icon(Icons.forum_outlined, size: 16),
                          label: Text(
                            _sessions.isEmpty
                                ? 'Sessões'
                                : 'Sessões (${_sessions.length})',
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('qa_new_session_button'),
                          onPressed: _sending ? null : _startNewSession,
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Nova conversa'),
                        ),
                        if (_sessionId != null)
                          IconButton(
                            key: const Key('qa_delete_session_button'),
                            tooltip: 'Excluir conversa',
                            onPressed: _sending ? null : _deleteCurrentSession,
                            icon: Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: palette.danger,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: DestiladorTokens.space2),
              // Seletor de escopo sempre visível
              Container(
                key: const Key('qa_scope_bar'),
                padding: const EdgeInsets.all(DestiladorTokens.space3),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(
                    DestiladorTokens.radiusSm,
                  ),
                  border: Border.all(color: palette.border),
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
                        Icon(
                          Icons.filter_list,
                          size: 18,
                          color: palette.action,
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
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(
                      DestiladorTokens.radiusLg,
                    ),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.question_answer_outlined,
                        size: 40,
                        color: palette.textSecondary,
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
                            color: palette.accentSurface,
                            borderRadius: BorderRadius.circular(
                              DestiladorTokens.radiusSm,
                            ),
                            border: Border.all(color: palette.border),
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
                            onSaveNote: () => _saveAnswerAsNote(turn, index),
                            isSavingNote: _savingNoteTurns.contains(
                              _turnKey(turn, index),
                            ),
                            isSavedAsNote: _savedNoteTurns.contains(
                              _turnKey(turn, index),
                            ),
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
                          color: palette.accentSurface,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusSm,
                          ),
                          border: Border.all(color: palette.border),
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
                          color: palette.surface,
                          borderRadius: BorderRadius.circular(
                            DestiladorTokens.radiusLg,
                          ),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: palette.action,
                              ),
                            ),
                            const SizedBox(width: DestiladorTokens.space3),
                            Expanded(
                              child: Text(
                                'Buscando evidências no escopo selecionado…',
                                style: textTheme.bodyMedium?.copyWith(
                                  color: palette.textSecondary,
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
          decoration: BoxDecoration(
            color: palette.bg,
            border: Border(top: BorderSide(color: palette.border)),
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
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.onAction,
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
    final palette = DestiladorThemeColors.of(context);
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.warningSurface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: palette.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(Icons.info_outline, color: palette.warning),
              Text(
                'Evidência insuficiente',
                style: textTheme.titleMedium?.copyWith(color: palette.warning),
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
    required this.onSaveNote,
    required this.onOpenReference,
    this.isSavingNote = false,
    this.isSavedAsNote = false,
  });

  final QaResponse response;
  final String Function(QaReference ref) formatRange;
  final VoidCallback onCopy;
  final VoidCallback onSaveNote;
  final bool isSavingNote;
  final bool isSavedAsNote;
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
    final palette = DestiladorThemeColors.of(context);
    return Container(
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: palette.border),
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
                color: palette.textSecondary,
              ),
            ),
            const SizedBox(height: DestiladorTokens.space2),
            ...List<Widget>.generate(response.references.length, (i) {
              final ref = response.references[i];
              final range = formatRange(ref);
              return Padding(
                padding: const EdgeInsets.only(bottom: DestiladorTokens.space2),
                child: Material(
                  color: palette.surfaceLow,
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
                        border: Border.all(color: palette.border),
                      ),
                      child: Text(
                        '[$range] ${ref.sourceTitle} — "${ref.quote}"',
                        style: textTheme.bodyMedium?.copyWith(
                          color: palette.action,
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
          Wrap(
            spacing: DestiladorTokens.space2,
            runSpacing: DestiladorTokens.space2,
            children: [
              OutlinedButton.icon(
                key: const Key('qa_copy_citations_button'),
                onPressed: onCopy,
                icon: const Icon(Icons.copy),
                label: const Text('Copiar com citações'),
              ),
              OutlinedButton.icon(
                key: const Key('qa_save_note_button'),
                onPressed: isSavingNote ? null : onSaveNote,
                icon: isSavingNote
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isSavedAsNote
                            ? Icons.bookmark_added_outlined
                            : Icons.note_add_outlined,
                        color: isSavedAsNote ? DestiladorColors.action : null,
                      ),
                label: Text(
                  isSavingNote
                      ? 'Salvando…'
                      : isSavedAsNote
                      ? 'Salvo como nota'
                      : 'Salvar como nota',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
