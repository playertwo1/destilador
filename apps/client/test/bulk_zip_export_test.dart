import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/platform_file_service.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/export/export_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingFileService implements PlatformFileService {
  String? lastSuggestedFilename;
  List<int>? lastBytes;
  String? lastMimeType;

  @override
  Future<List<PickedLocalFile>> pickMediaFiles({
    required List<String> allowedExtensions,
  }) async => const <PickedLocalFile>[];

  @override
  Future<String?> saveOrShareExport({
    required String suggestedFilename,
    required List<int> bytes,
    required String mimeType,
  }) async {
    lastSuggestedFilename = suggestedFilename;
    lastBytes = bytes;
    lastMimeType = mimeType;
    return '/tmp/$suggestedFilename';
  }
}

class _BulkExportReadingApi implements DestiladorReadingApi {
  String? lastSourceId;
  List<String>? lastScopeSourceIds;
  String? lastCollectionId;
  List<String>? lastTagIds;
  String? lastFormat;
  String? lastMarkdownPreset;
  bool? lastIncludeFrontmatter;
  String? lastFilenamePattern;

  // Raw ZIP header bytes (PK\x03\x04 + non-UTF8 bytes) to ensure ExportScreen
  // never attempts to render binary ZIP bytes in a text preview widget.
  static const List<int> fakeZipBytes = <int>[
    0x50,
    0x4B,
    0x03,
    0x04,
    0xFF,
    0xFE,
    0x00,
    0x01,
  ];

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
  }) async {
    lastSourceId = sourceId;
    lastScopeSourceIds = scopeSourceIds;
    lastCollectionId = collectionId;
    lastTagIds = tagIds;
    lastFormat = format;
    lastMarkdownPreset = markdownPreset;
    lastIncludeFrontmatter = includeFrontmatter;
    lastFilenamePattern = filenamePattern;
    return ExportResult(
      exportId: 'exp-zip-1',
      format: format,
      contentHash: 'sha256-zip-1',
      bytes: fakeZipBytes.length,
      includeTranscript: includeTranscript,
      sourceCount: scopeSourceIds?.length ?? 2,
      archiveEntries: format == 'zip'
          ? const <String>['arquitetura-sqlite.md', 'pipelines-locais.md']
          : const <String>[],
      suggestedFilename: format == 'zip'
          ? 'colecao-engenharia.zip'
          : 'destilador_nota.$format',
      markdownPreset: markdownPreset,
      includeFrontmatter: includeFrontmatter,
      filenamePattern: filenamePattern,
    );
  }

  @override
  Future<List<int>> downloadExportBytes(String exportId) async => fakeZipBytes;

  @override
  Future<Map<String, dynamic>> getSettings() async => <String, dynamic>{
    'export_markdown_preset': 'obsidian',
    'export_include_frontmatter': true,
    'export_filename_pattern': 'title_slug',
  };

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async => updates;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BulkLibraryApi implements DestiladorApiClient, DestiladorCollectionsApi {
  _BulkLibraryApi({
    required this.sources,
    required this.collections,
    required this.tags,
  });

  final List<SourceItem> sources;
  final List<CollectionItem> collections;
  final List<TagItem> tags;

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
    return sources
        .where((src) {
          if (collectionId != null && collectionId.isNotEmpty) {
            if (!src.collections.any((c) => c.id == collectionId)) {
              return false;
            }
          }
          if (tag != null && tag.isNotEmpty) {
            if (!src.tags.any(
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
  Future<List<LensItem>> listLenses() async => const <LensItem>[];

  @override
  Future<List<CollectionItem>> listCollections() async => collections;

  @override
  Future<List<TagItem>> listTags() async => tags;

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AllowLocalHttpOverrides extends HttpOverrides {}

void main() {
  test('ExportResult.fromJson parses source_count and archive_entries', () {
    final parsed = ExportResult.fromJson(<String, dynamic>{
      'export_id': 'exp-1',
      'format': 'zip',
      'content_hash': 'abc',
      'bytes': 512,
      'include_transcript': false,
      'source_count': 2,
      'archive_entries': <String>['nota-a.md', 'nota-b.md'],
      'suggested_filename': 'colecao-estudos.zip',
    });

    expect(parsed.format, 'zip');
    expect(parsed.sourceCount, 2);
    expect(parsed.archiveEntries, <String>['nota-a.md', 'nota-b.md']);
    expect(parsed.suggestedFilename, 'colecao-estudos.zip');
  });

  test(
    'HttpDestiladorReadingApi.createExport sends collection_id and tag_ids',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        Map<String, dynamic>? receivedBody;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);

        server.listen((req) async {
          final raw = await utf8.decoder.bind(req).join();
          receivedBody = jsonDecode(raw) as Map<String, dynamic>;
          req.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'export_id': 'exp-http-zip',
                'format': 'zip',
                'content_hash': 'deadbeef',
                'bytes': 256,
                'include_transcript': false,
                'source_count': 2,
                'archive_entries': <String>['a.md', 'b.md'],
                'suggested_filename': 'colecao-eng.zip',
              }),
            );
          await req.response.close();
        });

        final baseClient = HttpDestiladorApiClient(
          baseUrl: 'http://127.0.0.1:${server.port}',
          token: 'tok-test',
        );
        final readingApi = HttpDestiladorReadingApi(baseClient);
        addTearDown(baseClient.close);

        final result = await readingApi.createExport(
          collectionId: 'col-1',
          tagIds: const <String>['tag-obsidian'],
          format: 'zip',
          markdownPreset: 'obsidian',
          includeFrontmatter: true,
          filenamePattern: 'title_slug',
        );

        expect(receivedBody?['collection_id'], 'col-1');
        expect(receivedBody?['tag_ids'], <String>['tag-obsidian']);
        expect(receivedBody?['format'], 'zip');
        expect(result.sourceCount, 2);
        expect(result.archiveEntries, <String>['a.md', 'b.md']);
      }, _AllowLocalHttpOverrides());
    },
  );

  testWidgets(
    'ExportScreen defaults to ZIP for collection scope, previews archive entries, hides clipboard copy, and saves with application/zip',
    (tester) async {
      final readingApi = _BulkExportReadingApi();
      final fileService = _RecordingFileService();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ExportScreen(
            readingApi: readingApi,
            fileService: fileService,
            collectionId: 'col-eng',
            collectionName: 'Engenharia',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scope summary card is displayed and clipboard copy is hidden for ZIP
      expect(
        find.byKey(const Key('export_scope_summary_card')),
        findsOneWidget,
      );
      expect(find.textContaining('Coleção "Engenharia"'), findsOneWidget);
      expect(find.text('Copiar Markdown'), findsNothing);

      // Generate ZIP preview
      await tester.scrollUntilVisible(
        find.text('Gerar prévia'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();

      expect(readingApi.lastCollectionId, 'col-eng');
      expect(readingApi.lastFormat, 'zip');
      expect(readingApi.lastMarkdownPreset, 'obsidian');
      expect(readingApi.lastIncludeFrontmatter, isTrue);
      expect(readingApi.lastFilenamePattern, 'title_slug');

      // Archive file list is rendered (never raw binary ZIP bytes)
      await tester.scrollUntilVisible(
        find.byKey(const Key('export_zip_entries_preview')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.byKey(const Key('export_zip_entries_preview')),
        findsOneWidget,
      );
      expect(find.text('arquitetura-sqlite.md'), findsOneWidget);
      expect(find.text('pipelines-locais.md'), findsOneWidget);
      expect(find.textContaining('PK'), findsNothing);

      // Save / share passes application/zip MIME type
      await tester.scrollUntilVisible(
        find.byKey(const Key('export_native_save_share_button')),
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(
        find.byKey(const Key('export_native_save_share_button')),
      );
      await tester.pumpAndSettle();

      expect(fileService.lastMimeType, 'application/zip');
      expect(fileService.lastSuggestedFilename, 'colecao-engenharia.zip');
      expect(fileService.lastBytes, _BulkExportReadingApi.fakeZipBytes);
    },
  );

  testWidgets(
    'LibraryScreen supports collection filter export and multi-select bulk ZIP export',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const col = CollectionItem(
        id: 'col-1',
        name: 'Engenharia',
        sourceCount: 2,
      );
      const tag = TagItem(id: 'tag-1', name: 'obsidian', sourceCount: 1);
      final api = _BulkLibraryApi(
        collections: const <CollectionItem>[col],
        tags: const <TagItem>[tag],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            title: 'Arquitetura SQLite',
            kind: 'subtitle',
            language: 'pt-BR',
            status: 'ready',
            insightsCount: 3,
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Engenharia'),
            ],
            tags: <TagSummary>[TagSummary(id: 'tag-1', name: 'obsidian')],
          ),
          SourceItem(
            id: 'src-2',
            title: 'Pipelines Locais',
            kind: 'subtitle',
            language: 'pt-BR',
            status: 'ready',
            insightsCount: 2,
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Engenharia'),
            ],
          ),
        ],
      );

      final capturedScopes = <LibraryExportScope>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
              onExportScope: capturedScopes.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Filter by collection and export in two taps
      await tester.tap(find.byKey(const Key('library_filter_collection')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Engenharia').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('library_export_filter_button')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('library_export_filter_button')));
      await tester.pumpAndSettle();

      expect(capturedScopes, hasLength(1));
      expect(capturedScopes.first.collectionId, 'col-1');
      expect(capturedScopes.first.collectionName, 'Engenharia');
      expect(capturedScopes.first.scopeSourceIds, isNull);

      // 2) Multi-select mode: select two sources and export
      await tester.tap(
        find.byKey(const Key('library_toggle_selection_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('library_selection_toolbar')),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(const Key('source_select_checkbox_src-1')),
      );
      await tester.tap(find.byKey(const Key('source_select_checkbox_src-1')));
      await tester.ensureVisible(
        find.byKey(const Key('source_select_checkbox_src-2')),
      );
      await tester.tap(find.byKey(const Key('source_select_checkbox_src-2')));
      await tester.pumpAndSettle();

      expect(find.text('2 fontes selecionadas'), findsOneWidget);
      await tester.tap(find.byKey(const Key('library_export_selected_button')));
      await tester.pumpAndSettle();

      expect(capturedScopes, hasLength(2));
      expect(capturedScopes.last.scopeSourceIds, <String>['src-1', 'src-2']);
      expect(find.byKey(const Key('library_selection_toolbar')), findsNothing);
    },
  );

  testWidgets(
    'DestiladorApp shell opens ExportScreen from LibraryScreen bulk export and returns to library on back',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const col = CollectionItem(
        id: 'col-1',
        name: 'Engenharia',
        sourceCount: 2,
      );
      final api = _BulkLibraryApi(
        collections: const <CollectionItem>[col],
        tags: const <TagItem>[],
        sources: const <SourceItem>[
          SourceItem(
            id: 'src-1',
            title: 'Arquitetura SQLite',
            kind: 'subtitle',
            language: 'pt-BR',
            status: 'ready',
            insightsCount: 3,
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Engenharia'),
            ],
          ),
          SourceItem(
            id: 'src-2',
            title: 'Pipelines Locais',
            kind: 'subtitle',
            language: 'pt-BR',
            status: 'ready',
            insightsCount: 2,
            collections: <CollectionSummary>[
              CollectionSummary(id: 'col-1', name: 'Engenharia'),
            ],
          ),
        ],
      );
      final readingApi = _BulkExportReadingApi();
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

      // Filter by collection and tap Exportar coleção
      await tester.tap(find.byKey(const Key('library_filter_collection')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Engenharia').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('library_export_filter_button')));
      await tester.pumpAndSettle();

      // ExportScreen opens in the detail panel with ZIP pre-selected
      expect(find.byType(ExportScreen), findsOneWidget);
      expect(
        find.byKey(const Key('export_scope_summary_card')),
        findsOneWidget,
      );

      // Back returns to the library (closes ExportScreen instead of opening ResultScreen)
      await tester.tap(find.byTooltip('Voltar'));
      await tester.pumpAndSettle();

      expect(find.byType(ExportScreen), findsNothing);
      expect(find.byType(LibraryScreen), findsOneWidget);
    },
  );

  testWidgets(
    'ExportScreen skips downloadExportBytes on ZIP preview, streams on save, and disables SRT for multi-source scope',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var downloadBytesCalls = 0;
      var downloadToFileCalls = 0;
      var streamSaveCalls = 0;

      final readingApi = _StreamingZipReadingApi(
        onDownloadBytes: () => downloadBytesCalls++,
        onDownloadToFile: () => downloadToFileCalls++,
      );
      final fileService = _StreamingRecordingFileService(
        onStreamSave: () => streamSaveCalls++,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ExportScreen(
            readingApi: readingApi,
            fileService: fileService,
            scopeSourceIds: const <String>['src-1', 'src-2'],
            sourceTitle: '2 fontes selecionadas',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Multi-source scope disables SRT chip and shows helper note
      final srtChip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'SRT'),
      );
      expect(srtChip.onSelected, isNull);
      expect(
        find.text('SRT está disponível apenas ao exportar uma única fonte.'),
        findsOneWidget,
      );

      // ZIP preview renders archiveEntries without calling downloadExportBytes
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();

      expect(downloadBytesCalls, 0);
      expect(find.text('arquitetura-sqlite.md'), findsOneWidget);
      expect(find.text('pipelines-locais.md'), findsOneWidget);

      // Saving with primary native button streams directly to disk via StreamingPlatformFileService
      await tester.ensureVisible(
        find.byKey(const Key('export_native_save_share_button')),
      );
      await tester.tap(
        find.byKey(const Key('export_native_save_share_button')),
      );
      await tester.pumpAndSettle();

      expect(downloadBytesCalls, 0);
      expect(streamSaveCalls, 1);
      expect(downloadToFileCalls, 1);
    },
  );
}

class _StreamingZipReadingApi extends _BulkExportReadingApi
    implements DestiladorStreamingExportApi {
  _StreamingZipReadingApi({
    required this.onDownloadBytes,
    required this.onDownloadToFile,
  });

  final VoidCallback onDownloadBytes;
  final VoidCallback onDownloadToFile;

  @override
  Future<List<int>> downloadExportBytes(String exportId) async {
    onDownloadBytes();
    return super.downloadExportBytes(exportId);
  }

  @override
  Future<File> downloadExportToFile(String exportId, File destination) async {
    onDownloadToFile();
    return destination;
  }
}

class _StreamingRecordingFileService extends _RecordingFileService
    implements StreamingPlatformFileService {
  _StreamingRecordingFileService({required this.onStreamSave});

  final VoidCallback onStreamSave;

  @override
  Future<String?> saveOrShareExportFromStream({
    required String suggestedFilename,
    required String mimeType,
    required Future<void> Function(File targetFile) writeToFile,
  }) async {
    onStreamSave();
    final target = File('/tmp/$suggestedFilename');
    await writeToFile(target);
    return target.path;
  }
}
