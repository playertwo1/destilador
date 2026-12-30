import 'dart:io';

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

class _FakeReadingApi implements DestiladorReadingApi {
  _FakeReadingApi({
    this.searchResponse,
    this.qaResponses = const <QaResponse>[],
    this.sessions = const <SessionRecord>[],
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
  bool failPatchSettings = false;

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
  }) => throw UnimplementedError();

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
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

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
  Future<Map<String, dynamic>> getSettings() async =>
      Map<String, dynamic>.from(settings);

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
  Future<List<SessionRecord>> listSessions() async => sessions;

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
          find.textContaining('Modo demonstração (local) — Disponível'),
          findsOneWidget,
        );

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
          findsWidgets,
        );
        await tester.ensureVisible(
          find.byKey(const Key('settings_backup_tech_details')),
        );
        await tester.tap(find.byKey(const Key('settings_backup_tech_details')));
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
  });
}
