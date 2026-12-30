import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSourcesClient extends DestiladorApiClient {
  _FakeSourcesClient(this._sources);

  final List<SourceItem> _sources;

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async => _sources;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQaSessionsReadingApi extends DestiladorReadingApi {
  _FakeQaSessionsReadingApi({
    required Map<String, QaSessionDetail> initialSessions,
  }) : _sessions = Map<String, QaSessionDetail>.from(initialSessions);

  final Map<String, QaSessionDetail> _sessions;
  final List<String> deletedSessionIds = <String>[];
  String? lastAskedSessionId;
  int _newSessionCounter = 1;

  @override
  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async {
    return _sessions.values
        .map(
          (d) => QaSessionSummary(
            sessionId: d.sessionId,
            title: d.title,
            scope: d.scope,
            messageCount: d.messages.length,
            createdAt: d.createdAt,
            updatedAt: d.updatedAt,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<QaSessionDetail> getQaSession(String sessionId) async {
    final detail = _sessions[sessionId];
    if (detail == null) {
      throw const ApiException(404, 'NOT_FOUND', 'Sessão não encontrada.');
    }
    return detail;
  }

  @override
  Future<void> deleteQaSession(String sessionId) async {
    deletedSessionIds.add(sessionId);
    _sessions.remove(sessionId);
  }

  @override
  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  }) async {
    lastAskedSessionId = sessionId;
    final id = sessionId ?? 'sess-new-${_newSessionCounter++}';
    final existing = _sessions[id];
    const ref = QaReference(
      segmentId: 'seg-1',
      sourceId: 'src-1',
      sourceTitle: 'Arquitetura Local',
      sourceLanguage: 'pt-BR',
      startMs: 1000,
      endMs: 5000,
      formattedRange: '00:01–00:05',
      quote: 'SQLite WAL mantém leituras concorrentes.',
      timestampPrecision: 'segment',
    );
    final answer = 'Resposta para: $question';
    final updatedMessages = <QaSessionMessage>[
      ...?existing?.messages,
      QaSessionMessage(
        id: 'm-u-${DateTime.now().microsecondsSinceEpoch}',
        role: 'user',
        content: question,
        citations: const <QaReference>[],
        createdAt: '2026-12-27T10:00:00Z',
      ),
      QaSessionMessage(
        id: 'm-a-${DateTime.now().microsecondsSinceEpoch}',
        role: 'assistant',
        content: answer,
        citations: const <QaReference>[ref],
        createdAt: '2026-12-27T10:00:01Z',
      ),
    ];
    _sessions[id] = QaSessionDetail(
      sessionId: id,
      title: existing?.title ?? question,
      scope: QaSessionScope(
        sourceIds: scopeSourceIds ?? const <String>[],
        collectionId: collectionId,
        tagIds: tagIds ?? const <String>[],
      ),
      createdAt: existing?.createdAt ?? '2026-12-27T10:00:00Z',
      updatedAt: '2026-12-27T10:00:01Z',
      messages: updatedMessages,
    );
    return QaResponse(
      sessionId: id,
      messageId: updatedMessages.last.id,
      status: 'answered',
      answer: answer,
      references: const <QaReference>[ref],
      searchMode: 'lexical',
    );
  }

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) => throw UnimplementedError();
  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) =>
      throw UnimplementedError();
  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) => throw UnimplementedError();
  @override
  Future<List<NoteItem>> listNotes(String sourceId) =>
      throw UnimplementedError();
  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) => throw UnimplementedError();
  @override
  Future<void> deleteNote(String noteId) => throw UnimplementedError();
  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) =>
      throw UnimplementedError();
  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) => throw UnimplementedError();
  @override
  Future<void> deleteHighlight(String highlightId) =>
      throw UnimplementedError();
  @override
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) =>
      throw UnimplementedError();
  @override
  Future<SearchResponse> searchLibrary({
    required String query,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? language,
    String? lensId,
    String? kind,
    int limit = 20,
    bool vectorEnabled = false,
  }) => throw UnimplementedError();
  @override
  Future<ExportResult> createExport({
    String? sourceId,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String format = 'md',
    bool includeTranscript = false,
    bool includeTimestamps = true,
    bool includeInsights = true,
    bool includeHighlights = true,
    bool includeNotes = true,
    String? markdownPreset,
    bool? includeFrontmatter,
    String? filenamePattern,
  }) => throw UnimplementedError();
  @override
  Future<List<int>> downloadExportBytes(String exportId) =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> getSettings() => throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> patchSettings(Map<String, dynamic> updates) =>
      throw UnimplementedError();
  @override
  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  }) => throw UnimplementedError();
  @override
  Future<BackupInfo> createBackup() => throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  }) => throw UnimplementedError();
  @override
  Future<List<SessionRecord>> listSessions() => throw UnimplementedError();
  @override
  Future<void> revokeSession(String sessionId) => throw UnimplementedError();
  @override
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();
}

