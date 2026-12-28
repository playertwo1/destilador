import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeDestiladorApiClient implements DestiladorApiClient {
  FakeDestiladorApiClient({
    this.sources = const <SourceItem>[],
    this.lenses = const <LensItem>[],
    this.failConnection = false,
    this.preflightResponse,
    this.uploadError,
    this.uploadResult,
  });

  List<SourceItem> sources;
  List<LensItem> lenses;
  bool failConnection;
  PreflightResult? preflightResponse;
  ApiException? uploadError;
  UploadResult? uploadResult;

  String? lastQuery;
  String? lastLanguage;
  String? lastStatus;
  String? lastLens;
  final List<String> deletedIds = <String>[];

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
    lastQuery = q;
    lastLanguage = language;
    lastStatus = status;
    lastLens = lens;
    if (failConnection) {
      throw const ApiException(
        0,
        'CONNECTION_ERROR',
        'Motor local indisponível.',
        retryable: true,
      );
    }
    return sources
        .where((s) {
          if (q != null &&
              q.isNotEmpty &&
              !s.title.toLowerCase().contains(q.toLowerCase())) {
            return false;
          }
          if (language != null &&
              language.isNotEmpty &&
              s.language != language) {
            return false;
          }
          if (status != null && status.isNotEmpty && s.status != status) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  Future<void> deleteSource(String sourceId) async {
    deletedIds.add(sourceId);
    sources = sources.where((s) => s.id != sourceId).toList(growable: false);
  }

  @override
  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  }) async {
    return preflightResponse ??
        const PreflightResult(
          supported: true,
          requiresAsr: false,
          estimatedCost: 0.02,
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
  }) async {
    if (uploadError != null) throw uploadError!;
    return uploadResult ??
        const UploadResult(
          sourceId: 'src-new-1',
          asrRequired: false,
          transcriptId: 'tr-1',
          segmentCount: 12,
          bytes: 4096,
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
  }) async {
    if (uploadError != null) throw uploadError!;
    return SourceItem(
      id: 'src-url-1',
      kind: kind,
      title: title,
      language: language,
      canonicalUrl: url,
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

Widget _wrapTestApp(Widget child, {double textScale = 1.0}) {
  return MaterialApp(
    theme: buildDestiladorTheme(),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('Models', () {
    test('formatDurationMs formats MM:SS and H:MM:SS', () {
      expect(formatDurationMs(62000), '01:02');
      expect(formatDurationMs(3433000), '57:13');
      expect(formatDurationMs(3661000), '1:01:01');
      expect(formatDurationMs(null), '—');
    });

    test('JobStatus isTerminal recognizes terminal states', () {
      expect(
        const JobStatus(
          jobId: 'j1',
          sourceId: 's1',
          state: 'running',
          stage: 'extracting',
        ).isTerminal,
        isFalse,
      );
      expect(
        const JobStatus(
          jobId: 'j2',
          sourceId: 's1',
          state: 'partial',
          stage: 'done',
        ).isTerminal,
        isTrue,
      );
    });
  });

  group('Tela 01 — Biblioteca', () {
    testWidgets('estado vazio convida a importar com CTA Novo conteúdo', (
      tester,
    ) async {
      var newContentTapped = false;
      final api = FakeDestiladorApiClient();

      await tester.pumpWidget(
        _wrapTestApp(
          LibraryScreen(
            apiClient: api,
            onNewContent: () => newContentTapped = true,
            onOpenSource: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_empty_state')), findsOneWidget);
      await tester.tap(find.byKey(const Key('library_new_content_button')));
      expect(newContentTapped, isTrue);
    });

    testWidgets(
      'exibe fixtures reais, aplica filtros e exclui com confirmação',
      (tester) async {
        final api = FakeDestiladorApiClient(
          sources: const [
            SourceItem(
              id: 'src-1',
              kind: 'media',
              title: 'Aula 01 — Arquitetura Local-First',
              language: 'pt',
              durationMs: 3433000,
              status: 'ready',
              insightsCount: 7,
            ),
            SourceItem(
              id: 'src-2',
              kind: 'subtitle',
              title: 'Podcast EN — Evidence Systems',
              language: 'en',
              durationMs: 62000,
              status: 'partial',
              insightsCount: 3,
            ),
          ],
          lenses: const [
            LensItem(
              id: 'lens-1',
              key: 'decisions',
              title: 'Decisões',
              description: 'Decisões tomadas',
              prompt: 'Extraia decisões',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapTestApp(
            LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Aula 01 — Arquitetura Local-First'), findsOneWidget);
        expect(find.text('57:13'), findsOneWidget);
        expect(find.text('7 insights'), findsOneWidget);
        expect(find.text('01:02'), findsOneWidget);

        // Filtrar por idioma pt
        await tester.tap(find.byKey(const Key('library_filter_language')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Português (pt)'));
        await tester.pumpAndSettle();
        expect(api.lastLanguage, 'pt');
        expect(find.text('Podcast EN — Evidence Systems'), findsNothing);

        // Excluir com diálogo de confirmação explicando o alcance
        await tester.tap(find.byKey(const Key('source_menu_src-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Excluir'));
        await tester.pumpAndSettle();

        expect(find.text('Excluir fonte da biblioteca?'), findsOneWidget);
        expect(find.textContaining('blobs compartilhados'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Excluir'));
        await tester.pumpAndSettle();
        expect(api.deletedIds, ['src-1']);
        expect(find.text('Aula 01 — Arquitetura Local-First'), findsNothing);
      },
    );

    testWidgets('aviso persistente de desconexão e tentar novamente', (
      tester,
    ) async {
      final api = FakeDestiladorApiClient(
        failConnection: true,
        sources: const [
          SourceItem(
            id: 'src-ok',
            kind: 'media',
            title: 'Fonte Recuperada',
            language: 'pt',
            durationMs: 120000,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          LibraryScreen(
            apiClient: api,
            onNewContent: () {},
            onOpenSource: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('library_connection_banner')),
        findsOneWidget,
      );
      expect(find.text('Tentar novamente'), findsOneWidget);

      api.failConnection = false;
      await tester.tap(find.byKey(const Key('library_retry_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_connection_banner')), findsNothing);
      expect(find.text('Fonte Recuperada'), findsOneWidget);
    });
  });

  group('Tela 02 — Importar', () {
    testWidgets(
      'botão Importar desabilitado sem confirmação de direito de uso',
      (tester) async {
        final api = FakeDestiladorApiClient();
        String? importedId;

        await tester.pumpWidget(
          _wrapTestApp(
            ImportScreen(
              apiClient: api,
              onImported: (id, _) => importedId = id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('import_file_path_field')),
          r'C:\midia\aula.srt',
        );
        await tester.pump();

        final submitBefore = tester.widget<FilledButton>(
          find.byKey(const Key('import_submit_button')),
        );
        expect(submitBefore.onPressed, isNull);

        await tester.tap(find.byKey(const Key('import_permission_checkbox')));
        await tester.pump();

        final submitAfter = tester.widget<FilledButton>(
          find.byKey(const Key('import_submit_button')),
        );
        expect(submitAfter.onPressed, isNotNull);

        await tester.tap(find.byKey(const Key('import_submit_button')));
        await tester.pumpAndSettle();
        expect(importedId, 'src-new-1');
      },
    );

    testWidgets('preflight com URL recusada exibe alternativa legal', (
      tester,
    ) async {
      final api = FakeDestiladorApiClient(
        preflightResponse: const PreflightResult(
          supported: false,
          requiresAsr: false,
          warnings: ['Domínio não suportado diretamente.'],
          alternatives: ['Envie o arquivo local ou uma legenda SRT/VTT.'],
        ),
      );

      await tester.pumpWidget(
        _wrapTestApp(ImportScreen(apiClient: api, onImported: (_, _) {})),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_mode_url')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('import_url_field')),
        'https://exemplo-restrito.com/video',
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('import_preflight_card')), findsOneWidget);
      expect(find.byKey(const Key('import_url_rejected_card')), findsOneWidget);
      expect(
        find.textContaining('Envie o arquivo local ou uma legenda SRT/VTT.'),
        findsOneWidget,
      );
    });

    testWidgets('duplicata 409 oferece abrir a fonte existente', (
      tester,
    ) async {
      final api = FakeDestiladorApiClient(
        uploadError: const ApiException(
          409,
          'CONFLICT',
          'Arquivo duplicado já cadastrado.',
          existingSourceId: 'src-existing-42',
        ),
      );
      String? openedExistingId;

      await tester.pumpWidget(
        _wrapTestApp(
          ImportScreen(
            apiClient: api,
            onImported: (_, _) {},
            onOpenExistingSource: (id) => openedExistingId = id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('import_file_path_field')),
        r'C:\midia\dup.srt',
      );
      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pump();

      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('Fonte já cadastrada'), findsOneWidget);
      await tester.tap(find.byKey(const Key('import_open_existing_button')));
      await tester.pumpAndSettle();
      expect(openedExistingId, 'src-existing-42');
    });
  });

  group('Shell responsivo e recuperação de job', () {
    testWidgets('360x800 com textScaler 2.0 sem overflow', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = FakeDestiladorApiClient(
        sources: const [
          SourceItem(
            id: 'src-1',
            kind: 'media',
            title: 'Título longo para testar quebra de linha em 360dp com fonte dobrada',
            language: 'pt',
            durationMs: 3433000,
            insightsCount: 12,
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
          home: DestiladorShell(
            apiClient: api,
            stateStore: MemoryClientStateStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell_navigation_bar')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'desktop 1280x800 exibe NavigationRail e recupera activeJobId',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        String? restoredJobId;
        await tester.pumpWidget(
          DestiladorApp(
            apiClient: FakeDestiladorApiClient(),
            stateStore: MemoryClientStateStore(activeJobId: 'job-restored-99'),
            processingBuilder: (context, jobId, onFinished) {
              restoredJobId = jobId;
              return Center(child: Text('Retomando $jobId'));
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell_navigation_rail')), findsOneWidget);
        expect(restoredJobId, 'job-restored-99');
        expect(find.text('Retomando job-restored-99'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
