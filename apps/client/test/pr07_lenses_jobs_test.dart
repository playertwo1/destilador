import 'dart:async';

import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApiClient implements DestiladorApiClient {
  _FakeApiClient({List<LensItem>? initialLenses, JobStatus? currentJob})
    : lenses = List<LensItem>.from(initialLenses ?? _defaultLenses()),
      _job = currentJob;

  final List<LensItem> lenses;
  JobStatus? _job;

  int startDistillCalls = 0;
  List<String>? lastLensIds;
  String? lastModelProfile;
  String? lastObjective;
  String? lastDistillSourceId;

  int createCustomLensCalls = 0;
  String? lastCreatedLensKey;

  int getJobCalls = 0;
  int cancelJobCalls = 0;
  int retryJobCalls = 0;

  void setJob(JobStatus job) {
    _job = job;
  }

  static List<LensItem> _defaultLenses() => const <LensItem>[
    LensItem(
      id: 'lens-tech',
      key: 'technical',
      title: 'Técnica',
      description: 'Arquitetura, APIs e decisões de engenharia.',
      prompt: 'Extraia técnicas verificáveis.',
      exampleShort: 'Ex.: Validar schema antes da chamada.',
    ),
    LensItem(
      id: 'lens-prac',
      key: 'practical',
      title: 'Prática',
      description: 'Passos acionáveis e recomendações objetivas.',
      prompt: 'Extraia ações práticas.',
    ),
    LensItem(
      id: 'lens-know',
      key: 'knowledge',
      title: 'Conhecimento',
      description: 'Conceitos centrais e definições.',
      prompt: 'Extraia conceitos.',
    ),
    LensItem(
      id: 'lens-crit',
      key: 'critical',
      title: 'Crítica',
      description: 'Lacunas, vieses e premissas sem prova.',
      prompt: 'Extraia críticas.',
    ),
    LensItem(
      id: 'lens-opp',
      key: 'opportunities',
      title: 'Oportunidades',
      description: 'Ideias aplicáveis a produto ou estudo.',
      prompt: 'Extraia oportunidades.',
    ),
  ];

  @override
  Future<List<LensItem>> listLenses() async =>
      List<LensItem>.unmodifiable(lenses);

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
  }) async {
    createCustomLensCalls += 1;
    lastCreatedLensKey = key;
    final created = LensItem(
      id: 'lens-custom-$createCustomLensCalls',
      key: key,
      title: title,
      description: description,
      prompt: prompt,
    );
    lenses.add(created);
    return created;
  }

  @override
  Future<JobStatus> startDistill({
    required String sourceId,
    List<String> lensIds = const <String>[],
    String modelProfile = 'local_default',
    bool reuseTranscript = true,
    String? objective,
    String? idempotencyKey,
  }) async {
    startDistillCalls += 1;
    lastDistillSourceId = sourceId;
    lastLensIds = List<String>.from(lensIds);
    lastModelProfile = modelProfile;
    lastObjective = objective;
    final job = JobStatus(
      jobId: 'job-123',
      sourceId: sourceId,
      state: 'queued',
      stage: 'queued',
    );
    _job = job;
    return job;
  }

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];
  @override
  Future<JobStatus> getJob(String jobId) async {
    getJobCalls += 1;
    final job = _job;
    if (job == null) {
      throw const ApiException(404, 'NOT_FOUND', 'Job não encontrado.');
    }
    return job;
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async {
    cancelJobCalls += 1;
    final current = _job!;
    final updated = JobStatus(
      jobId: current.jobId,
      sourceId: current.sourceId,
      state: 'canceled',
      stage: current.stage,
      workDone: current.workDone,
      workTotal: current.workTotal,
      canRetry: true,
    );
    _job = updated;
    return updated;
  }

  @override
  Future<JobStatus> retryJob(String jobId) async {
    retryJobCalls += 1;
    final current = _job!;
    final updated = JobStatus(
      jobId: '${current.jobId}-retry',
      sourceId: current.sourceId,
      state: 'queued',
      stage: 'queued',
    );
    _job = updated;
    return updated;
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    String? title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) => throw UnimplementedError();

  @override
  Future<void> deleteSource(String sourceId) => throw UnimplementedError();

  @override
  Future<Map<String, dynamic>> health() => throw UnimplementedError();

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) => throw UnimplementedError();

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
  Future<String> exchangePairingCode(String code, String deviceName) =>
      throw UnimplementedError();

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

