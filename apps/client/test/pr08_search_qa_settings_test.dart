import 'dart:async';
import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/search/search_screen.dart';
import 'package:destilador_client/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApiClient implements DestiladorApiClient {
  _FakeApiClient({
    this.sources = const <SourceItem>[],
    this.lenses = const <LensItem>[],
  });

  final List<SourceItem> sources;
  final List<LensItem> lenses;

  @override
  Future<Map<String, dynamic>> health() async => <String, dynamic>{'ok': true};

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async => sources;

  @override
  Future<void> deleteSource(String sourceId) async {}

  @override
  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  }) async => const PreflightResult(supported: true, requiresAsr: false);

  @override
  Future<UploadResult> uploadFile({
    required String filePath,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    List<int>? bytes,
    String? filename,
  }) async => const UploadResult(sourceId: 'src-1', asrRequired: false);

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) => throw UnimplementedError();

  @override
  Future<List<LensItem>> listLenses() async => lenses;

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  }) => throw UnimplementedError();

  @override
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) => throw UnimplementedError();

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];
  @override
  Future<JobStatus> getJob(String jobId) => throw UnimplementedError();

  @override
  Future<JobStatus> cancelJob(String jobId) => throw UnimplementedError();

  @override
  Future<JobStatus> retryJob(String jobId) => throw UnimplementedError();

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async =>
      'tok-new';

  @override
  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  }) => throw UnimplementedError();

  @override
  Future<BatchImportResult> uploadFilesBatch({
    required List<String> filePaths,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) => throw UnimplementedError();

  @override
  Future<BatchImportResult> createUrlSourcesBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    int maxEpisodes = 10,
    bool expandRss = true,
  }) => throw UnimplementedError();

  @override
  Future<BatchDistillResult> startDistillBatch({
    required List<String> sourceIds,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) => throw UnimplementedError();
}

class _CreatedNoteCall {
  const _CreatedNoteCall({
    required this.sourceId,
    required this.note,
    this.insightId,
  });

  final String sourceId;
  final String note;
  final String? insightId;
}

class _FakeReadingApi implements DestiladorReadingApi {
  _FakeReadingApi({
    this.searchResponse,
    this.qaResponses = const <QaResponse>[],
    this.sessions = const <SessionRecord>[],
    this.backups = const <BackupInfo>[],
    String initialProviderProfile = 'mock',
  }) : settings = <String, dynamic>{
         'provider_profile': initialProviderProfile,
         'remote_enabled': false,
         'integrations_enabled': false,
       };

  SearchResponse? searchResponse;
  List<QaResponse> qaResponses;
  int _qaIndex = 0;
  Map<String, dynamic> settings;
  List<SessionRecord> sessions;
  List<BackupInfo> backups;
  bool failPatchSettings = false;
  bool failGetSettings = false;
  bool failListBackups = false;
  ApiException? testProviderError;
  int getSettingsCalls = 0;
  int listSessionsCalls = 0;
  int listBackupsCalls = 0;

  String? lastSearchQuery;
  String? lastSearchLanguage;
  String? lastSearchLensId;
  String? lastQaQuestion;
  String? lastQaSessionId;
  List<String>? lastQaScopeIds;
  String? lastTestedProfile;
  String? lastRestoredFilename;
  String? lastRestoredExpectedSha256;
  String? lastRevokedSessionId;
  final List<Map<String, dynamic>> patchedSettings = <Map<String, dynamic>>[];
  final List<_CreatedNoteCall> createdNotes = <_CreatedNoteCall>[];
  Completer<NoteItem>? createNoteCompleter;
  ApiException? createNoteError;

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) => throw UnimplementedError();

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      const <TranscriptInfo>[];

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async => const <SegmentItem>[];

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async => const <NoteItem>[];

  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) async {
    createdNotes.add(
      _CreatedNoteCall(sourceId: sourceId, note: note, insightId: insightId),
    );
    final error = createNoteError;
    if (error != null) {
      throw error;
    }
    final completer = createNoteCompleter;
    if (completer != null) {
      return completer.future;
    }
    return NoteItem(
      id: 'note-${createdNotes.length}',
      sourceId: sourceId,
      insightId: insightId,
      note: note,
      createdAt: '2026-12-30T10:00:00Z',
    );
  }

  @override
  Future<void> deleteNote(String noteId) async {}

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async =>
      const <HighlightItem>[];

  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) => throw UnimplementedError();

  @override
  Future<HighlightItem> updateHighlight(String highlightId, {String? note}) =>
      throw UnimplementedError();

  @override
  Future<void> deleteHighlight(String highlightId) async {}

  @override
  Future<HighlightListPage> listAllHighlights({
    String? sourceId,
    String? collectionId,
    List<String>? tagIds,
    String? reviewStatus,
    int limit = 50,
    int offset = 0,
  }) async => HighlightListPage(
    items: const <HighlightItem>[],
    total: 0,
    limit: limit,
    offset: offset,
  );

  @override
  Future<List<HighlightItem>> listHighlightReviewQueue({
    int limit = 5,
    String? collectionId,
    List<String>? tagIds,
  }) async => const <HighlightItem>[];

  @override
  Future<HighlightItem> reviewHighlight(String highlightId, String action) =>
      throw UnimplementedError();
  @override
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) async => null;

  @override
  Future<bool> hasSourceMedia(String sourceId) async => false;

  @override
  Future<File?> downloadSourceMediaToFile(
    String sourceId,
    File destination,
  ) async => null;

  @override
  Future<List<BackupInfo>> listBackups() async {
    listBackupsCalls++;
    if (failListBackups) {
      throw const ApiException(
        503,
        'BACKUP_LIST_ERROR',
        'Falha ao listar backups.',
      );
    }
    return backups;
  }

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
  }) async {
    lastSearchQuery = query;
    lastSearchLanguage = language;
    lastSearchLensId = lensId;
    return searchResponse ??
        const SearchResponse(
          hits: <SearchHit>[],
          searchMode: 'lexical',
          total: 0,
        );
  }

  @override
  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  }) async {
    lastQaQuestion = question;
    lastQaScopeIds = scopeSourceIds;
    lastQaSessionId = sessionId;
    if (qaResponses.isEmpty) {
      return const QaResponse(
        sessionId: 'qa-sess-1',
        messageId: 'msg-1',
        status: 'insufficient_evidence',
        answer: 'Não encontrei evidências suficientes.',
        references: <QaReference>[],
        searchMode: 'lexical',
      );
    }
    final res = qaResponses[_qaIndex.clamp(0, qaResponses.length - 1)];
    _qaIndex++;
    return res;
  }

  @override
  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async => const <QaSessionSummary>[];

  @override
  Future<QaSessionDetail> getQaSession(String sessionId) =>
      throw UnimplementedError();

  @override
  Future<void> deleteQaSession(String sessionId) async {}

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
  Future<Map<String, dynamic>> getSettings() async {
    getSettingsCalls++;
    if (failGetSettings) {
      throw const ApiException(
        503,
        'ENGINE_OFFLINE',
        'Motor indisponível no novo endereço.',
      );
    }
    return Map<String, dynamic>.from(settings);
  }

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async {
    if (failPatchSettings) {
      throw const ApiException(500, 'INTERNAL_ERROR', 'Falha ao gravar.');
    }
    patchedSettings.add(Map<String, dynamic>.from(updates));
    settings = <String, dynamic>{...settings, ...updates};
    return settings;
  }

  @override
  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  }) async {
    lastTestedProfile = profile;
    final error = testProviderError;
    if (error != null) throw error;
    return ProviderTestResult(
      profile: profile,
      status: 'configured',
      available: true,
      remote: profile.startsWith('remote_'),
      message: 'Provedor pronto sem expor credenciais.',
    );
  }

  @override
  Future<BackupInfo> createBackup() async => const BackupInfo(
    backupId: 'bkp-1',
    filename: 'destilador-2026-12-25.sqlite3',
    dbSha256: 'abc123def456',
    bytes: 8192,
    createdAt: '2026-12-25T06:30:00Z',
  );

  @override
  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  }) async {
    lastRestoredFilename = filename;
    lastRestoredExpectedSha256 = expectedSha256;
    return <String, dynamic>{'restored': true, 'filename': filename};
  }

  @override
  Future<List<SessionRecord>> listSessions() async {
    listSessionsCalls++;
    return sessions;
  }

  @override
  Future<void> revokeSession(String sessionId) async {
    lastRevokedSessionId = sessionId;
    sessions = sessions.where((s) => s.id != sessionId).toList();
  }

  @override
  Future<PairingCodeInfo> createPairingCode() async =>
      const PairingCodeInfo(code: '482913', expiresAt: '2026-12-25T06:35:00Z');
}

