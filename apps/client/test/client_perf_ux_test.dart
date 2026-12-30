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
import 'package:destilador_client/core/ui_labels.dart';
import 'package:destilador_client/features/export/export_screen.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePlatformFileService implements PlatformFileService {
  _FakePlatformFileService({
    this.pickedFiles = const <PickedLocalFile>[],
    this.savedPath = '/tmp/saved_export.md',
  });

  final List<PickedLocalFile> pickedFiles;
  final String? savedPath;
  int pickCalls = 0;
  int saveOrShareCalls = 0;
  String? lastSuggestedFilename;
  List<int>? lastSavedBytes;

  @override
  Future<List<PickedLocalFile>> pickMediaFiles({
    required List<String> allowedExtensions,
  }) async {
    pickCalls += 1;
    return pickedFiles;
  }

  @override
  Future<String?> saveOrShareExport({
    required List<int> bytes,
    required String suggestedFilename,
    required String mimeType,
  }) async {
    saveOrShareCalls += 1;
    lastSuggestedFilename = suggestedFilename;
    lastSavedBytes = bytes;
    return savedPath;
  }
}

class _MinimalFakeApi implements DestiladorApiClient {
  String? pairedCode;
  String? pairedDevice;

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
  }) async => const <SourceItem>[];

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
  }) async => const UploadResult(sourceId: 'src-picked-1', asrRequired: false);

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
  Future<String> exchangePairingCode(String code, String deviceName) async {
    pairedCode = code;
    pairedDevice = deviceName;
    return 'tok-first-run-999';
  }
}