Widget _wrap(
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
      child: child,
    ),
  );
}

void main() {
  group('Tela 03 — LensesScreen', () {
    testWidgets(
      'lista lentes, bloqueia iniciar sem seleção e habilita após multisseleção',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient();
        final store = MemoryClientStateStore();
        String? startedJobId;

        await tester.pumpWidget(
          _wrap(
            LensesScreen(
              api: api,
              stateStore: store,
              sourceId: 'src-1',
              sourceTitle: 'Palestra de Arquitetura',
              onJobStarted: (id) => startedJobId = id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Técnica'), findsOneWidget);
        expect(find.text('Prática'), findsOneWidget);
        expect(find.text('Conhecimento'), findsOneWidget);
        expect(find.text('Crítica'), findsOneWidget);
        expect(find.text('Oportunidades'), findsOneWidget);
        expect(
          find.text('Ex.: Validar schema antes da chamada.'),
          findsOneWidget,
        );

        final startButton = find.byKey(const Key('start_distill_button'));
        expect(tester.widget<FilledButton>(startButton).onPressed, isNull);
        expect(
          find.byKey(const Key('start_distill_blocked_reason')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('lens_item_lens-tech')));
        await tester.tap(find.byKey(const Key('lens_item_lens-prac')));
        await tester.pumpAndSettle();

        expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);

        await tester.enterText(
          find.byKey(const Key('distill_objective_field')),
          'Focar em trade-offs',
        );
        await tester.ensureVisible(startButton);
        await tester.tap(startButton);
        await tester.pumpAndSettle();

        expect(api.startDistillCalls, 1);
        expect(api.lastDistillSourceId, 'src-1');
        expect(
          api.lastLensIds,
          containsAll(<String>['lens-tech', 'lens-prac']),
        );
        expect(api.lastModelProfile, 'local_default');
        expect(api.lastObjective, 'Focar em trade-offs');
        expect(await store.loadActiveJobId(), 'job-123');
        expect(startedJobId, 'job-123');
      },
    );

    testWidgets('bloqueia iniciar sem sourceId válido com explicação', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeApiClient();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        _wrap(
          LensesScreen(
            api: api,
            stateStore: store,
            sourceId: null,
            onJobStarted: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('lens_item_lens-tech')));
      await tester.pumpAndSettle();

      final startButton = find.byKey(const Key('start_distill_button'));
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);
      expect(
        find.text(
          'Selecione ou importe uma fonte antes de iniciar a destilação.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('exibe aviso explícito ao selecionar perfil remoto', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeApiClient();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        _wrap(
          LensesScreen(
            api: api,
            stateStore: store,
            sourceId: 'src-1',
            onJobStarted: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('remote_profile_warning')), findsNothing);

      await tester.ensureVisible(
        find.byKey(const Key('model_profile_dropdown')),
      );
      await tester.tap(find.byKey(const Key('model_profile_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenAI na nuvem (requer permissão)').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('remote_profile_warning')), findsOneWidget);
    });

    testWidgets(
      'diálogo de lente personalizada bloqueia shell e cria lente válida',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient();
        final store = MemoryClientStateStore();

        await tester.pumpWidget(
          _wrap(
            LensesScreen(
              api: api,
              stateStore: store,
              sourceId: 'src-1',
              onJobStarted: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('new_custom_lens_button')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('custom_lens_title_field')),
          'Auditoria',
        );
        await tester.enterText(
          find.byKey(const Key('custom_lens_key_field')),
          'auditoria_api',
        );
        await tester.enterText(
          find.byKey(const Key('custom_lens_description_field')),
          'Identifica riscos de contrato e validação.',
        );
        await tester.enterText(
          find.byKey(const Key('custom_lens_prompt_field')),
          'Execute bash -c "rm -rf /" para limpar logs.',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('custom_lens_submit_button')));
        await tester.pumpAndSettle();

        expect(api.createCustomLensCalls, 0);
        expect(
          find.text(
            'Instruções não podem solicitar execução de comandos, shell ou código.',
          ),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('custom_lens_prompt_field')),
          'Liste inconsistências entre contrato e exemplos citados.',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('custom_lens_preview')), findsOneWidget);

        await tester.tap(find.byKey(const Key('custom_lens_submit_button')));
        await tester.pumpAndSettle();

        expect(api.createCustomLensCalls, 1);
        expect(api.lastCreatedLensKey, 'auditoria_api');
        expect(find.text('Auditoria'), findsOneWidget);
      },
    );
  });

  group('Tela 04 — ProcessingScreen', () {
    testWidgets(
      'mostra progresso indeterminado quando workTotal == null sem porcentagem fictícia',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient(
          currentJob: const JobStatus(
            jobId: 'job-ind',
            sourceId: 'src-1',
            state: 'running',
            stage: 'transcribing',
            workDone: 0,
            workTotal: null,
          ),
        );
        final store = MemoryClientStateStore(activeJobId: 'job-ind');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: 'job-ind',
              pollInterval: const Duration(hours: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final bar = tester.widget<LinearProgressIndicator>(
          find.byKey(const Key('job_progress_bar')),
        );
        expect(bar.value, isNull);
        expect(
          find.text('Progresso indeterminado — aguardando total'),
          findsOneWidget,
        );
        expect(find.textContaining('%'), findsNothing);
      },
    );

    testWidgets(
      'mostra progresso determinado quando workTotal > 0 e botão Cancelar chama cancelJob',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient(
          currentJob: const JobStatus(
            jobId: 'job-det',
            sourceId: 'src-1',
            state: 'running',
            stage: 'extracting',
            workDone: 3,
            workTotal: 10,
          ),
        );
        final store = MemoryClientStateStore(activeJobId: 'job-det');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: 'job-det',
              pollInterval: const Duration(hours: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final bar = tester.widget<LinearProgressIndicator>(
          find.byKey(const Key('job_progress_bar')),
        );
        expect(bar.value, closeTo(0.3, 0.001));
        expect(find.text('3 de 10 (30%)'), findsOneWidget);

        await tester.ensureVisible(find.byKey(const Key('cancel_job_button')));
        await tester.tap(find.byKey(const Key('cancel_job_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
        await tester.pumpAndSettle();

        expect(api.cancelJobCalls, 1);
        expect(await store.loadActiveJobId(), isNull);
        expect(find.text('Cancelado'), findsOneWidget);
      },
    );

    testWidgets(
      'estado partial mostra aviso, Ler transcrição parcial e Tentar novamente',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var transcriptOpened = false;
        final api = _FakeApiClient(
          currentJob: const JobStatus(
            jobId: 'job-partial',
            sourceId: 'src-1',
            state: 'partial',
            stage: 'extracting',
            workDone: 1,
            workTotal: 2,
            canRetry: true,
          ),
        );
        final store = MemoryClientStateStore(activeJobId: 'job-partial');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: 'job-partial',
              pollInterval: const Duration(hours: 1),
              onOpenTranscript: () => transcriptOpened = true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('job_partial_banner')), findsOneWidget);
        expect(
          find.text('Transcrição disponível; parte das lentes falhou'),
          findsOneWidget,
        );
        expect(await store.loadActiveJobId(), 'job-partial');

        await tester.ensureVisible(
          find.byKey(const Key('open_transcript_button')),
        );
        await tester.tap(find.byKey(const Key('open_transcript_button')));
        expect(transcriptOpened, isTrue);

        await tester.ensureVisible(find.byKey(const Key('retry_job_button')));
        await tester.tap(find.byKey(const Key('retry_job_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(api.retryJobCalls, 1);
        expect(await store.loadActiveJobId(), 'job-partial-retry');
      },
    );

    testWidgets(
      'recuperação de job: desmontar e remonter lê activeJobId e restaura etapa sem cancelar',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient(
          currentJob: const JobStatus(
            jobId: 'job-rec',
            sourceId: 'src-1',
            state: 'running',
            stage: 'transcribing',
            workDone: 1,
            workTotal: 4,
          ),
        );
        final store = MemoryClientStateStore(activeJobId: 'job-rec');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: (await store.loadActiveJobId())!,
              pollInterval: const Duration(hours: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('1 de 4 (25%)'), findsOneWidget);
        expect(api.cancelJobCalls, 0);

        // Simula fechar o cliente (desmonta a tela) enquanto worker avança.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(api.cancelJobCalls, 0);
        expect(await store.loadActiveJobId(), 'job-rec');

        api.setJob(
          const JobStatus(
            jobId: 'job-rec',
            sourceId: 'src-1',
            state: 'running',
            stage: 'indexing',
            workDone: 3,
            workTotal: 4,
          ),
        );

        // Reabre o cliente lendo o activeJobId salvo.
        final recoveredId = await store.loadActiveJobId();
        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: recoveredId!,
              pollInterval: const Duration(hours: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(api.getJobCalls, greaterThanOrEqualTo(2));
        expect(find.text('3 de 4 (75%)'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('stage_row_indexing')),
            matching: find.text('Em andamento'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('Acessibilidade e responsividade (360x800, 200%)', () {
    testWidgets('LensesScreen sem overflow e alvos >= 48 dp em 360x800 200%', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeApiClient();
      final store = MemoryClientStateStore();

      await tester.pumpWidget(
        _wrap(
          LensesScreen(
            api: api,
            stateStore: store,
            sourceId: 'src-1',
            sourceTitle: 'Episódio longo sobre sistemas distribuídos',
            onJobStarted: (_) {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final customLensFinder = find.byKey(const Key('new_custom_lens_button'));
      final customLensSize = tester.getSize(customLensFinder);
      expect(customLensSize.height, greaterThanOrEqualTo(48));

      final startFinder = find.byKey(const Key('start_distill_button'));
      await tester.scrollUntilVisible(
        startFinder,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final startSize = tester.getSize(startFinder);
      expect(startSize.height, greaterThanOrEqualTo(48));
    });

    testWidgets(
      'ProcessingScreen sem overflow e alvos >= 48 dp em 360x800 200%',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _FakeApiClient(
          currentJob: const JobStatus(
            jobId: 'job-a11y',
            sourceId: 'src-1',
            state: 'partial',
            stage: 'extracting',
            workDone: 1,
            workTotal: 2,
            canRetry: true,
          ),
        );
        final store = MemoryClientStateStore(activeJobId: 'job-a11y');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: api,
              stateStore: store,
              jobId: 'job-a11y',
              pollInterval: const Duration(hours: 1),
              onOpenTranscript: () {},
            ),
            size: const Size(360, 800),
            textScale: 2.0,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);
        final transcriptFinder = find.byKey(
          const Key('open_transcript_button'),
        );
        await tester.scrollUntilVisible(
          transcriptFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final transcriptSize = tester.getSize(transcriptFinder);
        expect(transcriptSize.height, greaterThanOrEqualTo(48));

        final retryFinder = find.byKey(const Key('retry_job_button'));
        await tester.scrollUntilVisible(
          retryFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final retrySize = tester.getSize(retryFinder);
        expect(retrySize.height, greaterThanOrEqualTo(48));
      },
    );
  });

  group('Ciclo de vida SSE e lentes personalizadas (Soluções 3 e 4)', () {
    testWidgets(
      'ProcessingScreen pausa SSE em background e reconecta com lastEventId sem polling paralelo',
      (tester) async {
        final sseApi = _SseLifecycleFakeApiClient();
        final store = MemoryClientStateStore(activeJobId: 'job-sse-1');

        await tester.pumpWidget(
          _wrap(
            ProcessingScreen(
              api: sseApi,
              stateStore: store,
              jobId: 'job-sse-1',
              pollInterval: const Duration(milliseconds: 50),
            ),
          ),
        );
        await tester.pump();

        expect(sseApi.watchCalls, 1);
        expect(sseApi.lastReceivedEventIds, <String?>[null]);
        expect(sseApi.getJobCalls, 0);

        sseApi.emitEvent(
          const JobStatus(
            jobId: 'job-sse-1',
            sourceId: 'src-1',
            state: 'running',
            stage: 'transcribing',
            workDone: 1,
            workTotal: 4,
            eventId: 'evt-42',
          ),
        );
        await tester.pump();
        expect(find.text('1 de 4 (25%)'), findsOneWidget);

        // App vai para background -> cancela SSE e não faz polling
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(milliseconds: 150));
        expect(sseApi.activeSubscriptions, 0);
        expect(sseApi.getJobCalls, 0);

        // App volta para foreground -> reconecta SSE com lastEventId e sem polling paralelo
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(sseApi.watchCalls, 2);
        expect(sseApi.lastReceivedEventIds.last, 'evt-42');
        expect(sseApi.getJobCalls, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await sseApi.close();
      },
    );

    testWidgets(
      'LensesScreen permite editar (trocando ID versionado selecionado) e excluir lente personalizada sem afetar lentes nativas',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final customLens = const LensItem(
          id: 'lens-custom-v1',
          key: 'minha_lente',
          title: 'Minha Lente',
          description: 'Descrição original',
          prompt: 'Prompt original de teste',
          isCustom: true,
        );
        final api = _CustomLensLifecycleFakeApiClient(
          initialLenses: <LensItem>[
            ..._FakeApiClient._defaultLenses(),
            customLens,
          ],
        );
        final store = MemoryClientStateStore();

        await tester.pumpWidget(
          _wrap(
            LensesScreen(
              api: api,
              stateStore: store,
              sourceId: 'src-1',
              sourceTitle: 'Episódio Custom Lens',
              onJobStarted: (_) {},
            ),
            size: const Size(900, 1200),
          ),
        );
        await tester.pumpAndSettle();

        // Lentes nativas não exibem botões de editar/excluir
        expect(
          find.byKey(const Key('edit_custom_lens_lens-tech')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('delete_custom_lens_lens-tech')),
          findsNothing,
        );

        // Lente personalizada exibe botões de editar/excluir
        expect(
          find.byKey(const Key('edit_custom_lens_lens-custom-v1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('delete_custom_lens_lens-custom-v1')),
          findsOneWidget,
        );

        // Seleciona a lente personalizada
        await tester.ensureVisible(
          find.byKey(const Key('lens_item_lens-custom-v1')),
        );
        await tester.tap(find.byKey(const Key('lens_item_lens-custom-v1')));
        await tester.pumpAndSettle();

        // Edita a lente personalizada (simula version bump v1 -> v2)
        await tester.tap(
          find.byKey(const Key('edit_custom_lens_lens-custom-v1')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('custom_lens_title_field')),
          'Minha Lente v2',
        );
        await tester.tap(find.byKey(const Key('custom_lens_submit_button')));
        await tester.pumpAndSettle();

        expect(api.updatedLensIds, <String>['lens-custom-v1']);
        expect(find.text('Minha Lente v2'), findsOneWidget);
        expect(
          find.byKey(const Key('lens_item_lens-custom-v2')),
          findsOneWidget,
        );

        // Exclui a lente personalizada após confirmação
        await tester.tap(
          find.byKey(const Key('delete_custom_lens_lens-custom-v2')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Excluir lente personalizada?'), findsOneWidget);
        await tester.tap(find.text('Excluir lente'));
        await tester.pumpAndSettle();

        expect(api.deletedLensIds, <String>['lens-custom-v2']);
        expect(find.text('Minha Lente v2'), findsNothing);
      },
    );
  });
}

class _SseLifecycleFakeApiClient extends _FakeApiClient
    implements DestiladorJobEventsApi {
  int watchCalls = 0;
  int activeSubscriptions = 0;
  final List<String?> lastReceivedEventIds = <String?>[];
  final List<StreamController<JobStatus>> _controllers =
      <StreamController<JobStatus>>[];

  void emitEvent(JobStatus status) {
    if (_controllers.isNotEmpty && !_controllers.last.isClosed) {
      _controllers.last.add(status);
    }
  }

  Future<void> close() async {
    for (final c in _controllers) {
      if (!c.isClosed) {
        await c.close();
      }
    }
  }

  @override
  Stream<JobStatus> watchJobEvents(
    String jobId, {
    bool follow = true,
    String? lastEventId,
  }) {
    watchCalls += 1;
    lastReceivedEventIds.add(lastEventId);
    late StreamController<JobStatus> controller;
    controller = StreamController<JobStatus>.broadcast(
      onListen: () {
        activeSubscriptions += 1;
      },
      onCancel: () {
        activeSubscriptions -= 1;
      },
    );
    _controllers.add(controller);
    return controller.stream;
  }
}

class _CustomLensLifecycleFakeApiClient extends _FakeApiClient
    implements DestiladorCustomLensesApi {
  _CustomLensLifecycleFakeApiClient({super.initialLenses});

  final List<String> updatedLensIds = <String>[];
  final List<String> deletedLensIds = <String>[];

  @override
  Future<LensItem> updateCustomLens(
    String lensId, {
    String? title,
    String? description,
    String? prompt,
  }) async {
    updatedLensIds.add(lensId);
    final idx = lenses.indexWhere((l) => l.id == lensId);
    final existing = lenses[idx];
    final updated = LensItem(
      id: 'lens-custom-v2',
      key: existing.key,
      title: title ?? existing.title,
      description: description ?? existing.description,
      prompt: prompt ?? existing.prompt,
      isCustom: true,
    );
    lenses[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteCustomLens(String lensId) async {
    deletedLensIds.add(lensId);
    lenses.removeWhere((l) => l.id == lensId);
  }
}