void main() {
  final source1 = const SourceItem(
    id: 'src-1',
    kind: 'upload',
    title: 'Arquitetura Local',
    language: 'pt-BR',
    createdAt: '2026-12-27T09:00:00Z',
  );

  final sessionA = const QaSessionDetail(
    sessionId: 'sess-a',
    title: 'Como funciona WAL?',
    scope: QaSessionScope(sourceIds: <String>['src-1', 'deleted-src-99']),
    createdAt: '2026-12-27T09:00:00Z',
    updatedAt: '2026-12-27T09:05:00Z',
    messages: <QaSessionMessage>[
      QaSessionMessage(
        id: 'm1',
        role: 'user',
        content: 'Como funciona WAL?',
        citations: <QaReference>[],
        createdAt: '2026-12-27T09:00:00Z',
      ),
      QaSessionMessage(
        id: 'm2',
        role: 'assistant',
        content: 'WAL permite leituras concorrentes.',
        citations: <QaReference>[
          QaReference(
            segmentId: 'seg-1',
            sourceId: 'src-1',
            sourceTitle: 'Arquitetura Local',
            sourceLanguage: 'pt-BR',
            startMs: 0,
            endMs: 4000,
            formattedRange: '00:00–00:04',
            quote: 'WAL permite leituras concorrentes.',
            timestampPrecision: 'segment',
          ),
        ],
        createdAt: '2026-12-27T09:00:01Z',
      ),
    ],
  );

  final sessionB = const QaSessionDetail(
    sessionId: 'sess-b',
    title: 'Pergunta sem evidência',
    scope: QaSessionScope(),
    createdAt: '2026-12-27T08:00:00Z',
    updatedAt: '2026-12-27T08:01:00Z',
    messages: <QaSessionMessage>[
      QaSessionMessage(
        id: 'm3',
        role: 'user',
        content: 'Pergunta sem evidência',
        citations: <QaReference>[],
        createdAt: '2026-12-27T08:00:00Z',
      ),
      QaSessionMessage(
        id: 'm4',
        role: 'assistant',
        content: 'Não encontrei evidências suficientes.',
        citations: <QaReference>[],
        createdAt: '2026-12-27T08:00:01Z',
      ),
    ],
  );

  testWidgets(
    'S2: QaScreen auto-retoma sessão salva, restaura escopo removendo fonte deletada, troca, cria nova e exclui com confirmação',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(960, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = MemoryClientStateStore(qaSessionId: 'sess-a');
      final api = _FakeQaSessionsReadingApi(
        initialSessions: <String, QaSessionDetail>{
          'sess-a': sessionA,
          'sess-b': sessionB,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: QaScreen(
              apiClient: _FakeSourcesClient(<SourceItem>[source1]),
              readingApi: api,
              stateStore: store,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto-retomou sess-a com histórico e escopo limpo (deleted-src-99 descartada)
      expect(find.byKey(const Key('qa_session_bar')), findsOneWidget);
      expect(find.text('WAL permite leituras concorrentes.'), findsWidgets);
      expect(find.text('Escopo: Arquitetura Local'), findsOneWidget);

      // Troca para sess-b (insufficient_evidence preservado)
      await tester.tap(find.byKey(const Key('qa_session_switcher_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('qa_session_picker_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('qa_session_item_sess-b')));
      await tester.pumpAndSettle();

      expect(await store.loadQaSessionId(), 'sess-b');
      expect(find.byKey(const Key('qa_insufficient_card_0')), findsOneWidget);
      expect(find.text('Escopo: Toda a biblioteca'), findsOneWidget);

      // Nova conversa limpa histórico e estado salvo; enviar pergunta cria nova sessão
      await tester.tap(find.byKey(const Key('qa_new_session_button')));
      await tester.pumpAndSettle();
      expect(await store.loadQaSessionId(), isNull);
      expect(find.byKey(const Key('qa_empty_state')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('qa_question_field')),
        'Nova pergunta persistida',
      );
      await tester.tap(find.byKey(const Key('qa_send_button')));
      await tester.pumpAndSettle();

      expect(api.lastAskedSessionId, isNull);
      expect(await store.loadQaSessionId(), 'sess-new-1');
      expect(
        find.text('Resposta para: Nova pergunta persistida'),
        findsOneWidget,
      );

      // Excluir sessão atual pede confirmação; cancelar mantém sessão
      await tester.tap(find.byKey(const Key('qa_delete_session_button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('destructive_confirm_dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
      await tester.pumpAndSettle();
      expect(api.deletedSessionIds, isEmpty);

      // Confirmar exclusão remove sess-new-1 e transita para próxima sessão disponível
      await tester.tap(find.byKey(const Key('qa_delete_session_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
      await tester.pumpAndSettle();

      expect(api.deletedSessionIds, contains('sess-new-1'));
      expect(await store.loadQaSessionId(), 'sess-a');
    },
  );

  test('S2 & S3: HttpDestiladorReadingApi chama endpoints de sessões Q&A e envia include_highlights/include_notes em /v1/exports', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      Map<String, dynamic>? lastExportBody;

      server.listen((HttpRequest req) async {
        requests.add('${req.method} ${req.uri.path}');
        final rawBody = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;

        if (req.method == 'GET' && req.uri.path == '/v1/qa/sessions') {
          req.response.write(
            jsonEncode(<String, dynamic>{
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'session_id': 'sess-http-1',
                  'title': 'Sessão HTTP',
                  'scope': <String, dynamic>{
                    'source_ids': <String>['src-1'],
                    'collection_id': null,
                    'tag_ids': <String>[],
                  },
                  'message_count': 2,
                  'created_at': '2026-12-27T10:00:00Z',
                  'updated_at': '2026-12-27T10:01:00Z',
                },
              ],
            }),
          );
        } else if (req.method == 'GET' &&
            req.uri.path == '/v1/qa/sessions/sess-http-1') {
          req.response.write(
            jsonEncode(<String, dynamic>{
              'session_id': 'sess-http-1',
              'title': 'Sessão HTTP',
              'scope': <String, dynamic>{
                'source_ids': <String>['src-1'],
              },
              'created_at': '2026-12-27T10:00:00Z',
              'updated_at': '2026-12-27T10:01:00Z',
              'messages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'm1',
                  'role': 'user',
                  'content': 'Pergunta HTTP',
                  'citations': <dynamic>[],
                  'created_at': '2026-12-27T10:00:00Z',
                },
              ],
            }),
          );
        } else if (req.method == 'DELETE' &&
            req.uri.path == '/v1/qa/sessions/sess-http-1') {
          req.response.write(
            jsonEncode(<String, dynamic>{
              'deleted': true,
              'session_id': 'sess-http-1',
            }),
          );
        } else if (req.method == 'POST' && req.uri.path == '/v1/exports') {
          lastExportBody = jsonDecode(rawBody) as Map<String, dynamic>;
          req.response.statusCode = 201;
          req.response.write(
            jsonEncode(<String, dynamic>{
              'export_id': 'exp-http-1',
              'format': 'md',
              'content_hash': 'hash123',
              'bytes': 42,
              'include_transcript': false,
              'include_highlights': lastExportBody!['include_highlights'],
              'include_notes': lastExportBody!['include_notes'],
            }),
          );
        } else {
          req.response.statusCode = 404;
          req.response.write(
            jsonEncode(<String, dynamic>{'error': 'not_found'}),
          );
        }
        await req.response.close();
      });

      final baseClient = HttpDestiladorApiClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        token: 'tok-test',
      );
      final readingApi = HttpDestiladorReadingApi(baseClient);

      try {
        final sessions = await readingApi.listQaSessions(limit: 10, offset: 0);
        expect(sessions, hasLength(1));
        expect(sessions.first.sessionId, 'sess-http-1');
        expect(sessions.first.turnCount, 1);

        final detail = await readingApi.getQaSession('sess-http-1');
        expect(detail.title, 'Sessão HTTP');
        expect(detail.messages, hasLength(1));

        await readingApi.deleteQaSession('sess-http-1');

        final exp = await readingApi.createExport(
          sourceId: 'src-1',
          format: 'md',
          includeHighlights: false,
          includeNotes: true,
        );
        expect(lastExportBody?['include_highlights'], isFalse);
        expect(lastExportBody?['include_notes'], isTrue);
        expect(exp.includeHighlights, isFalse);
        expect(exp.includeNotes, isTrue);

        expect(requests, <String>[
          'GET /v1/qa/sessions',
          'GET /v1/qa/sessions/sess-http-1',
          'DELETE /v1/qa/sessions/sess-http-1',
          'POST /v1/exports',
        ]);
      } finally {
        readingApi.close();
        baseClient.close();
        await server.close(force: true);
      }
    } finally {
      HttpOverrides.global = prevOverrides;
    }
  });
}
