import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/taxonomy_loader.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/shared/filter_chip_dropdown.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/search/search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeGroupedApiClient
    implements DestiladorApiClient, DestiladorCollectionsApi {
  _FakeGroupedApiClient({
    required this.sources,
    required this.collections,
    required this.tags,
  });

  List<SourceItem> sources;
  List<CollectionItem> collections;
  List<TagItem> tags;

  String? lastCollectionIdFilter;
  String? lastTagFilter;
  final List<String> attachedCollections = <String>[];
  final List<String> attachedTags = <String>[];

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
    lastCollectionIdFilter = collectionId;
    lastTagFilter = tag;
    return sources
        .where((s) {
          if (collectionId != null && collectionId.isNotEmpty) {
            if (!s.collections.any((c) => c.id == collectionId)) return false;
          }
          if (tag != null && tag.isNotEmpty) {
            if (!s.tags.any(
              (t) => t.id == tag || t.name.toLowerCase() == tag.toLowerCase(),
            )) {
              return false;
            }
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  Future<List<CollectionItem>> listCollections() async => collections;

  @override
  Future<CollectionItem> createCollection({
    required String name,
    String description = '',
  }) async {
    final created = CollectionItem(
      id: 'col-${collections.length + 1}',
      name: name,
      description: description,
      sourceCount: 0,
    );
    collections = <CollectionItem>[...collections, created];
    return created;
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
    attachedCollections.add('$collectionId:${sourceIds.join(",")}');
  }

  @override
  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<List<TagItem>> listTags() async => tags;

  @override
  Future<TagItem> createTag({required String name}) async {
    final created = TagItem(
      id: 'tag-${tags.length + 1}',
      name: name,
      sourceCount: 0,
    );
    tags = <TagItem>[...tags, created];
    return created;
  }

  @override
  Future<TagItem> renameTag(String tagId, {required String name}) =>
      throw UnimplementedError();

  @override
  Future<void> deleteTag(String tagId) async {}

  @override
  Future<void> attachSourcesToTag(String tagId, List<String> sourceIds) async {
    attachedTags.add('$tagId:${sourceIds.join(",")}');
  }

  @override
  Future<void> detachSourcesFromTag(
    String tagId,
    List<String> sourceIds,
  ) async {}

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
  Future<List<LensItem>> listLenses() async => const <LensItem>[];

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
  }) async => const <JobStatus>[];
  @override
  Future<JobStatus> getJob(String jobId) => throw UnimplementedError();

  @override
  Future<JobStatus> cancelJob(String jobId) => throw UnimplementedError();

  @override
  Future<JobStatus> retryJob(String jobId) => throw UnimplementedError();

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async =>
      'tok';
}

class _FakeScopedReadingApi implements DestiladorReadingApi {
  String? lastSearchCollectionId;
  List<String>? lastSearchTagIds;
  String? lastQaCollectionId;
  List<String>? lastQaTagIds;
  List<String>? lastQaScopeIds;

  String? lastQaScopeIdsNote;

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
    lastSearchCollectionId = collectionId;
    lastSearchTagIds = tagIds;
    return const SearchResponse(
      hits: <SearchHit>[
        SearchHit(
          entityType: 'segment',
          entityId: 'seg-1',
          sourceId: 'src-1',
          sourceTitle: 'Aula Rust',
          sourceLanguage: 'pt-BR',
          snippet: 'Ownership e borrow checker',
          text: 'Ownership e borrow checker em Rust',
          score: 0.95,
          formattedRange: '00:01–00:05',
          startMs: 1000,
          endMs: 5000,
        ),
      ],
      searchMode: 'lexical',
      total: 1,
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
    lastQaScopeIds = scopeSourceIds;
    lastQaCollectionId = collectionId;
    lastQaTagIds = tagIds;
    return const QaResponse(
      sessionId: 'sess-1',
      messageId: 'msg-1',
      status: 'answered',
      answer: 'Resposta baseada na coleção selecionada.',
      references: <QaReference>[],
      searchMode: 'lexical',
    );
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
  Future<void> revokeSession(String sessionId) async {}

  @override
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();
}

void main() {
  testWidgets(
    'LibraryScreen filtra por coleção e tag e permite organizar vínculos',
    (WidgetTester tester) async {
      final api = _FakeGroupedApiClient(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-1', name: 'Projeto IA', sourceCount: 1),
        ],
        tags: const <TagItem>[
          TagItem(id: 'tag-1', name: 'LLM', sourceCount: 1),
        ],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            kind: 'audio',
            title: 'Palestra LLM',
            language: 'pt-BR',
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Projeto IA'),
            ],
            tags: <TagSummary>[TagSummary(id: 'tag-1', name: 'LLM')],
          ),
          SourceItem(
            id: 'src-2',
            kind: 'audio',
            title: 'Podcast Finanças',
            language: 'pt-BR',
          ),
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

      // Both sources visible initially, with collection & tag labels on src-1
      expect(find.text('Palestra LLM'), findsOneWidget);
      expect(find.text('Podcast Finanças'), findsOneWidget);
      expect(
        find.byKey(const Key('library_filter_collection')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('library_filter_tag')), findsOneWidget);

      // Filter by collection
      await tester.tap(find.byKey(const Key('library_filter_collection')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Projeto IA').last);
      await tester.pumpAndSettle();

      expect(api.lastCollectionIdFilter, 'col-1');
      expect(find.text('Palestra LLM'), findsOneWidget);
      expect(find.text('Podcast Finanças'), findsNothing);

      // Clear filter in one tap
      await tester.tap(find.byKey(const Key('library_clear_filters_button')));
      await tester.pumpAndSettle();
      expect(api.lastCollectionIdFilter, isNull);
      expect(find.text('Podcast Finanças'), findsOneWidget);

      // Open organize dialog from source menu, create a new collection & tag, and save
      await tester.tap(find.byKey(const Key('source_menu_src-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Coleções e tags'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('organize_new_collection_field')),
        'Economia',
      );
      await tester.tap(
        find.byKey(const Key('organize_create_collection_button')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('organize_new_tag_field')),
        'Macro',
      );
      await tester.tap(find.byKey(const Key('organize_create_tag_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('organize_save_button')));
      await tester.pumpAndSettle();

      expect(api.attachedCollections, contains('col-2:src-2'));
      expect(api.attachedTags, contains('tag-2:src-2'));
    },
  );

  testWidgets('SearchScreen filtra por coleção e tag e limpa filtros', (
    WidgetTester tester,
  ) async {
    final api = _FakeGroupedApiClient(
      collections: const <CollectionItem>[
        CollectionItem(id: 'col-1', name: 'Projeto Rust', sourceCount: 2),
      ],
      tags: const <TagItem>[
        TagItem(id: 'tag-1', name: 'Sistemas', sourceCount: 2),
      ],
      sources: const <SourceItem>[],
    );
    final readingApi = _FakeScopedReadingApi();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildDestiladorTheme(),
        home: Scaffold(
          body: SearchScreen(
            readingApi: readingApi,
            apiClient: api,
            onOpenHit: (_, _, _, _, _) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search_filter_collection')), findsOneWidget);
    expect(find.byKey(const Key('search_filter_tag')), findsOneWidget);

    await tester.tap(find.byKey(const Key('search_filter_collection')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Projeto Rust').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('search_filter_tag')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('#Sistemas').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('search_query_field')),
      'ownership',
    );
    await tester.tap(find.byKey(const Key('search_submit_button')));
    await tester.pumpAndSettle();

    expect(readingApi.lastSearchCollectionId, 'col-1');
    expect(readingApi.lastSearchTagIds, <String>['tag-1']);

    // Clear filters button removes collection & tag filters in one tap
    await tester.tap(find.byKey(const Key('search_clear_filters_row_button')));
    await tester.pumpAndSettle();
    expect(find.text('Coleção: Todas'), findsOneWidget);
    expect(find.text('Tag: Todas'), findsOneWidget);
  });

  testWidgets(
    'QaScreen exibe coleções e tags no seletor, mostra rótulo ativo e envia collectionId',
    (WidgetTester tester) async {
      final api = _FakeGroupedApiClient(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-9', name: 'Pesquisa Clima', sourceCount: 3),
        ],
        tags: const <TagItem>[
          TagItem(id: 'tag-9', name: 'Energia', sourceCount: 2),
        ],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            kind: 'audio',
            title: 'Relatório Solar',
            language: 'pt-BR',
          ),
        ],
      );
      final readingApi = _FakeScopedReadingApi();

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

      // Open scope selector and pick saved collection
      await tester.tap(find.byKey(const Key('qa_scope_button')));
      await tester.pumpAndSettle();

      expect(find.text('Coleções salvas'), findsOneWidget);
      expect(find.text('Tags'), findsOneWidget);
      expect(find.text('Fontes individuais'), findsOneWidget);

      await tester.tap(find.byKey(const Key('qa_scope_collection_col-9')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('qa_scope_apply_button')));
      await tester.pumpAndSettle();

      // Header displays selected collection name
      expect(find.text('Escopo: Coleção: Pesquisa Clima'), findsOneWidget);

      // Submit question and verify collectionId is sent
      await tester.enterText(
        find.byKey(const Key('qa_question_field')),
        'Qual a principal conclusão?',
      );
      await tester.tap(find.byKey(const Key('qa_send_button')));
      await tester.pumpAndSettle();

      expect(readingApi.lastQaCollectionId, 'col-9');
      expect(readingApi.lastQaScopeIds, isNull);
    },
  );

  testWidgets(
    'Acessibilidade 360x800 com TextScaler 2.0 sem overflow e alvos >= 48 dp',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeGroupedApiClient(
        collections: const <CollectionItem>[
          CollectionItem(id: 'col-1', name: 'Projeto IA', sourceCount: 1),
        ],
        tags: const <TagItem>[
          TagItem(id: 'tag-1', name: 'LLM', sourceCount: 1),
        ],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            kind: 'audio',
            title: 'Palestra sobre Modelos de Linguagem',
            language: 'pt-BR',
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Projeto IA'),
            ],
            tags: <TagSummary>[TagSummary(id: 'tag-1', name: 'LLM')],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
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

      expect(tester.takeException(), isNull);
      final colSize = tester.getSize(
        find.byKey(const Key('library_filter_collection')),
      );
      final tagSize = tester.getSize(
        find.byKey(const Key('library_filter_tag')),
      );
      expect(colSize.height, greaterThanOrEqualTo(48));
      expect(tagSize.height, greaterThanOrEqualTo(48));
    },
  );

  test('HttpDestiladorApiClient e HttpDestiladorReadingApi enviam filtros de coleção e tag', () async {
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() {
      HttpOverrides.global = previousOverrides;
    });
    final capturedRequests = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final body = await utf8.decoder.bind(req).join();
      capturedRequests.add('${req.method} ${req.uri} $body');
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/collections' && req.method == 'GET') {
        req.response.write(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'id': 'c1', 'name': 'Col 1', 'source_count': 1},
          ]),
        );
      } else if (req.uri.path == '/v1/tags' && req.method == 'GET') {
        req.response.write(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'id': 't1', 'name': 'Tag1', 'source_count': 1},
          ]),
        );
      } else if (req.uri.path == '/v1/sources') {
        req.response.write(
          jsonEncode(<String, dynamic>{
            'items': <dynamic>[],
            'next_cursor': null,
          }),
        );
      } else if (req.uri.path == '/v1/search') {
        req.response.write(
          jsonEncode(<String, dynamic>{
            'hits': <dynamic>[],
            'search_mode': 'lexical',
            'total': 0,
          }),
        );
      } else if (req.uri.path == '/v1/qa') {
        req.response.write(
          jsonEncode(<String, dynamic>{
            'session_id': 's1',
            'message_id': 'm1',
            'status': 'insufficient_evidence',
            'answer': 'Sem evidências.',
            'references': <dynamic>[],
            'search_mode': 'lexical',
          }),
        );
      } else if (req.method == 'PATCH' &&
          req.uri.path == '/v1/highlights/hl-1') {
        req.response.write(
          jsonEncode(<String, dynamic>{
            'id': 'hl-1',
            'source_id': 's1',
            'transcript_id': 'tr-1',
            'segment_id': 'seg-1',
            'start_ms': 0,
            'end_ms': 5000,
            'formatted_range': '00:00–00:05',
            'quote': 'Trecho',
            'note': 'Nota via PATCH',
            'review_status': 'reviewed',
            'review_count': 2,
            'created_at': '2026-12-28T10:00:00Z',
          }),
        );
      } else if (req.uri.path == '/v1/highlights') {
        req.response.write(
          jsonEncode(<String, dynamic>{
            'items': <dynamic>[],
            'total': 0,
            'limit': 50,
            'offset': 0,
          }),
        );
      } else {
        req.response.write(jsonEncode(<String, dynamic>{'ok': true}));
      }
      await req.response.close();
    });

    final client = HttpDestiladorApiClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      token: 'secret-tok',
    );
    addTearDown(client.close);
    final reading = HttpDestiladorReadingApi(client);

    final cols = await client.listCollections();
    expect(cols.single.name, 'Col 1');
    final tags = await client.listTags();
    expect(tags.single.name, 'Tag1');

    await client.listSources(collectionId: 'c1', tag: 'Tag1');
    await reading.searchLibrary(
      query: 'teste',
      collectionId: 'c1',
      tagIds: const <String>['t1'],
    );
    await reading.askQa(
      question: 'oi?',
      collectionId: 'c1',
      tagIds: const <String>['t1'],
    );

    expect(
      capturedRequests.any(
        (r) =>
            r.contains('GET /v1/sources?') &&
            r.contains('collection_id=c1') &&
            r.contains('tag=Tag1'),
      ),
      isTrue,
    );
    expect(
      capturedRequests.any(
        (r) =>
            r.contains('POST /v1/search') &&
            r.contains('"collection_id":"c1"') &&
            r.contains('"tag_ids":["t1"]'),
      ),
      isTrue,
    );
    await reading.listAllHighlights(
      collectionId: 'c1',
      tagIds: const <String>['t1', 't2'],
      reviewStatus: 'pending',
    );
    final patched = await reading.updateHighlight(
      'hl-1',
      note: 'Nota via PATCH',
    );
    expect(patched.note, 'Nota via PATCH');
    expect(patched.reviewCount, 2);

    expect(
      capturedRequests.any(
        (r) =>
            r.contains('GET /v1/highlights?') &&
            r.contains('collection_id=c1') &&
            r.contains('tag_ids=t1') &&
            r.contains('tag_ids=t2') &&
            r.contains('review_status=pending'),
      ),
      isTrue,
    );
    expect(
      capturedRequests.any(
        (r) =>
            r.contains('PATCH /v1/highlights/hl-1') &&
            r.contains('"note":"Nota via PATCH"'),
      ),
      isTrue,
    );
    expect(
      capturedRequests.any(
        (r) =>
            r.contains('POST /v1/qa') &&
            r.contains('"collection_id":"c1"') &&
            r.contains('"tag_ids":["t1"]'),
      ),
      isTrue,
    );
  });

  testWidgets(
    'FilterChipDropdown enforces >=48dp touch target and loadCollectionsAndTags returns null for null client',
    (tester) async {
      final result = await loadCollectionsAndTags(null);
      expect(result, isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: FilterChipDropdown(
              key: const Key('test_filter_chip_dropdown'),
              label: 'Coleção',
              selected: false,
              items: const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(value: 'c1', child: Text('Col 1')),
              ],
              onSelected: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final size = tester.getSize(
        find.byKey(const Key('test_filter_chip_dropdown')),
      );
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    },
  );
}
