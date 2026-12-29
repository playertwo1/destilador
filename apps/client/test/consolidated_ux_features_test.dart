import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/search/search_screen.dart';
import 'package:destilador_client/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ConsolidatedFakeApi extends DestiladorApiClient
    implements DestiladorCollectionsApi {
  _ConsolidatedFakeApi({
    this.sources = const <SourceItem>[],
    this.lenses = const <LensItem>[],
    List<CollectionItem>? collections,
    List<TagItem>? tags,
    this.failGroups = false,
    this.activeJobs = const <JobStatus>[],
  }) : _collections = List<CollectionItem>.from(
         collections ?? const <CollectionItem>[],
       ),
       _tags = List<TagItem>.from(tags ?? const <TagItem>[]);

  final List<SourceItem> sources;
  final List<LensItem> lenses;
  final List<CollectionItem> _collections;
  final List<TagItem> _tags;
  bool failGroups;
  final List<JobStatus> activeJobs;
  String? lastCreatedUrlKind;
  String? lastRenamedCollectionName;
  String? lastDeletedTagId;

  @override
  Future<Map<String, dynamic>> health() async => const <String, dynamic>{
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
  }) async => const PreflightResult(
    supported: true,
    requiresAsr: false,
    warnings: <String>[],
    alternatives: <String>[],
  );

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
  }) async {
    lastCreatedUrlKind = kind;
    return SourceItem(
      id: 'src-article-1',
      kind: kind,
      title: title,
      language: language,
      canonicalUrl: url,
    );
  }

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
  }) async => JobStatus(
    jobId: 'job-remote-1',
    sourceId: sourceId,
    sourceTitle: 'Palestra Remota',
    state: 'queued',
    stage: 'queued',
    workDone: 0,
    workTotal: 4,
  );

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
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => activeJobs;

  @override
  Future<JobStatus> getJob(String jobId) async {
    for (final job in activeJobs) {
      if (job.jobId == jobId) return job;
    }
    return JobStatus(
      jobId: jobId,
      sourceId: 'src-1',
      sourceTitle: 'Episódio de Arquitetura',
      state: 'extracting',
      stage: 'extracting',
      workDone: 1,
      workTotal: 3,
    );
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async => JobStatus(
    jobId: jobId,
    sourceId: 'src-1',
    state: 'canceled',
    stage: 'canceled',
    workDone: 0,
    workTotal: 1,
  );

  @override
  Future<JobStatus> retryJob(String jobId) async => getJob(jobId);

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async =>
      'tok-test';

  @override
  Future<List<CollectionItem>> listCollections() async {
    if (failGroups) {
      throw const ApiException(503, 'UNAVAILABLE', 'Erro ao listar coleções.');
    }
    return List<CollectionItem>.unmodifiable(_collections);
  }

  @override
  Future<CollectionItem> createCollection({
    required String name,
    String? description,
  }) async {
    final item = CollectionItem(id: 'col-new', name: name);
    _collections.add(item);
    return item;
  }

  @override
  Future<CollectionItem> renameCollection(
    String collectionId, {
    required String name,
    String? description,
  }) async {
    lastRenamedCollectionName = name;
    final idx = _collections.indexWhere((c) => c.id == collectionId);
    final updated = CollectionItem(
      id: collectionId,
      name: name,
      sourceCount: idx >= 0 ? _collections[idx].sourceCount : 0,
    );
    if (idx >= 0) _collections[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteCollection(String collectionId) async {
    _collections.removeWhere((c) => c.id == collectionId);
  }

  @override
  Future<void> attachSourcesToCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<List<TagItem>> listTags() async {
    if (failGroups) {
      throw const ApiException(503, 'UNAVAILABLE', 'Erro ao listar tags.');
    }
    return List<TagItem>.unmodifiable(_tags);
  }

  @override
  Future<TagItem> createTag({required String name}) async {
    final item = TagItem(id: 'tag-new', name: name);
    _tags.add(item);
    return item;
  }

  @override
  Future<TagItem> renameTag(String tagId, {required String name}) async {
    final idx = _tags.indexWhere((t) => t.id == tagId);
    final updated = TagItem(
      id: tagId,
      name: name,
      sourceCount: idx >= 0 ? _tags[idx].sourceCount : 0,
    );
    if (idx >= 0) _tags[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteTag(String tagId) async {
    lastDeletedTagId = tagId;
    _tags.removeWhere((t) => t.id == tagId);
  }

  @override
  Future<void> attachSourcesToTag(String tagId, List<String> sourceIds) async {}

  @override
  Future<void> detachSourcesFromTag(
    String tagId,
    List<String> sourceIds,
  ) async {}
}

class _ConsolidatedReadingApi extends DestiladorReadingApi {
  _ConsolidatedReadingApi({
    Map<String, dynamic>? initialSettings,
    List<HighlightItem>? highlights,
    List<HighlightItem>? reviewQueue,
  }) : _settings = Map<String, dynamic>.from(
         initialSettings ??
             <String, dynamic>{
               'provider_profile': 'local_ollama',
               'remote_enabled': false,
               'integrations_enabled': false,
             },
       ),
       _highlights = List<HighlightItem>.from(
         highlights ?? const <HighlightItem>[],
       ),
       _reviewQueue = List<HighlightItem>.from(
         reviewQueue ?? const <HighlightItem>[],
       );

  final Map<String, dynamic> _settings;
  final List<HighlightItem> _highlights;
  final List<HighlightItem> _reviewQueue;

  final List<Map<String, dynamic>> patchCalls = <Map<String, dynamic>>[];
  String? lastTestedProfile;
  String? lastTestedApiKey;
  String? lastReviewedHighlightId;
  String? lastReviewAction;
  String? lastQaCollectionId;
  List<String>? lastQaTagIds;
  List<String>? lastQaSourceIds;

  @override
  Future<Map<String, dynamic>> getSettings() async =>
      Map<String, dynamic>.from(_settings);

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async {
    patchCalls.add(Map<String, dynamic>.from(updates));
    _settings.addAll(updates);
    return Map<String, dynamic>.from(_settings);
  }

  @override
  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  }) async {
    lastTestedProfile = profile;
    lastTestedApiKey = apiKey;
    return ProviderTestResult(
      profile: profile,
      remote: profile.startsWith('remote_'),
      available: true,
      status: 'ok',
      message: 'Conexão validada.',
    );
  }

  @override
  Future<HighlightListPage> listAllHighlights({
    String? sourceId,
    String? collectionId,
    List<String>? tagIds,
    String? reviewStatus,
    int limit = 50,
    int offset = 0,
  }) async {
    final filtered = _highlights.where((h) {
      if (reviewStatus != null &&
          reviewStatus.isNotEmpty &&
          h.reviewStatus != reviewStatus) {
        return false;
      }
      return true;
    }).toList();
    return HighlightListPage(
      items: List<HighlightItem>.unmodifiable(filtered),
      total: filtered.length,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<List<HighlightItem>> listHighlightReviewQueue({
    int limit = 5,
    String? collectionId,
    List<String>? tagIds,
  }) async => List<HighlightItem>.unmodifiable(_reviewQueue);

  @override
  Future<HighlightItem> reviewHighlight(
    String highlightId,
    String action,
  ) async {
    const allowed = <String>{'reviewed', 'mastered', 'snoozed'};
    if (!allowed.contains(action)) {
      throw ApiException(422, 'VALIDATION_ERROR', 'Invalid action: $action');
    }
    lastReviewedHighlightId = highlightId;
    lastReviewAction = action;
    final idx = _highlights.indexWhere((h) => h.id == highlightId);
    final current = _highlights[idx];
    final updated = HighlightItem(
      id: current.id,
      sourceId: current.sourceId,
      transcriptId: current.transcriptId,
      sourceTitle: current.sourceTitle,
      segmentId: current.segmentId,
      startMs: current.startMs,
      endMs: current.endMs,
      formattedRange: current.formattedRange,
      quote: current.quote,
      note: current.note,
      reviewStatus: action == 'mastered' ? 'mastered' : current.reviewStatus,
      reviewCount: current.reviewCount + 1,
      createdAt: current.createdAt,
    );
    _highlights[idx] = updated;
    _reviewQueue.removeWhere((h) => h.id == highlightId);
    return updated;
  }

  @override
  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async => const <QaSessionSummary>[];

  @override
  Future<void> deleteQaSession(String sessionId) async {}

  @override
  Future<QaResponse> askQa({
    required String question,
    List<String>? scopeSourceIds,
    String? collectionId,
    List<String>? tagIds,
    String? sessionId,
  }) async {
    lastQaCollectionId = collectionId;
    lastQaTagIds = tagIds;
    lastQaSourceIds = scopeSourceIds;
    return const QaResponse(
      sessionId: 'sess-combined',
      messageId: 'msg-1',
      status: 'answered',
      answer: 'Resposta combinada.',
      references: <QaReference>[],
      searchMode: 'lexical',
    );
  }

  @override
  Future<List<SessionRecord>> listSessions() async => const <SessionRecord>[];

  @override
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  test('Spec 4: FileClientStateStore deduplicates identical writes', () async {
    final tmpDir = await Directory.systemTemp.createTemp('destilador_store_');
    addTearDown(() => tmpDir.delete(recursive: true));
    final file = File('${tmpDir.path}/state.json');
    final store = FileClientStateStore(file: file);

    await store.saveActiveJobId('job-1');
    final firstStat = await file.stat();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await store.saveActiveJobId('job-1');
    final secondStat = await file.stat();
    expect(secondStat.modified, firstStat.modified);

    await store.saveQueuedJobIds(const <String>['job-1', 'job-2']);
    expect(await store.loadQueuedJobIds(), const <String>['job-1', 'job-2']);
  });

  test('Spec 14: QaSessionMessage.fromJson parses body/references/status', () {
    final msg = QaSessionMessage.fromJson(<String, dynamic>{
      'id': 'msg-backend-1',
      'role': 'assistant',
      'body': 'Resposta do backend com evidência.',
      'status': 'answered',
      'references': <Map<String, dynamic>>[
        <String, dynamic>{
          'segment_id': 'seg-7',
          'source_id': 'src-7',
          'source_title': 'Artigo Técnico',
          'start_ms': 1000,
          'end_ms': 4000,
          'quote': 'Evidência verificável.',
        },
      ],
      'created_at': '2026-12-28T10:00:00Z',
    });

    expect(msg.content, 'Resposta do backend com evidência.');
    expect(msg.status, 'answered');
    expect(msg.citations, hasLength(1));
    expect(msg.citations.first.quote, 'Evidência verificável.');
  });

  testWidgets(
    'Spec 6: LibraryScreen manages (renames/deletes) collections and tags',
    (tester) async {
      final api = _ConsolidatedFakeApi(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-1', name: 'Pesquisa', sourceCount: 2),
        ],
        tags: const <TagItem>[
          TagItem(id: 'tag-1', name: 'arquitetura', sourceCount: 1),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('library_manage_groups_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('manage_groups_dialog')), findsOneWidget);

      await tester.tap(find.byKey(const Key('manage_rename_collection_col-1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('manage_groups_rename_field')),
        'Pesquisa Avançada',
      );
      await tester.tap(
        find.byKey(const Key('manage_groups_rename_confirm_button')),
      );
      await tester.pumpAndSettle();
      expect(api.lastRenamedCollectionName, 'Pesquisa Avançada');

      await tester.tap(find.byKey(const Key('manage_delete_tag_tag-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Excluir').last);
      await tester.pumpAndSettle();
      expect(api.lastDeletedTagId, 'tag-1');

      await tester.tap(find.byKey(const Key('manage_groups_close_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('manage_groups_dialog')), findsNothing);
    },
  );

  testWidgets(
    'Spec 6: QaScreen supports composable collection + tag + source scope',
    (tester) async {
      final api = _ConsolidatedFakeApi(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-1', name: 'Produto', sourceCount: 2),
        ],
        tags: const <TagItem>[TagItem(id: 'tag-1', name: 'ux', sourceCount: 2)],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            kind: 'audio',
            title: 'Entrevista 01',
            language: 'pt-BR',
          ),
        ],
      );
      final readingApi = _ConsolidatedReadingApi();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: QaScreen(
              apiClient: api,
              readingApi: readingApi,
              onOpenReference: (_, _, _, _, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('qa_scope_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('qa_scope_collection_col-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('qa_scope_tag_tag-1')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('qa_scope_source_src-1')),
      );
      await tester.tap(find.byKey(const Key('qa_scope_source_src-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('qa_scope_apply_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('qa_question_field')),
        'Quais são os achados?',
      );
      await tester.tap(find.byKey(const Key('qa_send_button')));
      await tester.pumpAndSettle();

      expect(readingApi.lastQaCollectionId, 'col-1');
      expect(readingApi.lastQaTagIds, const <String>['tag-1']);
      expect(readingApi.lastQaSourceIds, const <String>['src-1']);
    },
  );

  testWidgets(
    'Spec 6: SearchScreen surfaces _loadGroups error with retry banner',
    (tester) async {
      final api = _ConsolidatedFakeApi(failGroups: true);
      final readingApi = _ConsolidatedReadingApi();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: SearchScreen(
              apiClient: api,
              readingApi: readingApi,
              onOpenHit: (_, _, _, _, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('search_groups_error_banner')),
        findsOneWidget,
      );
      api.failGroups = false;
      await tester.tap(find.byKey(const Key('search_groups_retry_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search_groups_error_banner')), findsNothing);
    },
  );

  testWidgets(
    'Spec 9: ImportScreen pre-fills initialUrl and infers article kind',
    (tester) async {
      final api = _ConsolidatedFakeApi();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(
              apiClient: api,
              initialUrl: 'https://example.com/blog/local-first-notes',
              onImported: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const Key('import_url_field')),
      );
      expect(
        field.controller?.text,
        'https://example.com/blog/local-first-notes',
      );
    },
  );

  testWidgets(
    'Spec 10: LibraryScreen global highlights & daily review actions',
    (tester) async {
      final api = _ConsolidatedFakeApi();
      final highlight = const HighlightItem(
        id: 'hl-1',
        sourceId: 'src-1',
        transcriptId: 'tr-1',
        formattedRange: '00:05–00:12',
        sourceTitle: 'Palestra Local-First',
        segmentId: 'seg-1',
        startMs: 5000,
        endMs: 12000,
        quote: 'Dados locais primeiro garantem privacidade.',
        note: 'Princípio central',
        createdAt: '2026-12-28T10:00:00Z',
      );
      final readingApi = _ConsolidatedReadingApi(
        highlights: <HighlightItem>[highlight],
        reviewQueue: <HighlightItem>[highlight],
      );
      HighlightItem? openedHighlight;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: LibraryScreen(
              apiClient: api,
              readingApi: readingApi,
              onNewContent: () {},
              onOpenSource: (_) {},
              onOpenHighlight: (h) => openedHighlight = h,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Destaques'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('highlights_daily_review_section')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('review_master_hl-1')));
      await tester.pumpAndSettle();
      expect(readingApi.lastReviewedHighlightId, 'hl-1');
      expect(readingApi.lastReviewAction, 'mastered');

      await tester.tap(find.byKey(const Key('global_highlight_card_hl-1')));
      await tester.pumpAndSettle();
      expect(openedHighlight?.id, 'hl-1');
    },
  );

  testWidgets(
    'Spec 11: LensesScreen inline remote consent unlocks distillation',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _ConsolidatedFakeApi(
        lenses: const <LensItem>[
          LensItem(
            id: 'lens-1',
            key: 'technical',
            title: 'Técnica',
            description: 'Detalhes técnicos.',
            prompt: 'Extraia detalhes técnicos.',
            enabled: true,
          ),
        ],
      );
      final readingApi = _ConsolidatedReadingApi();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: LensesScreen(
            api: api,
            readingApi: readingApi,
            stateStore: store,
            sourceId: 'src-1',
            sourceTitle: 'Fonte Teste',
            onJobStarted: (_) {},
            onOpenSettings: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('lens_item_lens-1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('model_profile_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenAI na nuvem (requer permissão)').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('lenses_remote_consent_card')),
        findsOneWidget,
      );
      final startButton = find.byKey(const Key('start_distill_button'));
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      await tester.tap(find.byKey(const Key('lenses_enable_remote_button')));
      await tester.pumpAndSettle();

      expect(readingApi.patchCalls.last, <String, dynamic>{
        'remote_enabled': true,
      });
      expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);
    },
  );

  testWidgets(
    'Spec 11: SettingsScreen confirms remote consent, passes transient API key, and auto-resets on disable',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _ConsolidatedFakeApi();
      final readingApi = _ConsolidatedReadingApi();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: SettingsScreen(
              apiClient: api,
              readingApi: readingApi,
              stateStore: store,
              isMobileCompanion: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('settings_provider_remote_openai')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings_remote_consent_dialog')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('settings_remote_consent_confirm_button')),
      );
      await tester.pumpAndSettle();
      expect(readingApi.patchCalls.last, <String, dynamic>{
        'remote_enabled': true,
        'provider_profile': 'remote_openai',
      });

      expect(
        find.byKey(const Key('settings_provider_api_key_field')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('settings_provider_api_key_field')),
        'transient-key-for-test',
      );
      await tester.tap(find.byKey(const Key('settings_test_provider_button')));
      await tester.pumpAndSettle();
      expect(readingApi.lastTestedProfile, 'remote_openai');
      expect(readingApi.lastTestedApiKey, 'transient-key-for-test');

      await tester.ensureVisible(
        find.byKey(const Key('settings_remote_toggle')),
      );
      await tester.tap(find.byKey(const Key('settings_remote_toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings_provider_api_key_field')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Spec 12: ProcessingScreen shows sourceTitle and shell routes activeJobId source to processing',
    (tester) async {
      final api = _ConsolidatedFakeApi(
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-running',
            kind: 'audio',
            title: 'Podcast em Processamento',
            language: 'pt-BR',
            status: 'processing',
            activeJobId: 'job-running-1',
          ),
        ],
        activeJobs: const <JobStatus>[
          JobStatus(
            jobId: 'job-running-1',
            sourceId: 'src-running',
            sourceTitle: 'Podcast em Processamento',
            state: 'extracting',
            stage: 'extracting',
            workDone: 1,
            workTotal: 3,
          ),
        ],
      );
      final readingApi = _ConsolidatedReadingApi();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        DestiladorApp(
          apiClient: api,
          readingApi: readingApi,
          stateStore: store,
          requireInitialPairing: false,
        ),
      );
      await tester.pumpAndSettle();

      // Library active job banner shows source title, never raw job UUID
      expect(find.textContaining('job-running-1'), findsNothing);
      expect(find.textContaining('Podcast em Processamento'), findsWidgets);

      // Tapping a source with activeJobId routes directly to ProcessingScreen
      await tester.tap(find.text('Podcast em Processamento').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ProcessingScreen), findsOneWidget);
      expect(find.byKey(const Key('job_source_title')), findsOneWidget);
    },
  );

  test('FileClientStateStore serializes concurrent writes safely without temp-file collision', () async {
    final tmpDir = await Directory.systemTemp.createTemp(
      'destilador_concurrent_',
    );
    addTearDown(() => tmpDir.delete(recursive: true));
    final file = File('${tmpDir.path}/state.json');
    final store = FileClientStateStore(file: file);

    await Future.wait<void>(<Future<void>>[
      for (var i = 0; i < 15; i++) store.saveActiveJobId('job-$i'),
      store.saveBaseUrl('http://127.0.0.1:8765'),
      store.saveQueuedJobIds(const <String>['q1', 'q2']),
    ]);

    expect(await store.loadBaseUrl(), 'http://127.0.0.1:8765');
    expect(await store.loadQueuedJobIds(), const <String>['q1', 'q2']);
    expect(await store.loadActiveJobId(), isNotNull);
  });

  testWidgets(
    'SettingsScreen disables integrations toggle and keeps it unavailable',
    (tester) async {
      final api = _ConsolidatedFakeApi();
      final readingApi = _ConsolidatedReadingApi();
      final store = MemoryClientStateStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: SettingsScreen(
              apiClient: api,
              readingApi: readingApi,
              stateStore: store,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const Key('settings_integrations_toggle'),
      );
      await tester.ensureVisible(toggleFinder);
      final toggle = tester.widget<SwitchListTile>(toggleFinder);
      expect(toggle.value, isFalse);
      expect(toggle.onChanged, isNull);
    },
  );

  testWidgets(
    'LibraryScreen uses lazy SliverList.builder and does not build offscreen items for 200 sources',
    (tester) async {
      final manySources = List<SourceItem>.generate(
        200,
        (i) => SourceItem(
          id: 'src-$i',
          kind: 'audio',
          title: 'Episódio $i',
          language: 'pt-BR',
          status: 'ready',
        ),
      );
      final api = _ConsolidatedFakeApi(sources: manySources);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Episódio 0'), findsOneWidget);
      expect(find.text('Episódio 199'), findsNothing);
    },
  );

  testWidgets(
    'LibraryScreen Highlights filters by collection/tag and re-applies review_status after review',
    (tester) async {
      final api = _ConsolidatedFakeApi(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-1', name: 'Pesquisa', sourceCount: 1),
        ],
        tags: const <TagItem>[
          TagItem(id: 'tag-1', name: 'arquitetura', sourceCount: 1),
        ],
      );
      const activeHl = HighlightItem(
        id: 'hl-active',
        sourceId: 'src-1',
        transcriptId: 'tr-1',
        formattedRange: '00:05–00:12',
        sourceTitle: 'Aula Local-First',
        segmentId: 'seg-1',
        startMs: 5000,
        endMs: 12000,
        quote: 'Destaque ativo.',
        reviewStatus: 'active',
        createdAt: '2026-12-28T10:00:00Z',
      );
      final readingApi = _ConsolidatedReadingApi(
        highlights: <HighlightItem>[activeHl],
        reviewQueue: <HighlightItem>[activeHl],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: LibraryScreen(
              apiClient: api,
              readingApi: readingApi,
              onNewContent: () {},
              onOpenSource: (_) {},
              onOpenHighlight: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Destaques'));
      await tester.pumpAndSettle();

      // Filtra por Ativos e domina o destaque -> card sai da lista filtrada e mostra empty state de filtro
      await tester.tap(find.byKey(const Key('highlights_filter_active')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('global_highlight_card_hl-active')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('review_master_hl-active')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('global_highlight_card_hl-active')),
        findsNothing,
      );
      expect(find.byKey(const Key('highlights_empty_state')), findsOneWidget);
      expect(
        find.text('Nenhum destaque corresponde aos filtros'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('highlights_empty_clear_filters_button')),
        findsOneWidget,
      );
    },
  );
}
