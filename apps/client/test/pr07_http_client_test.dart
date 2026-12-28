import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _CapturedRequest {
  _CapturedRequest({
    required this.method,
    required this.path,
    required this.queryParameters,
    required this.headers,
    required this.bodyBytes,
  });

  final String method;
  final String path;
  final Map<String, String> queryParameters;
  final HttpHeaders headers;
  final List<int> bodyBytes;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
}

class _FakeAuditApiClient implements DestiladorApiClient {
  _FakeAuditApiClient({
    this.sources = const <SourceItem>[],
    this.lenses = const <LensItem>[],
    this.job,
    this.unauthorizedUntilPaired = false,
  });

  List<SourceItem> sources;
  List<LensItem> lenses;
  JobStatus? job;
  bool unauthorizedUntilPaired;
  bool failConnection = false;

  String? lastIdempotencyKey;
  int startDistillCount = 0;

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
    if (failConnection) {
      throw const ApiException(
        0,
        'CONNECTION_ERROR',
        'Sem conexão com o motor local.',
        retryable: true,
      );
    }
    if (unauthorizedUntilPaired) {
      throw const ApiException(401, 'UNAUTHORIZED', 'Sessão não autenticada.');
    }
    return sources;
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
  }) async {
    if (!permissionConfirmed) {
      return const PreflightResult(
        supported: false,
        requiresAsr: false,
        warnings: <String>['confirm_permission'],
      );
    }
    return const PreflightResult(supported: true, requiresAsr: false);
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
  }) async {
    return const UploadResult(sourceId: 'src-imported-1', asrRequired: false);
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    return SourceItem(
      id: 'src-url-1',
      kind: kind,
      title: title,
      language: language,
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
  }) => throw UnimplementedError();

  @override
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async {
    startDistillCount += 1;
    lastIdempotencyKey = idempotencyKey;
    final created = JobStatus(
      jobId: 'job-distill-1',
      sourceId: sourceId,
      state: 'queued',
      stage: 'queued',
    );
    job = created;
    return created;
  }

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];
  @override
  Future<JobStatus> getJob(String jobId) async {
    if (job != null) return job!;
    throw const ApiException(404, 'NOT_FOUND', 'Job não encontrado.');
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async => job!;

  @override
  Future<JobStatus> retryJob(String jobId) async {
    final next = JobStatus(
      jobId: '$jobId-retry',
      sourceId: job?.sourceId ?? 'src-1',
      state: 'queued',
      stage: 'queued',
    );
    job = next;
    return next;
  }

  @override
  Future<String> exchangePairingCode(String code, String deviceName) async {
    if (code == 'CODE-OK') {
      unauthorizedUntilPaired = false;
      return 'tok-paired-123';
    }
    throw const ApiException(401, 'INVALID_CODE', 'Código inválido.');
  }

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

void main() {
  group('M8 — HttpDestiladorApiClient com HttpServer real', () {
    late HttpServer server;
    late List<_CapturedRequest> captured;
    late HttpDestiladorApiClient client;
    HttpOverrides? previousOverrides;

    setUp(() async {
      previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      captured = <_CapturedRequest>[];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      client = HttpDestiladorApiClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        token: 'secret-token-xyz',
      );
    });

    tearDown(() async {
      client.close();
      await server.close(force: true);
      HttpOverrides.global = previousOverrides;
    });

    test('envia Bearer no header (nunca na query), pagina 25 fontes via next_cursor, parseia status/insights/progress e envia filtros', () async {
      server.listen((HttpRequest req) async {
        final bytes = await req.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        captured.add(
          _CapturedRequest(
            method: req.method,
            path: req.uri.path,
            queryParameters: req.uri.queryParameters,
            headers: req.headers,
            bodyBytes: bytes,
          ),
        );

        if (req.uri.path == '/v1/sources' && req.method == 'GET') {
          final cursor = req.uri.queryParameters['cursor'];
          if (cursor == null) {
            final page1 = List<Map<String, dynamic>>.generate(20, (i) {
              return <String, dynamic>{
                'id': 'src-${i + 1}',
                'kind': 'media',
                'title': 'Fonte ${i + 1}',
                'language': 'pt',
                'duration_ms': 60000 + i * 1000,
                'status': i == 0 ? 'partial' : 'ready',
                'insights_count': i + 2,
                'progress': i == 0 ? 0.45 : 1.0,
              };
            });
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, dynamic>{
                  'items': page1,
                  'next_cursor': 'cursor-page-2',
                }),
              );
            await req.response.close();
            return;
          }
          if (cursor == 'cursor-page-2') {
            final page2 = List<Map<String, dynamic>>.generate(5, (i) {
              final num = 21 + i;
              return <String, dynamic>{
                'id': 'src-$num',
                'kind': 'subtitle',
                'title': 'Fonte $num',
                'language': 'en',
                'duration_ms': 120000,
                'status': 'processing',
                'insights_count': 0,
                'progress': 0.25,
              };
            });
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, dynamic>{
                  'items': page2,
                  'next_cursor': null,
                }),
              );
            await req.response.close();
            return;
          }
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final sources = await client.listSources(
        q: 'arquitetura',
        language: 'pt',
        status: 'partial',
        lens: 'technical',
      );

      expect(sources.length, 25);
      expect(sources.first.id, 'src-1');
      expect(sources.first.status, 'partial');
      expect(sources.first.insightsCount, 2);
      expect(sources.first.progress, closeTo(0.45, 0.0001));
      expect(sources.last.id, 'src-25');
      expect(sources.last.status, 'processing');
      expect(sources.last.progress, closeTo(0.25, 0.0001));

      expect(captured.length, 2);
      for (final req in captured) {
        expect(
          req.headers.value(HttpHeaders.authorizationHeader),
          'Bearer secret-token-xyz',
        );
        expect(req.queryParameters.containsKey('token'), isFalse);
        expect(req.queryParameters['q'], 'arquitetura');
        expect(req.queryParameters['language'], 'pt');
        expect(req.queryParameters['status'], 'partial');
        expect(req.queryParameters['lens'], 'technical');
      }
      expect(captured[0].queryParameters.containsKey('cursor'), isFalse);
      expect(captured[1].queryParameters['cursor'], 'cursor-page-2');
    });

    test('exercita preflight, uploadFile multipart, 409 existing_source_id, startDistill Idempotency-Key e exchangePairingCode', () async {
      server.listen((HttpRequest req) async {
        final bytes = await req.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        captured.add(
          _CapturedRequest(
            method: req.method,
            path: req.uri.path,
            queryParameters: req.uri.queryParameters,
            headers: req.headers,
            bodyBytes: bytes,
          ),
        );

        if (req.uri.path == '/v1/sources/preflight') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'supported': true,
                'requires_asr': false,
                'estimated_cost': 0.0,
              }),
            );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/v1/sources/upload') {
          final body = utf8.decode(bytes);
          if (body.contains('dup.srt')) {
            req.response
              ..statusCode = HttpStatus.conflict
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, dynamic>{
                  'existing_source_id': 'src-existing-99',
                  'error': <String, dynamic>{
                    'code': 'CONFLICT',
                    'message': 'Fonte duplicada.',
                  },
                }),
              );
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = HttpStatus.created
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'source_id': 'src-up-1',
                'asr_required': false,
                'segment_count': 4,
                'bytes': 12,
              }),
            );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/v1/sources/src-up-1/distill') {
          req.response
            ..statusCode = HttpStatus.accepted
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'job_id': 'job-900',
                'state': 'queued',
                'stage': 'queued',
              }),
            );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/v1/auth/pairing/exchange') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(<String, dynamic>{'token': 'paired-tok-777'}));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final pre = await client.preflight(
        kind: 'subtitle',
        filename: 'ok.srt',
        permissionConfirmed: true,
      );
      expect(pre.supported, isTrue);

      final uploaded = await client.uploadFile(
        filePath: 'ok.srt',
        title: 'OK',
        bytes: utf8.encode('1\n00:00:00,000 --> 00:00:01,000\nOi\n'),
        filename: 'ok.srt',
      );
      expect(uploaded.sourceId, 'src-up-1');
      expect(
        captured.last.headers.contentType?.mimeType,
        'multipart/form-data',
      );
      expect(captured.last.bodyText, contains('name="permission_confirmed"'));

      await expectLater(
        () => client.uploadFile(
          filePath: 'dup.srt',
          title: 'Dup',
          bytes: utf8.encode('dup'),
          filename: 'dup.srt',
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isConflict, 'isConflict', isTrue)
              .having(
                (e) => e.existingSourceId,
                'existingSourceId',
                'src-existing-99',
              ),
        ),
      );

      final job = await client.startDistill(
        sourceId: 'src-up-1',
        lensIds: const <String>['lens-tech'],
        idempotencyKey: 'idem-key-123',
      );
      expect(job.jobId, 'job-900');
      expect(captured.last.headers.value('Idempotency-Key'), 'idem-key-123');

      final exchanged = await client.exchangePairingCode('PAIR-1', 'Pixel');
      expect(exchanged, 'paired-tok-777');
      expect(client.token, 'paired-tok-777');
    });
  });

  group('C1 — FileClientStateStore e pareamento 401', () {
    test(
      'loadToken lê DESTILADOR_BOOTSTRAP_TOKEN e fallback bootstrap.token',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'destilador_store_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final stateFile = File(
          '${tempDir.path}${Platform.pathSeparator}state.json',
        );
        final bootstrapFile = File(
          '${tempDir.path}${Platform.pathSeparator}bootstrap.token',
        );
        await bootstrapFile.writeAsString('file-bootstrap-tok\n');

        final storeFromEnv = FileClientStateStore(
          file: stateFile,
          bootstrapTokenFile: bootstrapFile,
          environment: const <String, String>{
            'DESTILADOR_BOOTSTRAP_TOKEN': 'env-bootstrap-tok',
          },
        );
        expect(await storeFromEnv.loadToken(), 'env-bootstrap-tok');

        final storeFromFile = FileClientStateStore(
          file: stateFile,
          bootstrapTokenFile: bootstrapFile,
          environment: const <String, String>{},
        );
        expect(await storeFromFile.loadToken(), 'file-bootstrap-tok');
      },
    );

    testWidgets(
      '401 na Biblioteca exibe Conectar / Parear, salva token e recarrega',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final api = _FakeAuditApiClient(
          unauthorizedUntilPaired: true,
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-after-pair',
              kind: 'media',
              title: 'Fonte Após Pareamento',
              language: 'pt',
            ),
          ],
        );
        final store = MemoryClientStateStore();

        await tester.pumpWidget(
          DestiladorApp(apiClient: api, stateStore: store),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('library_pair_button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('library_pair_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('connect_pair_dialog')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('pair_credential_field')),
          'CODE-OK',
        );
        await tester.tap(find.byKey(const Key('pair_submit_button')));
        await tester.pumpAndSettle();

        expect(await store.loadToken(), 'tok-paired-123');
        expect(find.text('Fonte Após Pareamento'), findsOneWidget);
      },
    );
  });

  group('Regressões H4, H5, M1, M2, M3, M6, M7 e L2', () {
    testWidgets(
      'H4 + M7 — Importar abre LensesScreen com botão voltar e PopScope volta à Biblioteca',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final api = _FakeAuditApiClient(
          lenses: const <LensItem>[
            LensItem(
              id: 'l1',
              key: 'technical',
              title: 'Técnica',
              description: 'Desc',
              prompt: 'Prompt',
            ),
          ],
        );

        await tester.pumpWidget(
          DestiladorApp(apiClient: api, stateStore: MemoryClientStateStore()),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library_new_content_button')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          'aula.srt',
        );
        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('import_submit_button')));
        await tester.pumpAndSettle();

        // M7: abre LensesScreen diretamente
        expect(find.text('Lentes'), findsOneWidget);
        final backFinder = find.byKey(const Key('lenses_back_button'));
        expect(backFinder, findsOneWidget);
        expect(tester.getSize(backFinder).height, greaterThanOrEqualTo(48));

        // PopScope: back do sistema fecha o painel e volta à Biblioteca
        final popResult = await Navigator.maybePop(
          tester.element(find.text('Lentes')),
        );
        await tester.pumpAndSettle();
        // Em Android PopScope intercepta pop via dispatcher; testamos também via botão voltar.
        if (!popResult) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const Key('library_new_content_button')),
          findsOneWidget,
        );
        expect(find.text('Lentes'), findsNothing);
      },
    );

    testWidgets('H5 — Ler transcrição parcial preserva activeJobId', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = _FakeAuditApiClient(
        job: const JobStatus(
          jobId: 'job-partial-keep',
          sourceId: 'src-1',
          state: 'partial',
          stage: 'partial',
          workDone: 1,
          workTotal: 2,
          canRetry: true,
        ),
      );
      final store = MemoryClientStateStore(activeJobId: 'job-partial-keep');

      await tester.pumpWidget(DestiladorApp(apiClient: api, stateStore: store));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.ensureVisible(
        find.byKey(const Key('open_transcript_button')),
      );
      await tester.tap(find.byKey(const Key('open_transcript_button')));
      await tester.pumpAndSettle();

      expect(await store.loadActiveJobId(), 'job-partial-keep');
      expect(find.byType(TranscriptScreen), findsOneWidget);
    });

    testWidgets(
      'M1 — stage partial exibe etapas anteriores como Concluída e extração como Parcial',
      (tester) async {
        final api = _FakeAuditApiClient(
          job: const JobStatus(
            jobId: 'job-m1',
            sourceId: 'src-1',
            state: 'partial',
            stage: 'partial',
            workDone: 1,
            workTotal: 2,
            canRetry: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: ProcessingScreen(
              api: api,
              stateStore: MemoryClientStateStore(activeJobId: 'job-m1'),
              jobId: 'job-m1',
              pollInterval: const Duration(hours: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.descendant(
            of: find.byKey(const Key('stage_row_queued')),
            matching: find.text('Concluída'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('stage_row_transcribing')),
            matching: find.text('Concluída'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('stage_row_extracting')),
            matching: find.text('Parcial'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'M2 + M6 — oculta banner de job terminal e não exibe biblioteca vazia com erro de conexão',
      (tester) async {
        final api = _FakeAuditApiClient(
          job: const JobStatus(
            jobId: 'job-canceled',
            sourceId: 'src-1',
            state: 'canceled',
            stage: 'extracting',
          ),
        )..failConnection = true;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: Scaffold(
              body: LibraryScreen(
                apiClient: api,
                activeJobId: 'job-canceled',
                onOpenActiveJob: (_) {},
                onNewContent: () {},
                onOpenSource: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('library_connection_banner')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('library_empty_state')), findsNothing);
        expect(
          find.text('Processamento em andamento (job-canceled)'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'M3 — traduz confirm_permission e limpa bloqueio ao marcar checkbox',
      (tester) async {
        final api = _FakeAuditApiClient();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: Scaffold(
              body: ImportScreen(apiClient: api, onImported: (_, _) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          'aula.srt',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('import_preflight_button')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining(
            'Confirme que você tem direito de processar esta fonte.',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('import_submit_button')),
              )
              .onPressed,
          isNull,
        );

        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pump();

        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('import_submit_button')),
              )
              .onPressed,
          isNotNull,
        );
      },
    );

    testWidgets(
      'L2 — LensesScreen envia Idempotency-Key estável no startDistill',
      (tester) async {
        final api = _FakeAuditApiClient(
          lenses: const <LensItem>[
            LensItem(
              id: 'l1',
              key: 'technical',
              title: 'Técnica',
              description: 'Desc',
              prompt: 'Prompt',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: LensesScreen(
              api: api,
              stateStore: MemoryClientStateStore(),
              sourceId: 'src-l2',
              onJobStarted: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('lens_item_l1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('start_distill_button')));
        await tester.pumpAndSettle();

        expect(api.startDistillCount, 1);
        expect(api.lastIdempotencyKey, startsWith('distill-src-l2-technical-'));
      },
    );

    testWidgets(
      'r3 — Shell mantém tela de processamento em failed/canceled/succeeded e permite retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // 1) failed mantém erro + retry e retry abre novo job
        final apiFailed = _FakeAuditApiClient(
          job: const JobStatus(
            jobId: 'job-fail-1',
            sourceId: 'src-1',
            state: 'failed',
            stage: 'extracting',
            errorCode: 'LLM_UNAVAILABLE',
            canRetry: true,
          ),
        );
        final storeFailed = MemoryClientStateStore();
        await storeFailed.saveActiveJobId('job-fail-1');
        await tester.pumpWidget(
          DestiladorApp(apiClient: apiFailed, stateStore: storeFailed),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('retry_job_button')), findsOneWidget);
        expect(find.textContaining('Processamento em andamento'), findsNothing);

        await tester.tap(find.byKey(const Key('retry_job_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(await storeFailed.loadActiveJobId(), 'job-fail-1-retry');
        expect(find.text('Nenhum job ativo no momento.'), findsNothing);

        // 2) canceled mantém retry e remove aviso da Biblioteca
        final apiCanceled = _FakeAuditApiClient(
          job: const JobStatus(
            jobId: 'job-can-1',
            sourceId: 'src-1',
            state: 'canceled',
            stage: 'extracting',
            canRetry: true,
          ),
        );
        final storeCanceled = MemoryClientStateStore();
        await storeCanceled.saveActiveJobId('job-can-1');
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey('app-canceled'),
            apiClient: apiCanceled,
            stateStore: storeCanceled,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('retry_job_button')), findsOneWidget);
        expect(find.textContaining('Processamento em andamento'), findsNothing);

        // 3) succeeded mantém botão Ver resultado
        final apiOk = _FakeAuditApiClient(
          job: const JobStatus(
            jobId: 'job-ok-1',
            sourceId: 'src-1',
            state: 'succeeded',
            stage: 'indexing',
          ),
        );
        final storeOk = MemoryClientStateStore();
        await storeOk.saveActiveJobId('job-ok-1');
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey('app-ok'),
            apiClient: apiOk,
            stateStore: storeOk,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('open_result_button')), findsOneWidget);
        expect(find.textContaining('Processamento em andamento'), findsNothing);
      },
    );
  });
}
