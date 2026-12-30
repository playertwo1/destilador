import 'dart:io';
import 'dart:math' as math;

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/core/ui_labels.dart';
import 'package:destilador_client/features/export/export_screen.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/settings/settings_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _relativeLuminance(Color c) {
  double linearize(double channel) {
    return channel <= 0.03928
        ? channel / 12.92
        : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  }

  final r = linearize(c.r);
  final g = linearize(c.g);
  final b = linearize(c.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

class _Rank1FakeApiClient
    implements DestiladorApiClient, DestiladorCollectionsApi {
  _Rank1FakeApiClient({this.sources = const <SourceItem>[]});

  final List<SourceItem> sources;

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
      'tok-1';

  @override
  Future<List<CollectionItem>> listCollections() async =>
      const <CollectionItem>[];

  @override
  Future<CollectionItem> createCollection({
    required String name,
    String description = '',
  }) => throw UnimplementedError();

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
  ) async {}

  @override
  Future<void> detachSourcesFromCollection(
    String collectionId,
    List<String> sourceIds,
  ) async {}

  @override
  Future<List<TagItem>> listTags() async => const <TagItem>[];

  @override
  Future<TagItem> createTag({required String name}) =>
      throw UnimplementedError();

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
}

class _Rank1FakeReadingApi implements DestiladorReadingApi {
  _Rank1FakeReadingApi({this.qaResponse, this.failListBackups = false});

  final QaResponse? qaResponse;
  bool failListBackups;
  static const List<int> _exportBytes = <int>[80, 75, 3, 4];

  final List<({String sourceId, String note})> createdNotes =
      <({String sourceId, String note})>[];
  Map<String, dynamic>? lastExportArgs;

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async => SourceInsightsResponse(
    sourceId: sourceId,
    sourceKind: 'article',
    isTimed: false,
    items: const <InsightItem>[
      InsightItem(
        id: 'ins-1',
        runId: 'run-1',
        lensKey: 'technical',
        title: 'Ponto principal',
        claim: 'Resumo do artigo sem carimbo de tempo.',
        kind: 'insight',
        supportKind: 'direct',
        relevance: 9,
        status: 'valid',
        evidence: <EvidenceItem>[
          EvidenceItem(
            segmentId: 'seg-1',
            sourceId: 'art-1',
            startMs: 0,
            endMs: 0,
            formattedRange: 'Trecho 1',
            timestampPrecision: 'document_extract',
            quote: 'Trecho importante do artigo.',
            segmentOrdinal: 0,
          ),
        ],
      ),
    ],
    relevanceMap: const <RelevanceBucket>[
      RelevanceBucket(
        windowStartMs: 0,
        windowEndMs: 0,
        formattedRange: 'Trechos 1–2',
        score: 0.9,
        normalizedScore: 1.0,
        insightCount: 1,
      ),
    ],
  );

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      <TranscriptInfo>[
        TranscriptInfo(
          id: 'tr-1',
          sourceId: sourceId,
          method: 'document_extract',
          language: 'pt-BR',
          sourceKind: 'document',
          isTimed: false,
        ),
      ];

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async => const <SegmentItem>[
    SegmentItem(
      id: 'seg-1',
      transcriptId: 'tr-1',
      ordinal: 1,
      startMs: 0,
      endMs: 0,
      text: 'Primeiro parágrafo do documento.',
    ),
    SegmentItem(
      id: 'seg-2',
      transcriptId: 'tr-1',
      ordinal: 2,
      startMs: 0,
      endMs: 0,
      text: 'Segundo parágrafo do documento.',
    ),
  ];

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async => const <NoteItem>[];

  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) async {
    createdNotes.add((sourceId: sourceId, note: note));
    return NoteItem(
      id: 'note-${createdNotes.length}',
      sourceId: sourceId,
      note: note,
      insightId: insightId,
      createdAt: '2026-12-30T00:00:00Z',
    );
  }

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
  }) async =>
      qaResponse ??
      const QaResponse(
        sessionId: 'qa-sess-1',
        messageId: 'qa-msg-1',
        status: 'answered',
        answer: 'A arquitetura separa motor local e cliente Flutter.',
        searchMode: 'lexical',
        references: <QaReference>[
          QaReference(
            sourceId: 'src-1',
            sourceTitle: 'Arquitetura Destilador',
            sourceLanguage: 'pt-BR',
            segmentId: 'seg-1',
            startMs: 10000,
            endMs: 20000,
            formattedRange: '00:10–00:20',
            timestampPrecision: 'segment',
            quote: 'Motor local em Python e cliente Flutter.',
          ),
        ],
      );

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
  }) async {
    lastExportArgs = <String, dynamic>{
      'sourceId': sourceId,
      'scopeSourceIds': scopeSourceIds,
      'collectionId': collectionId,
      'tagIds': tagIds,
      'format': format,
    };
    return ExportResult(
      exportId: 'exp-zip-1',
      format: format,
      contentHash: 'abc123def456',
      bytes: _exportBytes.length,
      includeTranscript: includeTranscript,
      suggestedFilename: 'export-lote.zip',
      sourceCount: 2,
      archiveEntries: const <String>[
        '01-artigo-alpha.md',
        '02-podcast-beta.md',
      ],
    );
  }

  @override
  Future<List<int>> downloadExportBytes(String exportId) async => _exportBytes;

  @override
  Future<Map<String, dynamic>> getSettings() async => <String, dynamic>{
    'provider_profile': 'local_ollama',
    'remote_enabled': false,
  };

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async => updates;

  @override
  Future<ProviderTestResult> testProvider({
    required String profile,
    String? baseUrl,
    String? model,
    String? apiKey,
  }) async => const ProviderTestResult(
    profile: 'local_ollama',
    status: 'ok',
    available: true,
    remote: false,
    message: 'Conexão estabelecida.',
  );

  @override
  Future<List<BackupInfo>> listBackups() async {
    if (failListBackups) {
      throw const ApiException(500, 'BACKUP_ERROR', 'Falha ao listar backups');
    }
    return const <BackupInfo>[];
  }

  @override
  Future<BackupInfo> createBackup() async => const BackupInfo(
    backupId: 'bkp-1',
    filename: 'backup-2026.sqlite3',
    dbSha256: 'sha256value',
    bytes: 4096,
    createdAt: '2026-12-30T00:00:00Z',
  );

  @override
  Future<Map<String, dynamic>> restoreBackup(
    String filename, {
    String? expectedSha256,
  }) async => <String, dynamic>{'restored': true, 'filename': filename};

  @override
  Future<List<SessionRecord>> listSessions() async => const <SessionRecord>[];

  @override
  Future<void> revokeSession(String sessionId) async {}

  @override
  Future<PairingCodeInfo> createPairingCode() async =>
      const PairingCodeInfo(code: '654321', expiresAt: '2026-12-30T12:00:00Z');
}

