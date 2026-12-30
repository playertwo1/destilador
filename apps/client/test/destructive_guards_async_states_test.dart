import 'dart:async';

import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/lenses/custom_lens_dialog.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/settings/settings_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(
  Widget child, {
  Size size = const Size(420, 840),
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

class _FakeApi extends DestiladorApiClient implements DestiladorCollectionsApi {
  _FakeApi({
    this.sources = const <SourceItem>[],
    this.lenses = const <LensItem>[],
    this.collections = const <CollectionItem>[],
    this.currentJob,
  });

  List<SourceItem> sources;
  List<LensItem> lenses;
  List<CollectionItem> collections;
  List<TagItem> tags = const <TagItem>[];
  JobStatus? currentJob;

  bool failListSources = false;
  bool failListLenses = false;
  bool failListGroups = false;
  Completer<void>? attachCompleter;

  int listSourcesCalls = 0;
  int listLensesCalls = 0;
  int listCollectionsCalls = 0;
  int cancelJobCalls = 0;
  int attachCalls = 0;

  @override
  Future<Map<String, dynamic>> health() async => <String, dynamic>{
    'status': 'ok',
  };

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async {
    listSourcesCalls += 1;
    if (failListSources) {
      throw const ApiException(
        500,
        'SOURCES_ERROR',
        'Falha ao carregar fontes.',
      );
    }
    return sources;
  }

  @override
  Future<List<LensItem>> listLenses() async {
    listLensesCalls += 1;
    if (failListLenses) {
      throw const ApiException(
        500,
        'LENSES_ERROR',
        'Falha ao carregar lentes.',
      );
    }
    return lenses;
  }

  @override
  Future<List<CollectionItem>> listCollections() async {
    listCollectionsCalls += 1;
    if (failListGroups) {
      throw const ApiException(
        500,
        'COLLECTIONS_ERROR',
        'Falha ao carregar coleções.',
      );
    }
    return collections;
  }

  @override
  Future<List<TagItem>> listTags() async {
    if (failListGroups) {
      throw const ApiException(500, 'TAGS_ERROR', 'Falha ao carregar tags.');
    }
    return tags;
  }

  @override
  Future<CollectionItem> createCollection({
    required String name,
    String description = '',
  }) async {
    final item = CollectionItem(id: 'col-new', name: name);
    collections = <CollectionItem>[...collections, item];
    return item;
  }

  @override
  Future<CollectionItem> renameCollection(
    String collectionId, {
    required String name,
    String? description,
  }) => throw UnimplementedError();

  @override
  Future<void> deleteCollection(String collectionId) async {}

  @override
  Future<void> attachSourcesToCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {
    attachCalls += 1;
    if (attachCompleter != null) {
      await attachCompleter!.future;
    }
  }

  @override
  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<TagItem> createTag({required String name}) async {
    final item = TagItem(id: 'tag-new', name: name);
    tags = <TagItem>[...tags, item];
    return item;
  }

  @override
  Future<TagItem> renameTag(String tagId, {required String name}) =>
      throw UnimplementedError();

  @override
  Future<void> deleteTag(String tagId) async {}

  @override
  Future<void> attachSourcesToTag(String tagId, List<String> sourceIds) async {}

  @override
  Future<void> detachSourcesFromTag(
    String tagId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<JobStatus> getJob(String jobId) async {
    return currentJob ??
        JobStatus(
          jobId: jobId,
          sourceId: 'src-1',
          state: 'running',
          stage: 'transcribing',
          workDone: 3,
          workTotal: 10,
        );
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async {
    cancelJobCalls += 1;
    final canceled = JobStatus(
      jobId: jobId,
      sourceId: currentJob?.sourceId ?? 'src-1',
      state: 'canceled',
      stage: 'transcribing',
      canRetry: true,
    );
    currentJob = canceled;
    return canceled;
  }

  @override
  Future<JobStatus> retryJob(String jobId) => throw UnimplementedError();

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  }) async {
    return LensItem(
      id: 'lens-custom-1',
      key: key,
      title: title,
      description: description,
      prompt: prompt,
      enabled: true,
    );
  }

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
  }) => throw UnimplementedError();

  @override
  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  }) => throw UnimplementedError();

  @override
  Future<UploadResult> uploadFile({
    required String filePath,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    List<int>? bytes,
    String? filename,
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
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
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
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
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

  @override
  Future<String> exchangePairingCode(String code, String deviceName) =>
      throw UnimplementedError();
}

class _FakeReadingApi extends DestiladorReadingApi {
  _FakeReadingApi({
    this.insightsResponse,
    List<NoteItem>? notes,
    List<HighlightItem>? highlights,
    this.transcripts = const <TranscriptInfo>[],
    this.segments = const <SegmentItem>[],
    List<SessionRecord>? sessions,
  }) : notes = List<NoteItem>.from(notes ?? const <NoteItem>[]),
       highlights = List<HighlightItem>.from(
         highlights ?? const <HighlightItem>[],
       ),
       sessions = List<SessionRecord>.from(sessions ?? const <SessionRecord>[]);

  SourceInsightsResponse? insightsResponse;
  List<NoteItem> notes;
  List<HighlightItem> highlights;
  List<TranscriptInfo> transcripts;
  List<SegmentItem> segments;
  List<SessionRecord> sessions;

  bool failListHighlights = false;
  bool failListTranscripts = false;
  bool failGetSettings = false;
  Completer<void>? deleteNoteCompleter;
  Completer<void>? deleteHighlightCompleter;
  Completer<QaResponse>? askQaCompleter;
  Completer<List<TranscriptInfo>>? listTranscriptsCompleter;

  int deleteNoteCalls = 0;
  int deleteHighlightCalls = 0;
  int listHighlightsCalls = 0;
  int revokeSessionCalls = 0;
  int getSettingsCalls = 0;

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async {
    return insightsResponse ??
        SourceInsightsResponse(
          sourceId: sourceId,
          items: const <InsightItem>[],
          relevanceMap: const <RelevanceBucket>[],
        );
  }

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async =>
      List<NoteItem>.from(notes);

  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) async {
    final created = NoteItem(
      id: 'note-new',
      sourceId: sourceId,
      note: note,
      createdAt: '2026-12-26T00:00:00Z',
      insightId: insightId,
    );
    notes.add(created);
    return created;
  }

  @override
  Future<void> deleteNote(String noteId) async {
    deleteNoteCalls += 1;
    if (deleteNoteCompleter != null) {
      await deleteNoteCompleter!.future;
    }
    notes.removeWhere((n) => n.id == noteId);
  }

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async {
    listHighlightsCalls += 1;
    if (failListHighlights) {
      throw const ApiException(
        500,
        'HIGHLIGHTS_ERROR',
        'Falha ao carregar destaques.',
      );
    }
    return List<HighlightItem>.from(highlights);
  }

  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) async {
    final item = HighlightItem(
      id: 'hl-new',
      sourceId: sourceId,
      transcriptId: 'tr-1',
      segmentId: segmentId,
      startMs: 0,
      endMs: 5000,
      formattedRange: '00:00–00:05',
      quote: quote ?? '',
      createdAt: '2026-12-26T00:00:00Z',
      note: note,
    );
    highlights.add(item);
    return item;
  }

  @override
  Future<void> deleteHighlight(String highlightId) async {
    deleteHighlightCalls += 1;
    if (deleteHighlightCompleter != null) {
      await deleteHighlightCompleter!.future;
    }
    highlights.removeWhere((h) => h.id == highlightId);
  }

  @override
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) async => null;

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async {
    if (listTranscriptsCompleter != null) {
      return listTranscriptsCompleter!.future;
    }
    if (failListTranscripts) {
      throw const ApiException(
        500,
        'TRANSCRIPT_ERROR',
        'Falha ao carregar transcrição.',
      );
    }
    return transcripts;
  }

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async => segments;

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
  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  }) async {
    if (askQaCompleter != null) {
      return askQaCompleter!.future;
    }
    return QaResponse(
      sessionId: sessionId ?? 'qa-sess-1',
      messageId: 'msg-1',
      status: 'answered',
      answer: 'Resposta citada com evidência verificada.',
      searchMode: 'lexical',
      references: const <QaReference>[
        QaReference(
          sourceId: 'src-1',
          sourceTitle: 'Entrevista',
          sourceLanguage: 'pt',
          segmentId: 'seg-1',
          startMs: 1000,
          endMs: 5000,
          formattedRange: '00:01–00:05',
          quote: 'Trecho comprovado.',
          timestampPrecision: 'segment',
        ),
      ],
    );
  }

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
    getSettingsCalls += 1;
    if (failGetSettings) {
      throw const ApiException(
        500,
        'SETTINGS_ERROR',
        'Falha ao carregar ajustes do motor.',
      );
    }
    return <String, dynamic>{
      'provider_profile': 'local_ollama',
      'remote_enabled': false,
      'integrations_enabled': false,
    };
  }

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async {
    return updates;
  }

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
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();

  @override
  Future<List<SessionRecord>> listSessions() async =>
      List<SessionRecord>.from(sessions);

  @override
  Future<void> revokeSession(String sessionId) async {
    revokeSessionCalls += 1;
    sessions.removeWhere((s) => s.id == sessionId);
  }
}