Widget _wrapScreen(
  Widget child, {
  Size size = const Size(800, 900),
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: buildDestiladorTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('Tela 07 — Busca', () {
    testWidgets(
      'preserva símbolos, exibe lexical_fallback e dispara onOpenHit',
      (tester) async {
        final readingApi = _FakeReadingApi(
          searchResponse: const SearchResponse(
            searchMode: 'lexical_fallback',
            total: 1,
            warnings: <String>['Embeddings ausentes no momento.'],
            hits: <SearchHit>[
              SearchHit(
                entityType: 'segment',
                entityId: 'seg-cpp',
                sourceId: 'src-1',
                sourceTitle: 'Palestra C++',
                sourceLanguage: 'pt',
                segmentId: 'seg-cpp',
                startMs: 3433000,
                endMs: 3441000,
                formattedRange: '57:13–57:21',
                snippet: 'Use pytest -q para validar código C++.',
                text: 'Use pytest -q para validar código C++.',
                score: 0.95,
                lensKey: 'technical',
              ),
            ],
          ),
        );

        String? openedSourceId;
        String? openedTitle;
        String? openedSegmentId;
        int? openedStartMs;
        int? openedEndMs;

        await tester.pumpWidget(
          _wrapScreen(
            SearchScreen(
              readingApi: readingApi,
              onOpenHit: (sourceId, sourceTitle, segmentId, startMs, endMs) {
                openedSourceId = sourceId;
                openedTitle = sourceTitle;
                openedSegmentId = segmentId;
                openedStartMs = startMs;
                openedEndMs = endMs;
              },
            ),
          ),
        );

        await tester.enterText(
          find.byKey(const Key('search_query_field')),
          'C++ pytest -q',
        );
        await tester.tap(find.byKey(const Key('search_submit_button')));
        await tester.pumpAndSettle();

        expect(readingApi.lastSearchQuery, 'C++ pytest -q');
        expect(find.text('Busca por palavras (modo básico)'), findsOneWidget);
        expect(find.textContaining('FTS5'), findsNothing);
        expect(find.textContaining('embeddings'), findsNothing);
        expect(find.text('57:13–57:21'), findsOneWidget);
        expect(find.text('Palestra C++'), findsOneWidget);

        await tester.tap(find.byKey(const Key('search_hit_seg-cpp')));
        await tester.pumpAndSettle();

        expect(openedSourceId, 'src-1');
        expect(openedTitle, 'Palestra C++');
        expect(openedSegmentId, 'seg-cpp');
        expect(openedStartMs, 3433000);
        expect(openedEndMs, 3441000);
      },
    );

    testWidgets('estado vazio exibe botão Limpar filtros e limpa o campo', (
      tester,
    ) async {
      final readingApi = _FakeReadingApi(
        searchResponse: const SearchResponse(
          hits: <SearchHit>[],
          searchMode: 'lexical',
          total: 0,
        ),
      );

      await tester.pumpWidget(
        _wrapScreen(
          SearchScreen(readingApi: readingApi, onOpenHit: (_, _, _, _, _) {}),
        ),
      );

      await tester.enterText(
        find.byKey(const Key('search_query_field')),
        'inexistente',
      );
      await tester.tap(find.byKey(const Key('search_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('Nenhum resultado encontrado'), findsOneWidget);
      expect(find.text('Limpar filtros'), findsOneWidget);

      await tester.tap(find.byKey(const Key('search_clear_filters_button')));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const Key('search_query_field')),
      );
      expect(field.controller?.text, isEmpty);
      expect(find.byKey(const Key('search_initial_state')), findsOneWidget);
    });

    testWidgets(
      'carrega lentes reais via listLenses enviando UUID e inclui opção es',
      (tester) async {
        final apiClient = _FakeApiClient(
          lenses: const <LensItem>[
            LensItem(
              id: 'uuid-lens-tech',
              key: 'technical',
              title: 'Técnica Real',
              description: 'Desc',
              prompt: 'Prompt',
            ),
          ],
        );
        final readingApi = _FakeReadingApi();

        await tester.pumpWidget(
          _wrapScreen(
            SearchScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              onOpenHit: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('search_query_field')),
          'arquitetura',
        );

        // Seleciona idioma es
        await tester.tap(find.byKey(const Key('search_filter_language')));
        await tester.pumpAndSettle();
        expect(find.text('es'), findsOneWidget);
        await tester.tap(find.text('es'));
        await tester.pumpAndSettle();
        expect(readingApi.lastSearchLanguage, 'es');

        // Seleciona lente real e verifica envio do UUID
        await tester.tap(find.byKey(const Key('search_filter_lens')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Técnica Real'));
        await tester.pumpAndSettle();
        expect(readingApi.lastSearchLensId, 'uuid-lens-tech');
      },
    );

    test(
      'SearchHit.fromJson usa title como fallback quando text/body ausente',
      () {
        final hit = SearchHit.fromJson(const <String, dynamic>{
          'entity_type': 'insight',
          'entity_id': 'ins-1',
          'source_id': 'src-1',
          'source_title': 'Fonte',
          'source_language': 'pt-BR',
          'title': 'Título do Insight',
          'snippet': 'Trecho resumido',
          'score': 0.9,
        });
        expect(hit.text, 'Título do Insight');
        expect(hit.snippet, 'Trecho resumido');
      },
    );
  });

  group('Tela 08 — Consulta Citada', () {
    testWidgets(
      'escopo visível, insufficient_evidence sem citações e answered com copiar',
      (tester) async {
        String? clipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                clipboardText = args['text']?.toString();
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final apiClient = _FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Aula Arquitetura',
              language: 'pt',
            ),
          ],
        );
        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-42',
              messageId: 'm1',
              status: 'insufficient_evidence',
              answer: 'Não há menção no escopo atual.',
              references: <QaReference>[],
              searchMode: 'lexical',
            ),
            QaResponse(
              sessionId: 'qa-sess-42',
              messageId: 'm2',
              status: 'answered',
              answer: 'A validação ocorre antes da execução.',
              searchMode: 'lexical',
              references: <QaReference>[
                QaReference(
                  segmentId: 'seg-7',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Arquitetura',
                  sourceLanguage: 'pt',
                  startMs: 3433000,
                  endMs: 3441000,
                  formattedRange: '57:13–57:21',
                  quote: 'Sempre valide antes de executar.',
                  timestampPrecision: 'segment',
                ),
              ],
            ),
          ],
        );

        String? refSourceId;
        String? refSegmentId;
        int? refStartMs;

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              onOpenReference: (sourceId, _, segmentId, startMs, _) {
                refSourceId = sourceId;
                refSegmentId = segmentId;
                refStartMs = startMs;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Escopo: Toda a biblioteca'), findsOneWidget);

        // Turno 1: insufficient_evidence
        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Qual é a receita de bolo?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        expect(find.text('Evidência insuficiente'), findsOneWidget);
        expect(find.text('Referências'), findsNothing);

        // Turno 2: answered (sessionId preservado)
        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Quando ocorre a validação?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        expect(readingApi.lastQaSessionId, 'qa-sess-42');
        expect(
          find.text(
            '[57:13–57:21] Aula Arquitetura — "Sempre valide antes de executar."',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('qa_ref_seg-7_0')));
        await tester.pumpAndSettle();
        expect(refSourceId, 'src-1');
        expect(refSegmentId, 'seg-7');
        expect(refStartMs, 3433000);

        await tester.ensureVisible(
          find.byKey(const Key('qa_copy_citations_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('qa_copy_citations_button')));
        await tester.pumpAndSettle();
        expect(
          clipboardText,
          contains('A validação ocorre antes da execução.'),
        );
        expect(clipboardText, contains('[57:13–57:21] Aula Arquitetura'));
        expect(clipboardText, contains('Sempre valide antes de executar.'));
      },
    );

    testWidgets(
      'salva resposta de fonte única diretamente como nota com confirmação e estado salvo',
      (tester) async {
        final apiClient = _FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Aula Arquitetura',
              language: 'pt',
            ),
          ],
        );
        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-save-1',
              messageId: 'm-save-1',
              status: 'answered',
              answer: 'A validação ocorre antes da execução.',
              searchMode: 'lexical',
              references: <QaReference>[
                QaReference(
                  segmentId: 'seg-7',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Arquitetura',
                  sourceLanguage: 'pt',
                  startMs: 3433000,
                  endMs: 3441000,
                  formattedRange: '57:13–57:21',
                  quote: 'Sempre valide antes de executar.',
                  timestampPrecision: 'segment',
                ),
                QaReference(
                  segmentId: 'seg-8',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Arquitetura',
                  sourceLanguage: 'pt',
                  startMs: 3442000,
                  endMs: 3449000,
                  formattedRange: '57:22–57:29',
                  quote: 'Falhe cedo se o contrato for inválido.',
                  timestampPrecision: 'segment',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Quando ocorre a validação?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const Key('qa_save_note_button'));
        expect(saveButton, findsOneWidget);
        expect(find.text('Salvar como nota'), findsOneWidget);

        await tester.ensureVisible(saveButton);
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('qa_save_note_source_picker_dialog')),
          findsNothing,
        );
        expect(readingApi.createdNotes, hasLength(1));
        expect(readingApi.createdNotes.single.sourceId, 'src-1');
        expect(
          readingApi.createdNotes.single.note,
          contains('Pergunta: Quando ocorre a validação?'),
        );
        expect(
          readingApi.createdNotes.single.note,
          contains('A validação ocorre antes da execução.'),
        );
        expect(
          readingApi.createdNotes.single.note,
          contains('[57:13–57:21] Aula Arquitetura'),
        );
        expect(find.text('Salvo como nota'), findsOneWidget);
        expect(find.text('Nota salva em "Aula Arquitetura".'), findsOneWidget);
      },
    );

    testWidgets(
      'abre seletor de fonte quando resposta cita múltiplas fontes e salva na escolhida',
      (tester) async {
        final apiClient = _FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Aula Arquitetura',
              language: 'pt',
            ),
            SourceItem(
              id: 'src-2',
              kind: 'media',
              title: 'Workshop Testes',
              language: 'pt',
            ),
          ],
        );
        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-multi',
              messageId: 'm-multi-1',
              status: 'answered',
              answer: 'Combine validação estática com testes de contrato.',
              searchMode: 'lexical',
              references: <QaReference>[
                QaReference(
                  segmentId: 'seg-1',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Arquitetura',
                  sourceLanguage: 'pt',
                  startMs: 1000,
                  endMs: 5000,
                  formattedRange: '00:01–00:05',
                  quote: 'Valide contratos no limite.',
                  timestampPrecision: 'segment',
                ),
                QaReference(
                  segmentId: 'seg-2',
                  sourceId: 'src-2',
                  sourceTitle: 'Workshop Testes',
                  sourceLanguage: 'pt',
                  startMs: 6000,
                  endMs: 12000,
                  formattedRange: '00:06–00:12',
                  quote: 'Testes de contrato evitam regressões.',
                  timestampPrecision: 'segment',
                ),
                QaReference(
                  segmentId: 'seg-3',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Arquitetura',
                  sourceLanguage: 'pt',
                  startMs: 13000,
                  endMs: 18000,
                  formattedRange: '00:13–00:18',
                  quote: 'Repita a checagem no CI.',
                  timestampPrecision: 'segment',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Como evitar regressões de contrato?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('qa_save_note_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('qa_save_note_button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('qa_save_note_source_picker_dialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('qa_save_note_source_item_src-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('qa_save_note_source_item_src-2')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('qa_save_note_source_item_src-2')),
        );
        await tester.pumpAndSettle();

        expect(readingApi.createdNotes, hasLength(1));
        expect(readingApi.createdNotes.single.sourceId, 'src-2');
        expect(find.text('Nota salva em "Workshop Testes".'), findsOneWidget);
        expect(find.text('Salvo como nota'), findsOneWidget);
      },
    );

    testWidgets(
      'ignora segundo toque enquanto salvamento da nota está em andamento',
      (tester) async {
        final completer = Completer<NoteItem>();
        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-dup',
              messageId: 'm-dup-1',
              status: 'answered',
              answer: 'Resposta com citação.',
              searchMode: 'lexical',
              references: <QaReference>[
                QaReference(
                  segmentId: 'seg-1',
                  sourceId: 'src-1',
                  sourceTitle: 'Fonte Única',
                  sourceLanguage: 'pt',
                  startMs: 0,
                  endMs: 4000,
                  formattedRange: '00:00–00:04',
                  quote: 'Trecho citado.',
                  timestampPrecision: 'segment',
                ),
              ],
            ),
          ],
        )..createNoteCompleter = completer;

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Teste de duplo toque?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        final saveBtn = find.byKey(const Key('qa_save_note_button'));
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();

        await tester.tap(saveBtn);
        await tester.pump();
        expect(find.text('Salvando…'), findsOneWidget);

        // Segundo toque enquanto requisição ainda está em andamento deve ser ignorado
        await tester.tap(saveBtn, warnIfMissed: false);
        await tester.pump();
        expect(readingApi.createdNotes, hasLength(1));

        completer.complete(
          const NoteItem(
            id: 'note-1',
            sourceId: 'src-1',
            note: 'ok',
            createdAt: '2026-12-30T10:00:00Z',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Salvo como nota'), findsOneWidget);
      },
    );

    testWidgets(
      'exibe erro de ApiException ao salvar nota sem limpar histórico de Q&A',
      (tester) async {
        final readingApi =
            _FakeReadingApi(
                qaResponses: const <QaResponse>[
                  QaResponse(
                    sessionId: 'qa-sess-err',
                    messageId: 'm-err-1',
                    status: 'answered',
                    answer: 'Resposta que deve permanecer visível.',
                    searchMode: 'lexical',
                    references: <QaReference>[
                      QaReference(
                        segmentId: 'seg-1',
                        sourceId: 'src-1',
                        sourceTitle: 'Fonte Principal',
                        sourceLanguage: 'pt',
                        startMs: 0,
                        endMs: 4000,
                        formattedRange: '00:00–00:04',
                        quote: 'Trecho importante.',
                        timestampPrecision: 'segment',
                      ),
                    ],
                  ),
                ],
              )
              ..createNoteError = const ApiException(
                500,
                'NOTE_SAVE_FAILED',
                'Falha ao persistir nota na fonte.',
              );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Pergunta preservada?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('qa_save_note_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('qa_save_note_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('qa_error_banner')), findsOneWidget);
        expect(find.text('Falha ao persistir nota na fonte.'), findsOneWidget);
        expect(
          find.text('Resposta que deve permanecer visível.'),
          findsOneWidget,
        );
        expect(find.text('Salvar como nota'), findsOneWidget);
      },
    );

    testWidgets(
      'trunca nota acima de 10.000 caracteres e usa fallback quando não há referências',
      (tester) async {
        final longAnswer = 'A' * 10500;
        final readingApi = _FakeReadingApi(
          qaResponses: <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-long',
              messageId: 'm-long-1',
              status: 'answered',
              answer: longAnswer,
              searchMode: 'lexical',
              references: const <QaReference>[],
            ),
          ],
        );
        final apiClient = _FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-fallback',
              kind: 'media',
              title: 'Fonte Fallback',
              language: 'pt',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Resumo longo?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('qa_save_note_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('qa_save_note_button')));
        await tester.pumpAndSettle();

        // Sem referências: abre seletor com fallback para _sources
        expect(
          find.byKey(const Key('qa_save_note_source_picker_dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('qa_save_note_source_item_src-fallback')),
        );
        await tester.pumpAndSettle();

        expect(readingApi.createdNotes, hasLength(1));
        expect(readingApi.createdNotes.single.sourceId, 'src-fallback');
        expect(
          readingApi.createdNotes.single.note.length,
          lessThanOrEqualTo(10000),
        );
        expect(readingApi.createdNotes.single.note.endsWith('…'), isTrue);
      },
    );

    testWidgets(
      'mostra mensagem útil quando resposta não tem referências nem fontes cadastradas',
      (tester) async {
        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-sess-empty-src',
              messageId: 'm-empty-src',
              status: 'answered',
              answer: 'Resposta sem fontes.',
              searchMode: 'lexical',
              references: <QaReference>[],
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Sem fontes?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('qa_save_note_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('qa_save_note_button')));
        await tester.pumpAndSettle();

        expect(readingApi.createdNotes, isEmpty);
        expect(
          find.text('Nenhuma fonte disponível para salvar a nota.'),
          findsOneWidget,
        );
      },
    );
  });

  group('Tela 10 — Ajustes, Backup e Pareamento', () {
    testWidgets(
      'testar conexão, criar/restaurar backup, gerar código e revogar sessão sem tokens',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi(
          sessions: const <SessionRecord>[
            SessionRecord(
              id: 'sess-mobile-1',
              label: 'Pixel 9 Pro',
              createdAt: '2026-12-25T05:00:00Z',
              expiresAt: '2026-12-26T05:00:00Z',
            ),
          ],
        );
        final stateStore = MemoryClientStateStore(
          baseUrl: 'http://127.0.0.1:8765',
          token: 'super-secret-token-never-shown',
        );

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: stateStore,
            ),
            size: const Size(800, 1800),
          ),
        );
        await tester.pumpAndSettle();

        // Nunca exibe token completo
        expect(
          find.textContaining('super-secret-token-never-shown'),
          findsNothing,
        );

        // Testar conexão
        await tester.ensureVisible(
          find.byKey(const Key('settings_test_provider_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_test_provider_button')),
        );
        await tester.pumpAndSettle();
        expect(readingApi.lastTestedProfile, 'mock');
        expect(
          find.textContaining('Modo demonstração (local) — Configurado'),
          findsOneWidget,
        );
        expect(find.textContaining('mock — configured'), findsNothing);

        // Criar backup
        await tester.ensureVisible(
          find.byKey(const Key('settings_create_backup_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_create_backup_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('destilador-2026-12-25.sqlite3'),
          findsOneWidget,
        );
        expect(find.textContaining('SHA-256'), findsNothing);
        await tester.ensureVisible(
          find.byKey(const Key('settings_backup_technical_details')),
        );
        await tester.tap(
          find.byKey(const Key('settings_backup_technical_details')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('abc123def456'), findsOneWidget);

        // Restaurar backup
        await tester.ensureVisible(
          find.byKey(const Key('settings_restore_backup_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_restore_backup_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_restore_confirm_button')),
        );
        await tester.pumpAndSettle();
        expect(
          readingApi.lastRestoredFilename,
          'destilador-2026-12-25.sqlite3',
        );
        expect(readingApi.lastRestoredExpectedSha256, 'abc123def456');

        // Gerar código de pareamento
        await tester.ensureVisible(
          find.byKey(const Key('settings_generate_pairing_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_generate_pairing_button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('482913'), findsOneWidget);

        // Revogar sessão (com diálogo de confirmação)
        await tester.ensureVisible(
          find.byKey(const Key('settings_revoke_session_sess-mobile-1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_revoke_session_sess-mobile-1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();
        expect(readingApi.lastRevokedSessionId, 'sess-mobile-1');
        expect(find.text('Pixel 9 Pro'), findsNothing);
      },
    );

    testWidgets(
      'usa provider_profile, exibe sessões revogadas sem botão e reverte toggle em falha',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi(
          initialProviderProfile: 'local_ollama',
          sessions: const <SessionRecord>[
            SessionRecord(
              id: 'sess-active',
              label: 'Desktop Ativo',
              createdAt: '2026-12-25T05:00:00Z',
              expiresAt: '2026-12-26T05:00:00Z',
            ),
            SessionRecord(
              id: 'sess-revoked',
              label: 'Celular Antigo',
              createdAt: '2026-12-24T05:00:00Z',
              expiresAt: '2026-12-25T05:00:00Z',
              revokedAt: '2026-12-24T12:00:00Z',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
            ),
            size: const Size(800, 1800),
          ),
        );
        await tester.pumpAndSettle();

        // local_ollama selecionado inicialmente e testProvider mapeia para 'ollama'
        final ollamaChip = tester.widget<ChoiceChip>(
          find.byKey(const Key('settings_provider_local_ollama')),
        );
        expect(ollamaChip.selected, isTrue);

        await tester.tap(
          find.byKey(const Key('settings_test_provider_button')),
        );
        await tester.pumpAndSettle();
        expect(readingApi.lastTestedProfile, 'ollama');

        // Trocar para mock envia provider_profile (nunca default_provider)
        await tester.tap(find.byKey(const Key('settings_provider_mock')));
        await tester.pumpAndSettle();
        expect(readingApi.patchedSettings.last, <String, dynamic>{
          'provider_profile': 'mock',
        });

        // Sessão revogada exibe badge Revogada e NÃO tem botão Revogar
        await tester.scrollUntilVisible(
          find.text('Celular Antigo'),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Celular Antigo'), findsOneWidget);
        expect(
          find.byKey(const Key('settings_session_revoked_sess-revoked')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_revoke_session_sess-revoked')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('settings_revoke_session_sess-active')),
          findsOneWidget,
        );

        // Falha no PATCH reverte toggle de privacidade e exibe banner de erro
        readingApi.failPatchSettings = true;
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_remote_toggle')),
          -300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_remote_toggle')));
        await tester.pumpAndSettle();

        final remoteTile = tester.widget<SwitchListTile>(
          find.byKey(const Key('settings_remote_toggle')),
        );
        expect(remoteTile.value, isFalse);
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_error_banner')),
          -300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_error_banner')), findsOneWidget);
        expect(find.text('Falha ao gravar.'), findsOneWidget);
      },
    );

    testWidgets(
      'desconectar dispositivo local exige confirmação com botão danger e respeita cancelamento/aceite',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi();
        final stateStore = MemoryClientStateStore(
          baseUrl: 'http://192.168.1.24:8765',
          token: 'paired-token-123',
        );
        var authUpdatedCalls = 0;

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: stateStore,
              isMobileCompanion: true,
              onAuthUpdated: () => authUpdatedCalls++,
            ),
            size: const Size(420, 900),
          ),
        );
        await tester.pumpAndSettle();

        final disconnectBtn = tester.widget<OutlinedButton>(
          find.byKey(const Key('settings_disconnect_local_button')),
        );
        expect(
          disconnectBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          DestiladorThemeColors.dark.danger,
        );
        expect(
          disconnectBtn.style?.side?.resolve(<WidgetState>{})?.color,
          DestiladorThemeColors.dark.danger,
        );

        // Cancelar mantém o token e não chama onAuthUpdated
        await tester.tap(
          find.byKey(const Key('settings_disconnect_local_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('destructive_confirm_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(await stateStore.loadToken(), 'paired-token-123');
        expect(authUpdatedCalls, 0);

        // Aceitar remove o token e chama onAuthUpdated
        await tester.tap(
          find.byKey(const Key('settings_disconnect_local_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();
        expect(await stateStore.loadToken(), isNull);
        expect(authUpdatedCalls, 1);
        expect(
          find.text('Dispositivo desconectado localmente.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'restaurar backup usa estilo danger, valida campo vazio, sincroniza ChoiceChip e recarrega estado',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi(
          backups: const <BackupInfo>[
            BackupInfo(
              backupId: 'bkp-old',
              filename: 'destilador-2026-12-20.sqlite3',
              dbSha256: 'sha-old-123',
              bytes: 4096,
              createdAt: '2026-12-20T10:00:00Z',
            ),
          ],
        );
        var authUpdatedCalls = 0;

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
              onAuthUpdated: () => authUpdatedCalls++,
            ),
            size: const Size(800, 1800),
          ),
        );
        await tester.pumpAndSettle();

        final initialSettingsCalls = readingApi.getSettingsCalls;
        final initialSessionsCalls = readingApi.listSessionsCalls;
        final initialBackupsCalls = readingApi.listBackupsCalls;

        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_restore_backup_button')),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_restore_backup_button')),
        );
        await tester.pumpAndSettle();

        // Estilo danger no botão de confirmação
        final confirmBtn = tester.widget<FilledButton>(
          find.byKey(const Key('settings_restore_confirm_button')),
        );
        expect(
          confirmBtn.style?.backgroundColor?.resolve(<WidgetState>{}),
          DestiladorThemeColors.dark.danger,
        );
        expect(
          confirmBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          DestiladorThemeColors.dark.onDanger,
        );

        // ChoiceChip inicialmente selecionado, desmarca ao editar campo
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(
                  const Key(
                    'settings_backup_choice_destilador-2026-12-20.sqlite3',
                  ),
                ),
              )
              .selected,
          isTrue,
        );

        await tester.enterText(
          find.byKey(const Key('settings_restore_filename_field')),
          '',
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(
                  const Key(
                    'settings_backup_choice_destilador-2026-12-20.sqlite3',
                  ),
                ),
              )
              .selected,
          isFalse,
        );

        // Tentar confirmar vazio exibe erro inline e não fecha o diálogo
        await tester.tap(
          find.byKey(const Key('settings_restore_confirm_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Informe o nome do arquivo de backup.'),
          findsOneWidget,
        );
        expect(readingApi.lastRestoredFilename, isNull);

        // Selecionar chip novamente e confirmar restauração
        await tester.tap(
          find.byKey(
            const Key('settings_backup_choice_destilador-2026-12-20.sqlite3'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_restore_confirm_button')),
        );
        await tester.pumpAndSettle();

        expect(
          readingApi.lastRestoredFilename,
          'destilador-2026-12-20.sqlite3',
        );
        expect(readingApi.lastRestoredExpectedSha256, 'sha-old-123');
        expect(readingApi.getSettingsCalls, greaterThan(initialSettingsCalls));
        expect(readingApi.listSessionsCalls, greaterThan(initialSessionsCalls));
        expect(readingApi.listBackupsCalls, greaterThan(initialBackupsCalls));
        expect(authUpdatedCalls, 1);
        expect(
          find.text('Backup restaurado: destilador-2026-12-20.sqlite3'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'feedback fixo com liveRegion permanece visível ao rolar e pode ser dispensado (>= 48 dp)',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi();

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
            ),
            size: const Size(420, 640),
          ),
        );
        await tester.pumpAndSettle();

        // Rolar até Criar backup lá embaixo e acionar
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_create_backup_button')),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_create_backup_button')),
        );
        await tester.pumpAndSettle();

        // Banner de status está fixo no topo e visível sem precisar rolar para cima
        final statusFinder = find.byKey(const Key('settings_status_banner'));
        expect(statusFinder, findsOneWidget);
        expect(tester.getTopLeft(statusFinder).dy, lessThan(200));

        // Envolvido por Semantics(liveRegion: true)
        final liveRegionFinder = find.ancestor(
          of: statusFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        );
        expect(liveRegionFinder, findsOneWidget);

        // Botão de dispensar >= 48 dp remove o banner
        final dismissFinder = find.byKey(
          const Key('settings_status_dismiss_button'),
        );
        final dismissSize = tester.getSize(dismissFinder);
        expect(dismissSize.width, greaterThanOrEqualTo(48));
        expect(dismissSize.height, greaterThanOrEqualTo(48));
        await tester.tap(dismissFinder);
        await tester.pumpAndSettle();
        expect(statusFinder, findsNothing);
      },
    );

    testWidgets(
      'valida URL com esquema http/https e host, recarrega após salvar e chama onAuthUpdated uma vez mesmo se reload falhar',
      (tester) async {
        final apiClient = _FakeApiClient();
        final readingApi = _FakeReadingApi();
        final stateStore = MemoryClientStateStore(
          baseUrl: 'http://127.0.0.1:8765',
        );
        var authUpdatedCalls = 0;

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: apiClient,
              readingApi: readingApi,
              stateStore: stateStore,
              onAuthUpdated: () => authUpdatedCalls++,
            ),
            size: const Size(800, 1200),
          ),
        );
        await tester.pumpAndSettle();

        // Esquema inválido
        await tester.enterText(
          find.byKey(const Key('settings_base_url_field')),
          'ftp://192.168.1.24:8765',
        );
        await tester.tap(find.byKey(const Key('settings_save_url_button')));
        await tester.pumpAndSettle();
        expect(
          find.text('Informe uma URL válida com http:// ou https:// e host.'),
          findsOneWidget,
        );
        expect(await stateStore.loadBaseUrl(), 'http://127.0.0.1:8765');
        expect(authUpdatedCalls, 0);

        // Host vazio
        await tester.enterText(
          find.byKey(const Key('settings_base_url_field')),
          'http://',
        );
        await tester.tap(find.byKey(const Key('settings_save_url_button')));
        await tester.pumpAndSettle();
        expect(
          find.text('Informe uma URL válida com http:// ou https:// e host.'),
          findsOneWidget,
        );
        expect(authUpdatedCalls, 0);

        // URL válida com falha de reload: salva, tenta recarregar e chama onAuthUpdated apenas uma vez
        readingApi.failGetSettings = true;
        final beforeReloadCalls = readingApi.getSettingsCalls;
        await tester.enterText(
          find.byKey(const Key('settings_base_url_field')),
          'https://meu-pc.local:8765',
        );
        await tester.tap(find.byKey(const Key('settings_save_url_button')));
        await tester.pumpAndSettle();
        expect(await stateStore.loadBaseUrl(), 'https://meu-pc.local:8765');
        expect(readingApi.getSettingsCalls, beforeReloadCalls + 1);
        expect(authUpdatedCalls, 1);
        expect(
          find.text('Motor indisponível no novo endereço.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'código de pareamento usa SelectableText e botão Copiar código envia para área de transferência',
      (tester) async {
        String? clipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                clipboardText = args['text']?.toString();
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: _FakeApiClient(),
              readingApi: _FakeReadingApi(),
              stateStore: MemoryClientStateStore(),
            ),
            size: const Size(800, 1800),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_generate_pairing_button')),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_generate_pairing_button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_pairing_code_value')),
          findsOneWidget,
        );
        expect(
          tester.widget(find.byKey(const Key('settings_pairing_code_value'))),
          isA<SelectableText>(),
        );

        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_copy_pairing_code_button')),
          200.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_copy_pairing_code_button')),
        );
        await tester.pumpAndSettle();
        expect(clipboardText, '482913');
        expect(find.text('Código de pareamento copiado.'), findsOneWidget);
      },
    );

    testWidgets(
      'falha ao listar backups é não bloqueante, exibe retry e lista backups inline após recuperação',
      (tester) async {
        final readingApi = _FakeReadingApi(
          backups: const <BackupInfo>[
            BackupInfo(
              backupId: 'bkp-1',
              filename: 'destilador-2026-12-22.sqlite3',
              dbSha256: 'deadbeef',
              bytes: 16384,
              createdAt: '2026-12-22T09:00:00Z',
            ),
          ],
        )..failListBackups = true;

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
            ),
            size: const Size(800, 1800),
          ),
        );
        await tester.pumpAndSettle();

        // Erro no bloco de backups, sem bloquear o restante da tela
        expect(find.byKey(const Key('settings_error_banner')), findsNothing);
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_backups_error')),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_backups_error')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_backups_retry_button')),
          findsOneWidget,
        );

        // Retry após motor responder lista os backups inline
        readingApi.failListBackups = false;
        await tester.tap(
          find.byKey(const Key('settings_backups_retry_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_backups_error')), findsNothing);
        expect(
          find.byKey(
            const Key('settings_backup_item_destilador-2026-12-22.sqlite3'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('destilador-2026-12-22.sqlite3'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'modo companheiro móvel promove pareamento, exibe detalhes somente leitura e oculta controles desktop',
      (tester) async {
        final readingApi = _FakeReadingApi(
          initialProviderProfile: 'local_ollama',
          sessions: const <SessionRecord>[
            SessionRecord(
              id: 'sess-phone',
              label: 'Pixel 9 Pro',
              createdAt: '2026-12-25 05:00',
              expiresAt: '2026-12-26 05:00',
            ),
          ],
        );
        var pairTapped = false;

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(
                baseUrl: 'http://192.168.1.24:8765',
                token: 'tok-mobile',
              ),
              isMobileCompanion: true,
              onConnectOrPair: () => pairTapped = true,
            ),
            size: const Size(420, 1200),
          ),
        );
        await tester.pumpAndSettle();

        // Cartão de pareamento no topo com Conectar / Parear, Testar conexão e Desconectar
        expect(find.text('Pareamento com o computador'), findsOneWidget);
        expect(
          find.text('Computador conectado: 192.168.1.24:8765'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_connect_pair_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_test_provider_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_disconnect_local_button')),
          findsOneWidget,
        );

        // Detalhes somente leitura do motor pareado
        expect(
          find.byKey(const Key('settings_paired_host_details_card')),
          findsOneWidget,
        );
        expect(find.text('Detalhes do motor pareado'), findsOneWidget);
        expect(find.text('Local neste computador (padrão)'), findsOneWidget);
        expect(find.text('Desativado'), findsOneWidget);

        // Sessões mantidas
        await tester.scrollUntilVisible(
          find.text('Pixel 9 Pro'),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Sessões'), findsOneWidget);
        expect(find.text('Pixel 9 Pro'), findsOneWidget);

        // Controles exclusivos de desktop ocultos no modo companheiro
        expect(find.byKey(const Key('settings_base_url_field')), findsNothing);
        expect(
          find.byKey(const Key('settings_provider_local_ollama')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('settings_create_backup_button')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('settings_restore_backup_button')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('settings_generate_pairing_button')),
          findsNothing,
        );

        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_connect_pair_button')),
          -300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_connect_pair_button')));
        await tester.pumpAndSettle();
        expect(pairTapped, isTrue);

        await tester.tap(
          find.byKey(const Key('settings_test_provider_button')),
        );
        await tester.pumpAndSettle();
        expect(readingApi.lastTestedProfile, 'ollama');
        expect(find.text('Conexão com o motor confirmada.'), findsOneWidget);
      },
    );
  });

  group('Acessibilidade 360x800 com TextScaler 2.0', () {
    testWidgets('Tela 07 sem overflow e botões >= 48 dp', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapScreen(
          SearchScreen(
            readingApi: _FakeReadingApi(),
            onOpenHit: (_, _, _, _, _) {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final btnSize = tester.getSize(
        find.byKey(const Key('search_submit_button')),
      );
      expect(btnSize.height, greaterThanOrEqualTo(48));
      expect(btnSize.width, greaterThanOrEqualTo(48));
    });

    testWidgets('Tela 08 sem overflow e botões >= 48 dp', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapScreen(
          QaScreen(
            apiClient: _FakeApiClient(),
            readingApi: _FakeReadingApi(),
            onOpenReference: (_, _, _, _, _) {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final scopeBtn = tester.getSize(find.byKey(const Key('qa_scope_button')));
      final sendBtn = tester.getSize(find.byKey(const Key('qa_send_button')));
      expect(scopeBtn.height, greaterThanOrEqualTo(48));
      expect(sendBtn.height, greaterThanOrEqualTo(48));
    });

    testWidgets(
      'Tela 08 com resposta e botão Salvar como nota sem overflow e >= 48 dp',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final readingApi = _FakeReadingApi(
          qaResponses: const <QaResponse>[
            QaResponse(
              sessionId: 'qa-a11y',
              messageId: 'm-a11y',
              status: 'answered',
              answer: 'Resposta verificada para acessibilidade.',
              searchMode: 'lexical',
              references: <QaReference>[
                QaReference(
                  segmentId: 'seg-1',
                  sourceId: 'src-1',
                  sourceTitle: 'Aula Acessibilidade',
                  sourceLanguage: 'pt',
                  startMs: 1000,
                  endMs: 5000,
                  formattedRange: '00:01–00:05',
                  quote: 'Botões acessíveis têm altura mínima de 48 dp.',
                  timestampPrecision: 'segment',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapScreen(
            QaScreen(
              apiClient: _FakeApiClient(),
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
            size: const Size(360, 800),
            textScale: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Como garantir acessibilidade?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final saveBtn = find.byKey(const Key('qa_save_note_button'));
        final copyBtn = find.byKey(const Key('qa_copy_citations_button'));
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        expect(tester.getSize(saveBtn).height, greaterThanOrEqualTo(48));
        expect(tester.getSize(copyBtn).height, greaterThanOrEqualTo(48));
      },
    );

    testWidgets('Tela 10 sem overflow e botões >= 48 dp', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapScreen(
          SettingsScreen(
            apiClient: _FakeApiClient(),
            readingApi: _FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final saveBtn = tester.getSize(
        find.byKey(const Key('settings_save_url_button')),
      );
      expect(saveBtn.height, greaterThanOrEqualTo(48));
    });

    testWidgets(
      'Tela 10 modo companheiro móvel sem overflow e botões >= 48 dp em 360x800 com TextScaler 2.0',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapScreen(
            SettingsScreen(
              apiClient: _FakeApiClient(),
              readingApi: _FakeReadingApi(
                initialProviderProfile: 'local_ollama',
                sessions: const <SessionRecord>[
                  SessionRecord(
                    id: 'sess-1',
                    label: 'Pixel 9 Pro',
                    createdAt: '2026-12-25 05:00',
                    expiresAt: '2026-12-26 05:00',
                  ),
                ],
              ),
              stateStore: MemoryClientStateStore(
                baseUrl: 'http://192.168.1.24:8765',
                token: 'tok-mobile',
              ),
              isMobileCompanion: true,
              onConnectOrPair: () {},
            ),
            size: const Size(360, 800),
            textScale: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final pairBtn = tester.getSize(
          find.byKey(const Key('settings_connect_pair_button')),
        );
        final testBtn = tester.getSize(
          find.byKey(const Key('settings_test_provider_button')),
        );
        final disconnectBtn = tester.getSize(
          find.byKey(const Key('settings_disconnect_local_button')),
        );
        expect(pairBtn.height, greaterThanOrEqualTo(48));
        expect(testBtn.height, greaterThanOrEqualTo(48));
        expect(disconnectBtn.height, greaterThanOrEqualTo(48));
      },
    );
  });

  group('Tela 10 — Estado do motor pareado e avisos', () {
    const offline = ApiException(503, 'ENGINE_OFFLINE', 'Motor fora do ar.');

    Future<_FakeReadingApi> openSettings(
      WidgetTester tester, {
      bool offlineAtStart = false,
      bool mobile = true,
      Size size = const Size(420, 900),
      double textScale = 1,
      String? token = 'tok-mobile',
      List<BackupInfo> backups = const <BackupInfo>[],
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final readingApi = _FakeReadingApi(
        backups: backups,
        sessions: const <SessionRecord>[
          SessionRecord(
            id: 'sess-1',
            label: 'Pixel 9 Pro',
            createdAt: '2026-12-25 05:00',
            expiresAt: '2026-12-26 05:00',
          ),
        ],
      )..failGetSettings = offlineAtStart;
      await tester.pumpWidget(
        _wrapScreen(
          SettingsScreen(
            apiClient: _FakeApiClient(),
            readingApi: readingApi,
            stateStore: MemoryClientStateStore(
              baseUrl: 'http://192.168.1.24:8765',
              token: token,
            ),
            isMobileCompanion: mobile,
          ),
          size: size,
          textScale: textScale,
        ),
      );
      await tester.pumpAndSettle();
      return readingApi;
    }

    Future<void> tapTestConnection(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('settings_test_provider_button')));
      await tester.pumpAndSettle();
    }

    testWidgets('desconectar mostra não pareado e limpa sessões', (
      tester,
    ) async {
      await openSettings(tester);
      expect(find.text('Rede privada · Online'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('settings_disconnect_local_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
      await tester.pumpAndSettle();
      expect(find.text('Rede privada · Online'), findsNothing);
      expect(find.text('Não pareado'), findsOneWidget);
      expect(find.text('Nenhum computador pareado'), findsOneWidget);
      expect(find.text('Pixel 9 Pro'), findsNothing);
    });

    testWidgets('sem token e sem resposta aparece como não pareado', (
      tester,
    ) async {
      await openSettings(tester, offlineAtStart: true, token: null);
      expect(find.text('Não pareado'), findsOneWidget);
    });

    testWidgets('teste de conexão reflete o estado real do motor', (
      tester,
    ) async {
      final api = await openSettings(tester, offlineAtStart: true);
      api.testProviderError = offline;
      expect(find.text('Rede privada · Offline'), findsOneWidget);
      await tapTestConnection(tester);
      expect(find.text('Rede privada · Offline'), findsOneWidget);
      expect(find.text('Motor fora do ar.'), findsOneWidget);

      // Volta a responder: passa para Online.
      api
        ..failGetSettings = false
        ..testProviderError = null;
      await tapTestConnection(tester);
      expect(find.text('Rede privada · Online'), findsOneWidget);
      expect(find.text('Conexão com o motor confirmada.'), findsOneWidget);

      // Erro 4xx veio do próprio motor, que segue online.
      api.testProviderError = const ApiException(422, 'X', 'Chave ausente.');
      await tapTestConnection(tester);
      expect(find.text('Rede privada · Online'), findsOneWidget);

      api.testProviderError = offline;
      await tapTestConnection(tester);
      expect(find.text('Rede privada · Offline'), findsOneWidget);
    });

    testWidgets('restauração concluída é informada mesmo se a recarga falhar', (
      tester,
    ) async {
      final api = await openSettings(
        tester,
        mobile: false,
        size: const Size(900, 1600),
        backups: const <BackupInfo>[
          BackupInfo(
            backupId: 'bkp',
            filename: 'destilador.sqlite3',
            dbSha256: 'sha',
            bytes: 1,
            createdAt: '',
          ),
        ],
      );
      api.failGetSettings = true;
      await tester.tap(find.byKey(const Key('settings_restore_backup_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('settings_restore_confirm_button')),
      );
      await tester.pumpAndSettle();
      expect(api.lastRestoredFilename, 'destilador.sqlite3');
      expect(
        find.text('Backup restaurado: destilador.sqlite3'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings_error_banner')), findsOneWidget);
    });

    testWidgets('celular deitado com texto 200% mantém área útil', (
      tester,
    ) async {
      await openSettings(
        tester,
        offlineAtStart: true,
        size: const Size(800, 360),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('settings_error_banner')), findsOneWidget);
      final list = tester.getSize(
        find.byKey(const Key('settings_content_list')),
      );
      expect(list.height, greaterThanOrEqualTo(360 * 0.6));
    });

    testWidgets('parear outro computador atualiza Ajustes já aberto', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        DestiladorApp(
          apiClient: _FakeApiClient(),
          readingApi: _FakeReadingApi(),
          stateStore: MemoryClientStateStore(
            baseUrl: 'http://192.168.1.24:8765',
          ),
          requireInitialPairing: false,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ajustes').first);
      await tester.pumpAndSettle();
      final urlField = find.byKey(const Key('settings_base_url_field'));
      expect(
        tester.widget<TextField>(urlField).controller!.text,
        'http://192.168.1.24:8765',
      );

      await tester.tap(find.byKey(const Key('shell_pair_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('pair_base_url_field')),
        'http://192.168.1.50:8765',
      );
      await tester.enterText(
        find.byKey(const Key('pair_credential_field')),
        '123456',
      );
      await tester.tap(find.byKey(const Key('pair_submit_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connect_pair_dialog')), findsNothing);
      expect(
        tester.widget<TextField>(urlField).controller!.text,
        'http://192.168.1.50:8765',
      );
    });
  });
}