Widget _wrap(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? buildDestiladorTheme(),
    home: Scaffold(body: child),
  );
}

void main() {
  group('Solution 1 — Text reading mode across shared screens', () {
    testWidgets(
      'TranscriptScreen hides media/time controls and shows Trecho N for document sources',
      (tester) async {
        final readingApi = _Rank1FakeReadingApi();
        await tester.pumpWidget(
          _wrap(
            TranscriptScreen(
              readingApi: readingApi,
              sourceId: 'doc-1',
              sourceTitle: 'Artigo Técnico',
              sourceKind: 'document',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Texto: Artigo Técnico'), findsOneWidget);
        expect(find.text('Documento'), findsOneWidget);
        expect(find.text('Buscar no texto'), findsOneWidget);
        expect(find.text('Trecho 1'), findsOneWidget);
        expect(find.text('Trecho 2'), findsOneWidget);
        expect(find.text('-15s'), findsNothing);
        expect(find.text('+15s'), findsNothing);
        expect(find.text('Seguir reprodução'), findsNothing);
        expect(find.text('Ir para tempo'), findsNothing);
      },
    );

    testWidgets(
      'ResultScreen uses Texto original and Trecho N for non-timed article sources',
      (tester) async {
        final readingApi = _Rank1FakeReadingApi();
        await tester.pumpWidget(
          _wrap(
            ResultScreen(
              readingApi: readingApi,
              sourceId: 'art-1',
              sourceTitle: 'Artigo Web',
              sourceKind: 'article',
              onOpenEvidence: (_, _, _, _) {},
              onOpenTranscript: () {},
              onOpenExport: () {},
              onChooseLenses: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Texto original'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('Trecho 1'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.textContaining('Trecho 1'), findsWidgets);
        expect(find.text('00:00'), findsNothing);
      },
    );

    testWidgets(
      'LibraryScreen shows localized source kind badge and omits 00:00 for documents',
      (tester) async {
        final api = _Rank1FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'doc-1',
              title: 'Relatório PDF',
              kind: 'document',
              language: 'pt',
              status: 'ready',
              durationMs: 0,
              insightsCount: 3,
            ),
            SourceItem(
              id: 'aud-1',
              title: 'Podcast Semanal',
              kind: 'media',
              language: 'pt',
              status: 'ready',
              durationMs: 125000,
              insightsCount: 2,
            ),
          ],
        );
        await tester.pumpWidget(
          _wrap(
            LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('source_kind_badge_doc-1')),
          findsOneWidget,
        );
        expect(find.text('Documento'), findsOneWidget);
        expect(find.text('Áudio/Vídeo'), findsOneWidget);
        expect(find.text('02:05'), findsOneWidget);
        expect(find.text('00:00'), findsNothing);
      },
    );
  });

  group('Solution 2 — Plain Portuguese labels and import discovery', () {
    test('ui_labels helpers return plain PT-BR strings', () {
      expect(formatSourceKindLabel('document'), 'Documento');
      expect(formatSourceKindLabel('article'), 'Artigo web');
      expect(formatSourceKindLabel('youtube'), 'YouTube');
      expect(isTimedSourceKind('document'), isFalse);
      expect(isTimedSourceKind('article'), isFalse);
      expect(isTimedSourceKind('media'), isTrue);
      expect(
        formatSearchModeLabel('lexical_fallback'),
        'Busca por palavras (modo básico)',
      );
      expect(formatStreamModeLabel('sse'), 'Tempo real');
      expect(
        formatStreamModeLabel('polling_fallback'),
        'Atualização periódica',
      );
      expect(formatTranscriptPrecisionLabel('subtitle_segment'), 'Por legenda');
      expect(formatTranscriptMethodLabel('document_extract'), 'Texto extraído');
      expect(formatProviderProfileLabel('mock'), 'Modo demonstração (local)');
      expect(formatProviderStatusLabel('configured'), 'Configurado');
      expect(
        formatExportFilenamePatternLabel('date_title_slug'),
        'Data + Título',
      );
    });

    testWidgets(
      'ImportScreen surfaces document/article/YouTube options and removes manual byte-size field',
      (tester) async {
        final api = _Rank1FakeApiClient();
        await tester.pumpWidget(
          _wrap(ImportScreen(apiClient: api, onImported: (_, _) {})),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Arquivo'), findsWidgets);
        expect(find.textContaining('Link'), findsWidgets);
        expect(find.textContaining('PDF'), findsWidgets);
        expect(find.byKey(const Key('import_size_field')), findsNothing);
      },
    );
  });

  group('Solution 3 — Semantic theme tokens and persistence', () {
    test('all 4 DestiladorThemeColors palettes pass WCAG 2.1 AA contrast', () {
      final palettes = <({String name, DestiladorThemeColors p, bool hc})>[
        (name: 'dark', p: DestiladorThemeColors.dark, hc: false),
        (name: 'light', p: DestiladorThemeColors.light, hc: false),
        (name: 'hcDark', p: DestiladorThemeColors.highContrastDark, hc: true),
        (name: 'hcLight', p: DestiladorThemeColors.highContrastLight, hc: true),
      ];

      for (final entry in palettes) {
        final p = entry.p;
        final minPrimary = entry.hc ? 7.0 : 4.5;
        expect(
          _contrastRatio(p.text, p.bg),
          greaterThanOrEqualTo(minPrimary),
          reason: '${entry.name}: text vs bg',
        );
        expect(
          _contrastRatio(p.text, p.surface),
          greaterThanOrEqualTo(minPrimary),
          reason: '${entry.name}: text vs surface',
        );
        expect(
          _contrastRatio(p.textSecondary, p.surface),
          greaterThanOrEqualTo(4.5),
          reason: '${entry.name}: textSecondary vs surface',
        );
        expect(
          _contrastRatio(p.action, p.surface),
          greaterThanOrEqualTo(4.5),
          reason: '${entry.name}: action vs surface',
        );
        expect(
          _contrastRatio(p.onAction, p.action),
          greaterThanOrEqualTo(4.5),
          reason: '${entry.name}: onAction vs action',
        );
        expect(
          _contrastRatio(p.onDanger, p.danger),
          greaterThanOrEqualTo(4.5),
          reason: '${entry.name}: onDanger vs danger',
        );
        if (entry.hc) {
          expect(
            _contrastRatio(p.border, p.surface),
            greaterThanOrEqualTo(3.0),
            reason: '${entry.name}: border vs surface',
          );
        }
      }
    });

    test('no hardcoded DestiladorColors or Color(0xFF outside theme.dart', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);
      final offenders = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('core${Platform.pathSeparator}theme.dart')) {
          continue;
        }
        final content = entity.readAsStringSync();
        if (content.contains('DestiladorColors.') ||
            content.contains('Color(0xFF')) {
          offenders.add(entity.path);
        }
      }
      expect(offenders, isEmpty);
    });

    testWidgets('DestiladorApp loads and persists theme_mode across restarts', (
      tester,
    ) async {
      final store = MemoryClientStateStore();
      await store.saveThemeMode('light');
      final api = _Rank1FakeApiClient();
      final readingApi = _Rank1FakeReadingApi();

      await tester.pumpWidget(
        DestiladorApp(
          apiClient: api,
          readingApi: readingApi,
          stateStore: store,
          requireInitialPairing: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.light,
      );

      await tester.tap(find.byKey(const Key('shell_theme_toggle_button')));
      await tester.pumpAndSettle();

      expect(await store.loadThemeMode(), 'system');
    });
  });

  group(
    'Solution 4 — Settings safety guards, pinned feedback & companion parity',
    () {
      testWidgets(
        'SettingsScreen validates URL inline, shows backup error retry, and pins dismissible status banner',
        (tester) async {
          final api = _Rank1FakeApiClient();
          final readingApi = _Rank1FakeReadingApi(failListBackups: true);
          final store = MemoryClientStateStore();

          await tester.pumpWidget(
            _wrap(
              SettingsScreen(
                apiClient: api,
                readingApi: readingApi,
                stateStore: store,
                isMobileCompanion: false,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Invalid URL rejected inline
          await tester.enterText(
            find.byKey(const Key('settings_base_url_field')),
            'not-a-url',
          );
          await tester.tap(find.byKey(const Key('settings_save_url_button')));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Informe um endereço http:// ou https://'),
            findsOneWidget,
          );

          // Valid URL saves and shows pinned dismissible status banner
          await tester.enterText(
            find.byKey(const Key('settings_base_url_field')),
            'http://127.0.0.1:8765',
          );
          await tester.tap(find.byKey(const Key('settings_save_url_button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('settings_status_banner')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('settings_status_dismiss_button')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('settings_status_banner')), findsNothing);

          // Backup error surfaces inline with retry
          await tester.scrollUntilVisible(
            find.byKey(const Key('settings_backups_error_banner')),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.byKey(const Key('settings_backups_error_banner')),
            findsOneWidget,
          );
          expect(find.text('Tentar novamente'), findsWidgets);
        },
      );

      testWidgets(
        'SettingsScreen companion mode hides desktop sections and guards disconnect',
        (tester) async {
          final api = _Rank1FakeApiClient();
          final readingApi = _Rank1FakeReadingApi();
          final store = MemoryClientStateStore();
          await store.saveToken('existing-token');

          await tester.binding.setSurfaceSize(const Size(360, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            MaterialApp(
              theme: buildDestiladorLightTheme(),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 800),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Scaffold(
                  body: SettingsScreen(
                    apiClient: api,
                    readingApi: readingApi,
                    stateStore: store,
                    isMobileCompanion: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.byKey(const Key('settings_companion_host_card')),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.byKey(const Key('settings_companion_host_card')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('settings_base_url_field')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('settings_create_backup_button')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('settings_generate_pairing_button')),
            findsNothing,
          );

          // Guarded disconnect opens confirm dialog first
          await tester.scrollUntilVisible(
            find.byKey(const Key('settings_disconnect_local_button')),
            -200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(
            find.byKey(const Key('settings_disconnect_local_button')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Desconectar deste dispositivo?'), findsOneWidget);
          expect(await store.loadToken(), 'existing-token');

          // Confirming clears token
          await tester.tap(find.text('Desconectar'));
          await tester.pumpAndSettle();
          expect(await store.loadToken(), isNull);
          expect(tester.takeException(), isNull);
        },
      );
    },
  );

  group('Solution 6 — Q&A save-to-note action', () {
    testWidgets('saves single-source answer directly as a note', (
      tester,
    ) async {
      final api = _Rank1FakeApiClient();
      final readingApi = _Rank1FakeReadingApi();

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

      await tester.enterText(
        find.byKey(const Key('qa_question_field')),
        'Qual a arquitetura?',
      );
      await tester.tap(find.byKey(const Key('qa_send_button')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('qa_save_note_button')));
      await tester.tap(find.byKey(const Key('qa_save_note_button')));
      await tester.pumpAndSettle();

      expect(readingApi.createdNotes, hasLength(1));
      expect(readingApi.createdNotes.first.sourceId, 'src-1');
      expect(
        readingApi.createdNotes.first.note,
        contains('A arquitetura separa motor local'),
      );
      expect(find.text('Salvo como nota'), findsOneWidget);
    });

    testWidgets('opens source picker when answer cites multiple sources', (
      tester,
    ) async {
      final api = _Rank1FakeApiClient();
      final readingApi = _Rank1FakeReadingApi(
        qaResponse: const QaResponse(
          sessionId: 'qa-sess-2',
          messageId: 'qa-msg-2',
          status: 'answered',
          answer: 'Síntese de duas fontes.',
          searchMode: 'lexical',
          references: <QaReference>[
            QaReference(
              sourceId: 'src-a',
              sourceTitle: 'Fonte Alpha',
              sourceLanguage: 'pt-BR',
              segmentId: 'seg-a',
              startMs: 0,
              endMs: 5000,
              formattedRange: '00:00–00:05',
              timestampPrecision: 'segment',
              quote: 'Trecho A',
            ),
            QaReference(
              sourceId: 'src-b',
              sourceTitle: 'Fonte Beta',
              sourceLanguage: 'pt-BR',
              segmentId: 'seg-b',
              startMs: 0,
              endMs: 5000,
              formattedRange: '00:00–00:05',
              timestampPrecision: 'segment',
              quote: 'Trecho B',
            ),
          ],
        ),
      );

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

      await tester.enterText(
        find.byKey(const Key('qa_question_field')),
        'Compare as fontes',
      );
      await tester.tap(find.byKey(const Key('qa_send_button')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('qa_save_note_button')));
      await tester.tap(find.byKey(const Key('qa_save_note_button')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('qa_save_note_source_picker_dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('qa_save_note_source_item_src-b')));
      await tester.pumpAndSettle();

      expect(readingApi.createdNotes, hasLength(1));
      expect(readingApi.createdNotes.first.sourceId, 'src-b');
    });
  });

  group('Solution 7 — Bulk ZIP export', () {
    testWidgets(
      'LibraryScreen multi-select triggers onBulkExport with selected source IDs',
      (tester) async {
        final api = _Rank1FakeApiClient(
          sources: const <SourceItem>[
            SourceItem(
              id: 'src-1',
              title: 'Artigo Alpha',
              kind: 'article',
              language: 'pt',
              status: 'ready',
              durationMs: 0,
              insightsCount: 2,
            ),
            SourceItem(
              id: 'src-2',
              title: 'Podcast Beta',
              kind: 'media',
              language: 'pt',
              status: 'ready',
              durationMs: 300000,
              insightsCount: 4,
            ),
          ],
        );
        List<String>? capturedIds;
        await tester.pumpWidget(
          _wrap(
            LibraryScreen(
              apiClient: api,
              onNewContent: () {},
              onOpenSource: (_) {},
              onBulkExport:
                  ({
                    scopeSourceIds,
                    collectionId,
                    collectionName,
                    tagIds,
                    tagNames,
                  }) {
                    capturedIds = scopeSourceIds;
                  },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library_select_mode_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('source_select_src-1')));
        await tester.tap(find.byKey(const Key('source_select_src-2')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('library_export_selected_button')),
        );
        await tester.pumpAndSettle();

        expect(capturedIds, <String>['src-1', 'src-2']);
      },
    );

    testWidgets(
      'ExportScreen bulk scope defaults to ZIP and previews archive entries',
      (tester) async {
        final readingApi = _Rank1FakeReadingApi();
        await tester.pumpWidget(
          _wrap(
            ExportScreen(
              readingApi: readingApi,
              collectionId: 'col-1',
              collectionName: 'Pesquisa IA',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Escopo em lote: Coleção: Pesquisa IA'),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.text('Gerar prévia'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Gerar prévia'));
        await tester.pumpAndSettle();

        expect(readingApi.lastExportArgs?['format'], 'zip');
        expect(readingApi.lastExportArgs?['collectionId'], 'col-1');
        await tester.scrollUntilVisible(
          find.textContaining('01-artigo-alpha.md'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.textContaining('01-artigo-alpha.md'), findsOneWidget);
        expect(find.textContaining('02-podcast-beta.md'), findsOneWidget);
      },
    );
  });
}