void main() {
  group('Destructive guards and per-item busy tracking', () {
    testWidgets(
      'ResultScreen exige confirmação e bloqueia cliques duplicados ao excluir nota e destaque',
      (tester) async {
        final noteCompleter = Completer<void>();
        final hlCompleter = Completer<void>();
        final readingApi = _FakeReadingApi(
          notes: const <NoteItem>[
            NoteItem(
              id: 'note-1',
              sourceId: 'src-1',
              note: 'Revisar citação sobre latência',
              createdAt: '2026-12-26T00:00:00Z',
            ),
          ],
          highlights: const <HighlightItem>[
            HighlightItem(
              id: 'hl-1',
              sourceId: 'src-1',
              transcriptId: 'tr-1',
              segmentId: 'seg-1',
              startMs: 12000,
              endMs: 25000,
              formattedRange: '00:12–00:25',
              quote: 'Trecho importante',
              createdAt: '2026-12-26T00:00:00Z',
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(420, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            ResultScreen(
              readingApi: readingApi,
              sourceId: 'src-1',
              sourceTitle: 'Entrevista sobre arquitetura local',
              onOpenEvidence: (_, _, _, _) {},
            ),
            size: const Size(420, 1400),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Cancelar exclusão de nota não chama API
        await tester.ensureVisible(
          find.byKey(const Key('result-delete-note-note-1')),
        );
        await tester.tap(find.byKey(const Key('result-delete-note-note-1')));
        await tester.pumpAndSettle();
        expect(find.text('Excluir nota pessoal?'), findsOneWidget);

        // Verifica alvos >= 48 dp nos botões do diálogo
        final cancelBox = tester.getSize(
          find.byKey(const Key('destructive_confirm_cancel')),
        );
        final acceptBox = tester.getSize(
          find.byKey(const Key('destructive_confirm_accept')),
        );
        expect(cancelBox.height, greaterThanOrEqualTo(48));
        expect(acceptBox.height, greaterThanOrEqualTo(48));

        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(readingApi.deleteNoteCalls, 0);
        expect(find.text('Revisar citação sobre latência'), findsOneWidget);

        // 2. Confirmar exclusão de nota ativa busy guard contra toques repetidos
        readingApi.deleteNoteCompleter = noteCompleter;
        await tester.tap(find.byKey(const Key('result-delete-note-note-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pump();

        expect(readingApi.deleteNoteCalls, 1);
        final noteBtn = tester.widget<IconButton>(
          find.byKey(const Key('result-delete-note-note-1')),
        );
        expect(noteBtn.onPressed, isNull);
        await tester.tap(
          find.byKey(const Key('result-delete-note-note-1')),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(readingApi.deleteNoteCalls, 1);

        noteCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.text('Revisar citação sobre latência'), findsNothing);

        // 3. Cancelar exclusão de destaque não chama API; confirmar aplica busy guard
        await tester.ensureVisible(
          find.byKey(const Key('result-delete-highlight-hl-1')),
        );
        await tester.tap(find.byKey(const Key('result-delete-highlight-hl-1')));
        await tester.pumpAndSettle();
        expect(find.text('Excluir destaque salvo?'), findsOneWidget);
        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(readingApi.deleteHighlightCalls, 0);

        readingApi.deleteHighlightCompleter = hlCompleter;
        await tester.tap(find.byKey(const Key('result-delete-highlight-hl-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pump();
        expect(readingApi.deleteHighlightCalls, 1);
        final hlBtn = tester.widget<IconButton>(
          find.byKey(const Key('result-delete-highlight-hl-1')),
        );
        expect(hlBtn.onPressed, isNull);

        hlCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('result-highlight-hl-1')), findsNothing);
      },
    );

    testWidgets(
      'TranscriptScreen exige confirmação ao remover destaque e preserva item ao cancelar',
      (tester) async {
        final readingApi = _FakeReadingApi(
          transcripts: const <TranscriptInfo>[
            TranscriptInfo(
              id: 'tr-1',
              sourceId: 'src-1',
              language: 'pt',
              method: 'asr',
              durationMs: 30000,
            ),
          ],
          segments: const <SegmentItem>[
            SegmentItem(
              id: 'seg-1',
              transcriptId: 'tr-1',
              ordinal: 0,
              startMs: 0,
              endMs: 10000,
              text: 'Trecho de teste na transcrição.',
            ),
          ],
          highlights: const <HighlightItem>[
            HighlightItem(
              id: 'hl-1',
              sourceId: 'src-1',
              transcriptId: 'tr-1',
              segmentId: 'seg-1',
              startMs: 0,
              endMs: 10000,
              formattedRange: '00:00–00:10',
              quote: 'Trecho de teste na transcrição.',
              createdAt: '2026-12-26T00:00:00Z',
              note: 'Minha nota vinculada',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrap(
            TranscriptScreen(
              readingApi: readingApi,
              sourceId: 'src-1',
              sourceTitle: 'Áudio de teste',
            ),
            size: const Size(420, 900),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('highlight-toggle-seg-1')));
        await tester.pumpAndSettle();
        expect(find.text('Remover destaque?'), findsOneWidget);
        expect(find.textContaining('nota pessoal vinculada'), findsOneWidget);

        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(readingApi.deleteHighlightCalls, 0);
        expect(find.byKey(const Key('highlight-chip-hl-1')), findsOneWidget);

        await tester.tap(find.byKey(const Key('highlight-toggle-seg-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();
        expect(readingApi.deleteHighlightCalls, 1);
        expect(find.byKey(const Key('highlight-chip-hl-1')), findsNothing);
      },
    );

    testWidgets(
      'SettingsScreen exige confirmação ao revogar sessão e não chama API ao cancelar',
      (tester) async {
        final api = _FakeApi();
        final readingApi = _FakeReadingApi(
          sessions: const <SessionRecord>[
            SessionRecord(
              id: 'sess-1',
              label: 'Pixel 9 Pro',
              createdAt: '2026-12-25T10:00:00Z',
              expiresAt: '2026-12-26T10:00:00Z',
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(600, 1600));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            SettingsScreen(
              apiClient: api,
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
            ),
            size: const Size(600, 1600),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('settings_revoke_session_sess-1')),
        );
        await tester.tap(
          find.byKey(const Key('settings_revoke_session_sess-1')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Revogar sessão pareada?'), findsOneWidget);
        expect(find.text('Pixel 9 Pro'), findsWidgets);

        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(readingApi.revokeSessionCalls, 0);

        await tester.tap(
          find.byKey(const Key('settings_revoke_session_sess-1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();
        expect(readingApi.revokeSessionCalls, 1);
      },
    );

    testWidgets(
      'ProcessingScreen exige confirmação ao cancelar job ativo e preserva job ao cancelar diálogo',
      (tester) async {
        final api = _FakeApi(
          currentJob: const JobStatus(
            jobId: 'job-1',
            sourceId: 'src-1',
            state: 'running',
            stage: 'transcribing',
            workDone: 2,
            workTotal: 10,
          ),
        );

        await tester.binding.setSurfaceSize(const Size(600, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: MemoryClientStateStore(activeJobId: 'job-1'),
              jobId: 'job-1',
              pollInterval: const Duration(hours: 1),
            ),
            size: const Size(600, 1200),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.ensureVisible(find.byKey(const Key('cancel_job_button')));
        await tester.tap(find.byKey(const Key('cancel_job_button')));
        await tester.pumpAndSettle();
        expect(find.text('Cancelar processamento?'), findsOneWidget);

        await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(api.cancelJobCalls, 0);

        await tester.tap(find.byKey(const Key('cancel_job_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();
        expect(api.cancelJobCalls, 1);
        expect(find.text('Cancelado'), findsOneWidget);
      },
    );
  });

  group('Silent loader error surfacing with retry', () {
    testWidgets(
      'QaScreen exibe erro com retry ao falhar _loadSources na tela e no seletor de escopo',
      (tester) async {
        final api = _FakeApi(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Podcast Arquitetura',
              language: 'pt',
              status: 'ready',
              durationMs: 60000,
              insightsCount: 3,
            ),
          ],
        )..failListSources = true;
        final readingApi = _FakeReadingApi();

        await tester.pumpWidget(
          _wrap(
            QaScreen(
              apiClient: api,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('qa_sources_error_banner')),
          findsOneWidget,
        );
        final retrySize = tester.getSize(
          find.byKey(const Key('qa_sources_retry_button')),
        );
        expect(retrySize.height, greaterThanOrEqualTo(48));

        // No diálogo de escopo não exibe "Nenhuma fonte cadastrada ainda."
        await tester.tap(find.byKey(const Key('qa_scope_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('qa_scope_sources_error_banner')),
          findsOneWidget,
        );
        expect(find.text('Nenhuma fonte cadastrada ainda.'), findsNothing);

        // Retry dentro do diálogo recarrega fontes com sucesso
        api.failListSources = false;
        await tester.tap(
          find.byKey(const Key('qa_scope_sources_retry_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Podcast Arquitetura'), findsOneWidget);
        expect(
          find.byKey(const Key('qa_scope_sources_error_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'LibraryScreen exibe banners com retry para falhas em _loadGroups e _loadLenses',
      (tester) async {
        final api =
            _FakeApi(
                sources: const <SourceItem>[
                  SourceItem(
                    id: 'src-1',
                    kind: 'media',
                    title: 'Fonte principal',
                    language: 'pt',
                    status: 'ready',
                    durationMs: 60000,
                    insightsCount: 1,
                  ),
                ],
                lenses: const <LensItem>[
                  LensItem(
                    id: 'lens-1',
                    key: 'technical',
                    title: 'Técnica',
                    description: 'Foco técnico',
                    prompt: 'Extraia decisões técnicas.',
                    enabled: true,
                  ),
                ],
                collections: const <CollectionItem>[
                  CollectionItem(id: 'col-1', name: 'Pesquisa'),
                ],
              )
              ..failListGroups = true
              ..failListLenses = true;

        await tester.pumpWidget(
          _wrap(
            LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
            size: const Size(500, 1000),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('library_groups_error_banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('library_lenses_error_banner')),
          findsOneWidget,
        );

        api.failListGroups = false;
        await tester.tap(find.byKey(const Key('library_groups_retry_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('library_groups_error_banner')),
          findsNothing,
        );

        api.failListLenses = false;
        await tester.tap(find.byKey(const Key('library_lenses_retry_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('library_lenses_error_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'TranscriptScreen exibe banner com retry quando _loadHighlights falha',
      (tester) async {
        final readingApi = _FakeReadingApi(
          transcripts: const <TranscriptInfo>[
            TranscriptInfo(
              id: 'tr-1',
              sourceId: 'src-1',
              language: 'pt',
              method: 'asr',
              durationMs: 20000,
            ),
          ],
          segments: const <SegmentItem>[
            SegmentItem(
              id: 'seg-1',
              transcriptId: 'tr-1',
              ordinal: 0,
              startMs: 0,
              endMs: 10000,
              text: 'Segmento disponível.',
            ),
          ],
          highlights: const <HighlightItem>[
            HighlightItem(
              id: 'hl-1',
              sourceId: 'src-1',
              transcriptId: 'tr-1',
              segmentId: 'seg-1',
              startMs: 0,
              endMs: 10000,
              formattedRange: '00:00–00:10',
              quote: 'Segmento disponível.',
              createdAt: '2026-12-26T00:00:00Z',
            ),
          ],
        )..failListHighlights = true;

        await tester.pumpWidget(
          _wrap(
            TranscriptScreen(
              readingApi: readingApi,
              sourceId: 'src-1',
              sourceTitle: 'Aula',
            ),
            size: const Size(420, 900),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('transcript_highlights_error_banner')),
          findsOneWidget,
        );

        readingApi.failListHighlights = false;
        await tester.tap(
          find.byKey(const Key('transcript_highlights_retry_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('transcript_highlights_error_banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('highlight-chip-hl-1')), findsOneWidget);
      },
    );

    testWidgets(
      'SettingsScreen exibe botão Tentar novamente no banner de erro de _loadInitial',
      (tester) async {
        final api = _FakeApi();
        final readingApi = _FakeReadingApi()..failGetSettings = true;

        await tester.pumpWidget(
          _wrap(
            SettingsScreen(
              apiClient: api,
              readingApi: readingApi,
              stateStore: MemoryClientStateStore(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_error_banner')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_error_retry_button')),
          findsOneWidget,
        );

        readingApi.failGetSettings = false;
        await tester.tap(find.byKey(const Key('settings_error_retry_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_error_banner')), findsNothing);
        expect(readingApi.getSettingsCalls, 2);
      },
    );
  });

  group('Async thread, organize busy state, empty states, and compact height', () {
    testWidgets(
      'QaScreen exibe pergunta pendente, progresso na conversa, oculta estado vazio e rola ao responder',
      (tester) async {
        final qaCompleter = Completer<QaResponse>();
        final api = _FakeApi();
        final readingApi = _FakeReadingApi()..askQaCompleter = qaCompleter;

        await tester.pumpWidget(
          _wrap(
            QaScreen(
              apiClient: api,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('qa_empty_state')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('qa_question_field')),
          'Qual é a decisão sobre latência?',
        );
        await tester.tap(find.byKey(const Key('qa_send_button')));
        await tester.pump();

        expect(find.byKey(const Key('qa_empty_state')), findsNothing);
        expect(find.byKey(const Key('qa_pending_question')), findsOneWidget);
        expect(find.byKey(const Key('qa_pending_progress')), findsOneWidget);
        expect(
          find.text('Qual é a decisão sobre latência?'),
          findsAtLeastNWidgets(1),
        );

        qaCompleter.complete(
          const QaResponse(
            sessionId: 'qa-1',
            messageId: 'msg-1',
            status: 'answered',
            answer: 'A latência é mantida baixa no motor local.',
            searchMode: 'lexical',
            references: <QaReference>[],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('qa_pending_progress')), findsNothing);
        expect(
          find.text('A latência é mantida baixa no motor local.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'LibraryScreen exibe feedback de carregamento e desabilita menu enquanto organiza vínculos',
      (tester) async {
        final attachCompleter = Completer<void>();
        final api = _FakeApi(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Entrevista Técnica',
              language: 'pt',
              status: 'ready',
              durationMs: 60000,
              insightsCount: 2,
            ),
          ],
          collections: const <CollectionItem>[
            CollectionItem(id: 'col-1', name: 'Arquitetura'),
          ],
        )..attachCompleter = attachCompleter;

        await tester.pumpWidget(
          _wrap(
            LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
            size: const Size(500, 900),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('source_menu_src-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Coleções e tags'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('organize_collection_col-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('organize_save_button')));
        await tester.pump();

        expect(
          find.byKey(const Key('source_organizing_indicator_src-1')),
          findsOneWidget,
        );
        final menu = tester.widget<PopupMenuButton<String>>(
          find.byKey(const Key('source_menu_src-1')),
        );
        expect(menu.enabled, isFalse);

        attachCompleter.complete();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('source_organizing_indicator_src-1')),
          findsNothing,
        );
        expect(api.attachCalls, 1);
      },
    );

    testWidgets(
      'ResultScreen diferencia zero insights de filtros sem correspondência com botão Limpar filtros',
      (tester) async {
        var chooseLensesTapped = false;
        final emptyApi = _FakeReadingApi(
          insightsResponse: const SourceInsightsResponse(
            sourceId: 'src-empty',
            items: <InsightItem>[],
            relevanceMap: <RelevanceBucket>[],
          ),
        );

        await tester.pumpWidget(
          _wrap(
            ResultScreen(
              readingApi: emptyApi,
              sourceId: 'src-empty',
              sourceTitle: 'Sem insights',
              onOpenEvidence: (_, _, _, _) {},
              onChooseLenses: () => chooseLensesTapped = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('result_empty_insights_state')),
          findsOneWidget,
        );
        expect(find.text('Nenhum insight extraído ainda'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('result_choose_lenses_empty_button')),
        );
        await tester.pumpAndSettle();
        expect(chooseLensesTapped, isTrue);

        // Agora com 1 insight direct, filtrar por 'inference' exibe Limpar filtros
        final populatedApi = _FakeReadingApi(
          insightsResponse: const SourceInsightsResponse(
            sourceId: 'src-1',
            items: <InsightItem>[
              InsightItem(
                id: 'ins-1',
                runId: 'run-1',
                lensKey: 'technical',
                title: 'Cache local',
                claim: 'Reduz latência.',
                kind: 'decision',
                supportKind: 'direct',
                relevance: 3,
                status: 'valid',
                evidence: <EvidenceItem>[],
              ),
            ],
            relevanceMap: <RelevanceBucket>[],
          ),
        );

        await tester.binding.setSurfaceSize(const Size(420, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            ResultScreen(
              key: const ValueKey<String>('populated-result-screen'),
              readingApi: populatedApi,
              sourceId: 'src-1',
              sourceTitle: 'Com insights',
              onOpenEvidence: (_, _, _, _) {},
            ),
            size: const Size(420, 1100),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Inferência'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('result_filtered_empty_state')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('result_clear_filters_button')),
          findsOneWidget,
        );
        final clearSize = tester.getSize(
          find.byKey(const Key('result_clear_filters_button')),
        );
        expect(clearSize.height, greaterThanOrEqualTo(48));

        await tester.tap(find.byKey(const Key('result_clear_filters_button')));
        await tester.pumpAndSettle();
        expect(find.text('Cache local'), findsOneWidget);
      },
    );

    testWidgets(
      'LensesScreen estado vazio exibe botão inline que abre CustomLensDialog',
      (tester) async {
        final api = _FakeApi(lenses: const <LensItem>[]);

        await tester.pumpWidget(
          _wrap(
            LensesScreen(
              api: api,
              stateStore: MemoryClientStateStore(),
              sourceId: 'src-1',
              sourceTitle: 'Entrevista',
              onJobStarted: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('lenses_empty_state')), findsOneWidget);
        final ctaFinder = find.byKey(
          const Key('empty_create_custom_lens_button'),
        );
        expect(ctaFinder, findsOneWidget);
        expect(tester.getSize(ctaFinder).height, greaterThanOrEqualTo(48));

        await tester.tap(ctaFinder);
        await tester.pumpAndSettle();
        expect(find.byType(CustomLensDialog), findsOneWidget);
      },
    );

    testWidgets(
      'TranscriptScreen em altura compacta (<520px) mantém loading, erro e vazio visíveis sem overflow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 460));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 1. Estado de carregamento
        final loadingCompleter = Completer<List<TranscriptInfo>>();
        final loadingApi = _FakeReadingApi()
          ..listTranscriptsCompleter = loadingCompleter;

        await tester.pumpWidget(
          _wrap(
            TranscriptScreen(
              readingApi: loadingApi,
              sourceId: 'src-1',
              sourceTitle: 'Compacta',
            ),
            size: const Size(360, 460),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('transcript_compact_scroll')),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(tester.takeException(), isNull);

        loadingCompleter.complete(const <TranscriptInfo>[]);
        await tester.pumpAndSettle();

        // 2. Estado vazio
        expect(
          find.byKey(const Key('transcript_empty_segments_card')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 3. Estado de erro com TextScaler 2.0
        final errorApi = _FakeReadingApi()..failListTranscripts = true;
        await tester.pumpWidget(
          _wrap(
            TranscriptScreen(
              key: const ValueKey<String>('compact-error-transcript'),
              readingApi: errorApi,
              sourceId: 'src-2',
              sourceTitle: 'Compacta erro',
            ),
            size: const Size(360, 460),
            textScale: 2.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Falha ao carregar transcrição.'), findsOneWidget);
        expect(find.text('Tentar novamente'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
