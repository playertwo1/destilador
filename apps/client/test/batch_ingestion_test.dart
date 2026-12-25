import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _BatchFakeApiClient implements DestiladorApiClient {
  _BatchFakeApiClient({
    this.lenses = const <LensItem>[],
    this.preflightBatchResult,
    this.uploadBatchResult,
    Map<String, JobStatus>? jobsById,
  }) : _jobsById = Map<String, JobStatus>.from(
          jobsById ?? const <String, JobStatus>{},
        );

  final List<LensItem> lenses;
  BatchPreflightResult? preflightBatchResult;
  BatchImportResult? uploadBatchResult;
  final Map<String, JobStatus> _jobsById;

  List<Map<String, dynamic>>? lastPreflightItems;
  bool? lastPreflightPermission;
  List<String>? lastUploadPaths;
  bool? lastUploadPermission;
  List<Map<String, dynamic>>? lastUrlBatchItems;
  int? lastUrlBatchMaxEpisodes;
  List<String>? lastDistillSourceIds;
  List<String>? lastDistillLensIds;
  String? lastDistillModelProfile;
  String? lastDistillObjective;
  final List<String> polledJobIds = <String>[];

  void setJob(String jobId, JobStatus status) {
    _jobsById[jobId] = status;
  }

  @override
  Future<Map<String, dynamic>> health() async =>
      <String, dynamic>{'status': 'ok'};

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async =>
      const <SourceItem>[];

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
  }) async =>
      const PreflightResult(supported: true, requiresAsr: false);

  @override
  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  }) async {
    lastPreflightItems = items;
    lastPreflightPermission = permissionConfirmed;
    return preflightBatchResult ??
        BatchPreflightResult(
          total: items.length,
          supportedCount: items.length,
          unsupportedCount: 0,
          duplicateCount: 0,
          items: List<BatchPreflightItemResult>.generate(
            items.length,
            (i) => BatchPreflightItemResult(
              index: i,
              kind: (items[i]['kind'] ?? 'subtitle').toString(),
              supported: true,
              requiresAsr: false,
              filename: items[i]['filename']?.toString(),
              url: items[i]['url']?.toString(),
            ),
          ),
        );
  }

  @override
  Future<UploadResult> uploadFile({
    required String filePath,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    List<int>? bytes,
    String? filename,
  }) async =>
      const UploadResult(sourceId: 'src-single', asrRequired: false);

  @override
  Future<BatchImportResult> uploadFilesBatch({
    required List<String> filePaths,
    List<String>? titles,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    lastUploadPaths = List<String>.from(filePaths);
    lastUploadPermission = permissionConfirmed;
    if (uploadBatchResult != null) return uploadBatchResult!;
    final items = List<BatchImportItemResult>.generate(
      filePaths.length,
      (i) => BatchImportItemResult(
        index: i,
        status: 'created',
        sourceId: 'src-batch-${i + 1}',
        title: 'Aula ${i + 1}',
        filename: 'aula_${i + 1}.srt',
      ),
    );
    return BatchImportResult(
      total: items.length,
      createdCount: items.length,
      duplicateCount: 0,
      errorCount: 0,
      sourceIds: items.map((e) => e.sourceId!).toList(growable: false),
      items: items,
    );
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async =>
      SourceItem(
        id: 'src-url-single',
        kind: kind,
        title: title,
        language: language,
        canonicalUrl: url,
      );

  @override
  Future<BatchImportResult> createUrlSourcesBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    int maxEpisodes = 10,
    bool expandRss = true,
  }) async {
    lastUrlBatchItems = items;
    lastUrlBatchMaxEpisodes = maxEpisodes;
    final results = List<BatchImportItemResult>.generate(
      items.length,
      (i) => BatchImportItemResult(
        index: i,
        status: 'created',
        sourceId: 'src-url-${i + 1}',
        title: 'URL ${i + 1}',
        url: items[i]['url']?.toString(),
      ),
    );
    return BatchImportResult(
      total: results.length,
      createdCount: results.length,
      duplicateCount: 0,
      errorCount: 0,
      sourceIds: results.map((e) => e.sourceId!).toList(growable: false),
      items: results,
    );
  }

  @override
  Future<List<LensItem>> listLenses() async => lenses;

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  }) =>
      throw UnimplementedError();

  @override
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async =>
      JobStatus(
        jobId: 'job-single',
        sourceId: sourceId,
        state: 'queued',
        stage: 'queued',
      );

  @override
  Future<BatchDistillResult> startDistillBatch({
    required List<String> sourceIds,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async {
    lastDistillSourceIds = List<String>.from(sourceIds);
    lastDistillLensIds = List<String>.from(lensIds);
    lastDistillModelProfile = modelProfile;
    lastDistillObjective = objective;
    final items = List<BatchDistillItemResult>.generate(
      sourceIds.length,
      (i) {
        final jobId = 'job-batch-${i + 1}';
        _jobsById.putIfAbsent(
          jobId,
          () => JobStatus(
            jobId: jobId,
            sourceId: sourceIds[i],
            state: 'queued',
            stage: 'queued',
          ),
        );
        return BatchDistillItemResult(
          sourceId: sourceIds[i],
          status: 'queued',
          jobId: jobId,
          state: 'queued',
          stage: 'queued',
        );
      },
    );
    return BatchDistillResult(
      total: items.length,
      queuedCount: items.length,
      errorCount: 0,
      jobIds: items.map((e) => e.jobId!).toList(growable: false),
      items: items,
    );
  }

  @override
  Future<JobStatus> getJob(String jobId) async {
    polledJobIds.add(jobId);
    final status = _jobsById[jobId];
    if (status == null) {
      throw const ApiException(404, 'NOT_FOUND', 'Job não encontrado.');
    }
    return status;
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async => _jobsById[jobId]!;

  @override
  Future<JobStatus> retryJob(String jobId) async => _jobsById[jobId]!;

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async =>
      'tok-batch';
}

Widget _wrap(Widget child, {Size size = const Size(900, 1000)}) {
  return MaterialApp(
    theme: buildDestiladorTheme(),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: Scaffold(body: child),
    ),
  );
}

const List<LensItem> _twoLenses = <LensItem>[
  LensItem(
    id: 'lens-tech',
    key: 'technical',
    title: 'Técnica',
    description: 'Arquitetura e APIs.',
    prompt: 'Extraia técnicas.',
  ),
  LensItem(
    id: 'lens-prac',
    key: 'practical',
    title: 'Prática',
    description: 'Passos acionáveis.',
    prompt: 'Extraia ações.',
  ),
];

void main() {
  group('Batch Ingestion & Multi-Item Import Queue', () {
    testWidgets(
      'Tela 02 — Importação em lote de 10 arquivos com 1 confirmação dispara onBatchImported',
      (WidgetTester tester) async {
        final api = _BatchFakeApiClient();
        List<ImportedSourceRef>? importedBatch;

        await tester.pumpWidget(
          _wrap(
            ImportScreen(
              apiClient: api,
              onImported: (_, _) {},
              onBatchImported: (sources) => importedBatch = sources,
            ),
          ),
        );

        final paths = List<String>.generate(
          10,
          (i) => '/tmp/curso/aula_${i + 1}.srt',
        ).join('\n');
        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          paths,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('import_batch_count_badge')), findsOneWidget);
        expect(find.text('10 itens (máx. 50)'), findsOneWidget);
        expect(find.text('Importar (10)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('import_submit_button')),
        );
        await tester.tap(find.byKey(const Key('import_submit_button')));
        await tester.pumpAndSettle();

        expect(api.lastUploadPaths, hasLength(10));
        expect(api.lastUploadPermission, isTrue);
        expect(importedBatch, isNotNull);
        expect(importedBatch, hasLength(10));
        expect(importedBatch!.first.sourceId, 'src-batch-1');
        expect(importedBatch!.last.sourceId, 'src-batch-10');
      },
    );

    testWidgets(
      'Tela 02 — Preflight em lote de URLs exibe status por item e alternativas legais para bloqueados',
      (WidgetTester tester) async {
        final api = _BatchFakeApiClient(
          preflightBatchResult: const BatchPreflightResult(
            total: 2,
            supportedCount: 1,
            unsupportedCount: 1,
            duplicateCount: 0,
            items: <BatchPreflightItemResult>[
              BatchPreflightItemResult(
                index: 0,
                kind: 'rss',
                supported: true,
                requiresAsr: true,
                url: 'https://podcast.example.com/feed.xml',
              ),
              BatchPreflightItemResult(
                index: 1,
                kind: 'url',
                supported: false,
                requiresAsr: false,
                url: 'https://www.youtube.com/watch?v=abc',
                alternatives: <String>[
                  'Envie o arquivo de legenda (.srt/.vtt) ou áudio local.',
                ],
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrap(
            ImportScreen(
              apiClient: api,
              onImported: (_, _) {},
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('import_mode_url')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('import_url_field')),
          'https://podcast.example.com/feed.xml\nhttps://www.youtube.com/watch?v=abc',
        );
        await tester.pumpAndSettle();

        // RSS URL detected -> max episodes field is displayed
        expect(find.byKey(const Key('import_max_episodes_field')), findsOneWidget);

        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('import_preflight_button')),
        );
        await tester.tap(find.byKey(const Key('import_preflight_button')));
        await tester.pumpAndSettle();

        expect(api.lastPreflightItems, hasLength(2));
        expect(api.lastPreflightPermission, isTrue);
        expect(find.byKey(const Key('import_batch_preflight_card')), findsOneWidget);
        expect(find.byKey(const Key('import_url_rejected_card')), findsOneWidget);
        expect(
          find.textContaining('Envie o arquivo de legenda'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Tela 02 — Falha parcial exibe card de resumo com Abrir existente e Continuar para lentes',
      (WidgetTester tester) async {
        final api = _BatchFakeApiClient(
          uploadBatchResult: const BatchImportResult(
            total: 3,
            createdCount: 1,
            duplicateCount: 1,
            errorCount: 1,
            sourceIds: <String>['src-ok-1'],
            items: <BatchImportItemResult>[
              BatchImportItemResult(
                index: 0,
                status: 'created',
                sourceId: 'src-ok-1',
                title: 'Aula Nova',
                filename: 'nova.srt',
              ),
              BatchImportItemResult(
                index: 1,
                status: 'duplicate',
                existingSourceId: 'src-existing-9',
                title: 'Aula Duplicada',
                filename: 'dup.srt',
              ),
              BatchImportItemResult(
                index: 2,
                status: 'error',
                filename: 'bad.exe',
                errorCode: 'UNSUPPORTED_FORMAT',
                errorMessage: 'Formato não suportado.',
              ),
            ],
          ),
        );

        String? openedExistingId;
        List<ImportedSourceRef>? continuedBatch;

        await tester.pumpWidget(
          _wrap(
            ImportScreen(
              apiClient: api,
              onImported: (_, _) {},
              onOpenExistingSource: (id) => openedExistingId = id,
              onBatchImported: (sources) => continuedBatch = sources,
            ),
          ),
        );

        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          '/tmp/nova.srt\n/tmp/dup.srt\n/tmp/bad.exe',
        );
        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('import_submit_button')),
        );
        await tester.tap(find.byKey(const Key('import_submit_button')));
        await tester.pumpAndSettle();

        // Partial result stays on Screen 02 and shows summary card
        expect(continuedBatch, isNull);
        expect(find.byKey(const Key('import_batch_result_card')), findsOneWidget);
        expect(find.textContaining('1 criadas'), findsOneWidget);
        expect(find.textContaining('1 duplicadas'), findsOneWidget);
        expect(find.textContaining('1 erros'), findsOneWidget);

        // Tap Abrir existente on duplicate row
        await tester.ensureVisible(find.text('Abrir existente'));
        await tester.tap(find.text('Abrir existente'));
        await tester.pumpAndSettle();
        expect(openedExistingId, 'src-existing-9');

        // Tap Continuar para lentes
        await tester.ensureVisible(
          find.byKey(const Key('import_continue_to_lenses_button')),
        );
        await tester.tap(
          find.byKey(const Key('import_continue_to_lenses_button')),
        );
        await tester.pumpAndSettle();

        expect(continuedBatch, isNotNull);
        expect(continuedBatch!.map((e) => e.sourceId), <String>['src-ok-1']);
      },
    );

    testWidgets(
      'Tela 03 — Seleção de lentes compartilhada em lote chama startDistillBatch com 2 lentes',
      (WidgetTester tester) async {
        final api = _BatchFakeApiClient(lenses: _twoLenses);
        List<String>? startedJobIds;

        final batchSources = List<ImportedSourceRef>.generate(
          3,
          (i) => ImportedSourceRef(
            sourceId: 'src-b-${i + 1}',
            title: 'Fonte ${i + 1}',
          ),
        );

        await tester.pumpWidget(
          _wrap(
            LensesScreen(
              api: api,
              stateStore: MemoryClientStateStore(),
              sourceId: batchSources.first.sourceId,
              sourceTitle: batchSources.first.title,
              batchSources: batchSources,
              onJobStarted: (_) {},
              onBatchJobsStarted: (ids) => startedJobIds = ids,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Lote: 3 fontes selecionadas'), findsOneWidget);

        await tester.tap(find.text('Técnica'));
        await tester.tap(find.text('Prática'));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(const Key('start_distill_button')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Iniciar destilação (3 fontes)'), findsOneWidget);
        await tester.tap(find.byKey(const Key('start_distill_button')));
        await tester.pumpAndSettle();

        expect(
          api.lastDistillSourceIds,
          <String>['src-b-1', 'src-b-2', 'src-b-3'],
        );
        expect(
          api.lastDistillLensIds,
          unorderedEquals(<String>['lens-tech', 'lens-prac']),
        );
        expect(startedJobIds, <String>['job-batch-1', 'job-batch-2', 'job-batch-3']);
      },
    );

    testWidgets(
      'DestiladorShell — Fluxo completo em lote: importar 3 arquivos -> 2 lentes -> fila sequencial',
      (WidgetTester tester) async {
        final api = _BatchFakeApiClient(lenses: _twoLenses);

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: DestiladorShell(
              apiClient: api,
              stateStore: MemoryClientStateStore(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Import screen
        await tester.tap(find.text('Novo conteúdo').first);
        await tester.pumpAndSettle();

        // Enter 3 files and confirm rights once
        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          '/tmp/a1.srt\n/tmp/a2.srt\n/tmp/a3.srt',
        );
        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('import_submit_button')),
        );
        await tester.tap(find.byKey(const Key('import_submit_button')));
        await tester.pumpAndSettle();

        // Now on Screen 03 (Lenses) in batch mode
        expect(find.text('Lote: 3 fontes selecionadas'), findsOneWidget);

        await tester.tap(find.text('Técnica'));
        await tester.tap(find.text('Prática'));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('start_distill_button')),
        );
        await tester.tap(find.byKey(const Key('start_distill_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Now on Screen 04 (Processing) with sequential batch queue banner
        expect(find.byKey(const Key('batch_queue_banner')), findsOneWidget);
        expect(find.textContaining('Fila do lote: 1 de 3'), findsOneWidget);
        expect(api.polledJobIds, contains('job-batch-1'));

        // Complete job 1 and tap open result -> shell advances to job 2
        api.setJob(
          'job-batch-1',
          const JobStatus(
            jobId: 'job-batch-1',
            sourceId: 'src-batch-1',
            state: 'succeeded',
            stage: 'completed',
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.ensureVisible(find.byKey(const Key('open_result_button')));
        await tester.tap(find.byKey(const Key('open_result_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.textContaining('Fila do lote: 2 de 3'), findsOneWidget);
        expect(api.polledJobIds, contains('job-batch-2'));

        // Can also jump directly to job 3 via queue chip
        await tester.tap(find.byKey(const Key('batch_queue_job_job-batch-3')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.textContaining('Fila do lote: 3 de 3'), findsOneWidget);
        expect(api.polledJobIds, contains('job-batch-3'));
      },
    );

    test(
      'HttpDestiladorApiClient — exercita endpoints /batch contra HttpServer real',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final recordedPaths = <String>[];
        final recordedBodies = <String, String>{};

        server.listen((HttpRequest req) async {
          final bodyBytes = await req.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          final bodyText = utf8.decode(bodyBytes, allowMalformed: true);
          recordedPaths.add('${req.method} ${req.uri.path}');
          recordedBodies[req.uri.path] = bodyText;

          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/sources/preflight/batch') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'total': 2,
                'supported_count': 2,
                'unsupported_count': 0,
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'supported': true,
                    'requires_asr': false,
                    'filename': 'a.srt',
                  },
                  <String, dynamic>{
                    'index': 1,
                    'supported': true,
                    'requires_asr': false,
                    'filename': 'b.srt',
                  },
                ],
              }),
            );
          } else if (req.uri.path == '/v1/sources/upload/batch') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'total': 2,
                'created_count': 2,
                'duplicate_count': 0,
                'error_count': 0,
                'source_ids': <String>['src-1', 'src-2'],
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'status': 'created',
                    'source_id': 'src-1',
                    'title': 'a',
                    'filename': 'a.srt',
                  },
                  <String, dynamic>{
                    'index': 1,
                    'status': 'created',
                    'source_id': 'src-2',
                    'title': 'b',
                    'filename': 'b.srt',
                  },
                ],
              }),
            );
          } else if (req.uri.path == '/v1/sources/batch') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'total': 1,
                'created_count': 1,
                'duplicate_count': 0,
                'error_count': 0,
                'source_ids': <String>['src-rss-1'],
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'status': 'created',
                    'source_id': 'src-rss-1',
                    'title': 'Episódio 1',
                    'url': 'https://podcast.example.com/feed.xml',
                  },
                ],
              }),
            );
          } else if (req.uri.path == '/v1/sources/distill/batch') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'total': 2,
                'queued_count': 2,
                'error_count': 0,
                'job_ids': <String>['job-1', 'job-2'],
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'source_id': 'src-1',
                    'status': 'queued',
                    'job_id': 'job-1',
                    'state': 'queued',
                    'stage': 'queued',
                  },
                  <String, dynamic>{
                    'source_id': 'src-2',
                    'status': 'queued',
                    'job_id': 'job-2',
                    'state': 'queued',
                    'stage': 'queued',
                  },
                ],
              }),
            );
          }
          await req.response.close();
        });

        final tmpDir = await Directory.systemTemp.createTemp('destilador_batch_');
        final fileA = File('${tmpDir.path}/a.srt')
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:02,000\nOla A\n');
        final fileB = File('${tmpDir.path}/b.srt')
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:02,000\nOla B\n');

        try {
          final client = HttpDestiladorApiClient(
            baseUrl: 'http://127.0.0.1:${server.port}',
            token: 'tok-test',
          );

          final preflight = await client.preflightBatch(
            items: <Map<String, dynamic>>[
              <String, dynamic>{'kind': 'subtitle', 'filename': 'a.srt'},
              <String, dynamic>{'kind': 'subtitle', 'filename': 'b.srt'},
            ],
            permissionConfirmed: true,
          );
          expect(preflight.total, 2);
          expect(preflight.supportedCount, 2);

          final upload = await client.uploadFilesBatch(
            filePaths: <String>[fileA.path, fileB.path],
            permissionConfirmed: true,
          );
          expect(upload.createdCount, 2);
          expect(upload.sourceIds, <String>['src-1', 'src-2']);
          expect(
            recordedBodies['/v1/sources/upload/batch'],
            contains('name="files"; filename="a.srt"'),
          );
          expect(
            recordedBodies['/v1/sources/upload/batch'],
            contains('name="files"; filename="b.srt"'),
          );

          final urlBatch = await client.createUrlSourcesBatch(
            items: <Map<String, dynamic>>[
              <String, dynamic>{
                'kind': 'rss',
                'url': 'https://podcast.example.com/feed.xml',
              },
            ],
            maxEpisodes: 15,
            permissionConfirmed: true,
          );
          expect(urlBatch.createdCount, 1);
          expect(
            recordedBodies['/v1/sources/batch'],
            contains('"max_episodes":15'),
          );

          final distill = await client.startDistillBatch(
            sourceIds: <String>['src-1', 'src-2'],
            lensIds: <String>['lens-tech', 'lens-prac'],
            modelProfile: 'mock',
            objective: 'Foco técnico',
          );
          expect(distill.queuedCount, 2);
          expect(distill.jobIds, <String>['job-1', 'job-2']);

          expect(
            recordedPaths,
            <String>[
              'POST /v1/sources/preflight/batch',
              'POST /v1/sources/upload/batch',
              'POST /v1/sources/batch',
              'POST /v1/sources/distill/batch',
            ],
          );
        } finally {
          await tmpDir.delete(recursive: true);
          await server.close(force: true);
          HttpOverrides.global = previousOverrides;
        }
      },
    );
  });
}