class _MinimalExportReadingApi implements DestiladorReadingApi {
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
  }) async => const ExportResult(
    exportId: 'exp-native-1',
    format: 'md',
    includeTranscript: false,
    bytes: 18,
    contentHash: 'abc123',
    suggestedFilename: 'destilador_nota.md',
  );

  @override
  Future<List<int>> downloadExportBytes(String exportId) async =>
      utf8.encode('# Nota exportada\n');

  @override
  Future<bool> hasSourceMedia(String sourceId) async => false;

  @override
  Future<File?> downloadSourceMediaToFile(
    String sourceId,
    File targetFile,
  ) async => null;

  @override
  Future<HighlightItem> updateHighlight(String highlightId, {String? note}) =>
      throw UnimplementedError();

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
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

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
  }) => throw UnimplementedError();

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
  group('DestiladorHttpTransport streaming & backups', () {
    test('uploadFile streams from disk, HEAD probes media, downloadSourceMediaToFile streams to disk, and listBackups parses', () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      final mediaPayload = List<int>.generate(4096, (i) => i % 251);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      String? receivedUploadBody;
      server.listen((HttpRequest req) async {
        if (req.method == 'POST' && req.uri.path == '/v1/sources/upload') {
          receivedUploadBody = await utf8.decoder.bind(req).join();
          req.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'source_id': 'src-stream-1',
                'asr_required': false,
              }),
            );
          await req.response.close();
          return;
        }
        if (req.method == 'HEAD' &&
            req.uri.path == '/v1/sources/src-stream-1/media') {
          req.response
            ..statusCode = 200
            ..headers.set('content-length', mediaPayload.length.toString());
          await req.response.close();
          return;
        }
        if (req.method == 'HEAD' &&
            req.uri.path == '/v1/sources/src-missing/media') {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        if (req.method == 'GET' &&
            req.uri.path == '/v1/sources/src-stream-1/media') {
          req.response
            ..statusCode = 200
            ..add(mediaPayload);
          await req.response.close();
          return;
        }
        if (req.method == 'GET' && req.uri.path == '/v1/backups') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'backup_id': 'bk-1',
                    'filename': 'destilador_backup_2026.zip',
                    'db_sha256': 'deadbeef',
                    'bytes': 1024,
                    'created_at': '2026-12-25T10:00:00Z',
                  },
                ],
              }),
            );
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final client = HttpDestiladorApiClient(
        baseUrl: baseUrl,
        token: 'tok-stream-test',
      );
      final reading = HttpDestiladorReadingApi(client);
      addTearDown(client.close);

      final tempDir = await Directory.systemTemp.createTemp(
        'destilador_stream_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final srtFile = File('${tempDir.path}${Platform.pathSeparator}aula.srt');
      await srtFile.writeAsString('1\n00:00:00,000 --> 00:00:02,000\nOlá\n');

      final uploaded = await client.uploadFile(
        filePath: srtFile.path,
        title: 'Streamed SRT',
        permissionConfirmed: true,
      );
      expect(uploaded.sourceId, 'src-stream-1');
      expect(receivedUploadBody, contains('00:00:00,000 --> 00:00:02,000'));
      expect(receivedUploadBody, contains('name="permission_confirmed"'));

      expect(await reading.hasSourceMedia('src-stream-1'), isTrue);
      expect(await reading.hasSourceMedia('src-missing'), isFalse);

      final downloadedFile = File(
        '${tempDir.path}${Platform.pathSeparator}downloaded.bin',
      );
      final resultFile = await reading.downloadSourceMediaToFile(
        'src-stream-1',
        downloadedFile,
      );
      expect(resultFile, isNotNull);
      expect(await resultFile!.readAsBytes(), mediaPayload);

      final backups = await reading.listBackups();
      expect(backups, hasLength(1));
      expect(backups.first.filename, 'destilador_backup_2026.zip');
      expect(backups.first.dbSha256, 'deadbeef');
    });
  });

  group('FileClientStateStore + TokenStore', () {
    test(
      'persists token in TokenStore and never writes token to JSON file',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'destilador_token_store_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final stateFile = File(
          '${tempDir.path}${Platform.pathSeparator}client_state.json',
        );
        final tokenStore = MemoryTokenStore();

        final store1 = FileClientStateStore(
          file: stateFile,
          tokenStore: tokenStore,
          environment: const <String, String>{},
        );
        await store1.saveBaseUrl('http://192.168.1.50:8765');
        await store1.saveToken('super-secret-token-xyz');

        final rawJson = await stateFile.readAsString();
        expect(rawJson, contains('192.168.1.50:8765'));
        expect(rawJson, isNot(contains('super-secret-token-xyz')));
        expect(rawJson, isNot(contains('"token"')));

        final store2 = FileClientStateStore(
          file: stateFile,
          tokenStore: tokenStore,
          environment: const <String, String>{},
        );
        expect(await store2.loadToken(), 'super-secret-token-xyz');
        expect(await store2.loadBaseUrl(), 'http://192.168.1.50:8765');
      },
    );
  });

  group('Native file picker, export share, and first-run pairing UX', () {
    testWidgets('ImportScreen native picker populates chips with byte sizes', (
      WidgetTester tester,
    ) async {
      final fileService = _FakePlatformFileService(
        pickedFiles: const <PickedLocalFile>[
          PickedLocalFile(
            name: 'palestra.mp3',
            path: '/tmp/palestra.mp3',
            sizeBytes: 2097152,
          ),
        ],
      );
      final api = _MinimalFakeApi();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(
              apiClient: api,
              fileService: fileService,
              onImported: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_pick_files_button')));
      await tester.pumpAndSettle();

      expect(fileService.pickCalls, 1);
      expect(find.byKey(const Key('import_picked_file_0')), findsOneWidget);
      expect(find.textContaining('palestra.mp3 (2.0 MB)'), findsOneWidget);
    });

    testWidgets(
      'ExportScreen native Save As / Share invokes PlatformFileService',
      (WidgetTester tester) async {
        final fileService = _FakePlatformFileService(
          savedPath: '/tmp/destilador_nota.md',
        );
        final readingApi = _MinimalExportReadingApi();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: ExportScreen(
              readingApi: readingApi,
              fileService: fileService,
              sourceId: 'src-1',
              sourceTitle: 'Nota de Teste',
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final btn = find.byKey(const Key('export_native_save_share_button'));
        await tester.scrollUntilVisible(
          btn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(btn);
        await tester.pumpAndSettle();

        expect(fileService.saveOrShareCalls, 1);
        expect(fileService.lastSuggestedFilename, 'destilador_nota.md');
        expect(
          utf8.decode(fileService.lastSavedBytes!),
          contains('Nota exportada'),
        );
      },
    );

    testWidgets(
      'DestiladorApp first-run pairing overlay pairs and shows persistent paired-host bar',
      (WidgetTester tester) async {
        final api = _MinimalFakeApi();
        final store = MemoryClientStateStore();

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: api,
            stateStore: store,
            requireInitialPairing: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('first_run_pairing_overlay')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('first_run_url_field')),
          'http://192.168.1.25:8765',
        );
        await tester.enterText(
          find.byKey(const Key('first_run_code_field')),
          '654321',
        );
        await tester.tap(find.byKey(const Key('first_run_pair_submit_button')));
        await tester.pumpAndSettle();

        expect(api.pairedCode, '654321');
        expect(await store.loadToken(), 'tok-first-run-999');
        expect(
          find.byKey(const Key('first_run_pairing_overlay')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell_paired_host_bar')), findsOneWidget);
        expect(find.textContaining('192.168.1.25:8765'), findsOneWidget);
      },
    );
  });

  group('ui_labels plain Portuguese helpers', () {
    test('generateLensKeyFromTitle strips accents and formats snake_case', () {
      expect(
        generateLensKeyFromTitle('Decisões Arquiteturais & Riscos!'),
        'decisoes_arquiteturais_riscos',
      );
      expect(generateLensKeyFromTitle('   '), 'lente');
    });

    test('formatHostSummary and formatByteSize format cleanly', () {
      expect(
        formatHostSummary('http://127.0.0.1:8765'),
        'Este computador (127.0.0.1:8765)',
      );
      expect(
        formatHostSummary('http://192.168.0.10:8765'),
        '192.168.0.10:8765',
      );
      expect(formatByteSize(512), '512 B');
      expect(formatByteSize(2048), '2.0 KB');
      expect(formatByteSize(3 * 1024 * 1024), '3.0 MB');
    });

    test('label helpers map technical keys to plain Portuguese', () {
      expect(formatLensKeyLabel('technical'), 'Técnica');
      expect(formatLensKeyLabel('critica'), 'critica');
      expect(formatLensKeyLabel('minha_lente'), 'Minha lente');
      expect(formatTranscriptMethodLabel('asr'), 'Transcrição automática');
      expect(formatTranscriptMethodLabel('subtitle'), 'Legenda enviada');
      expect(isRemoteProviderProfile('remote_openai'), isTrue);
      expect(isRemoteProviderProfile('local_ollama'), isFalse);
      expect(
        formatProviderProfileLabel('remote_openai'),
        'OpenAI na nuvem (requer permissão)',
      );
    });
  });
}
