import 'dart:convert';
import 'dart:io';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/export/export_screen.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeReadingApi implements DestiladorReadingApi {
  _FakeReadingApi({
    SourceInsightsResponse? insightsResponse,
    this._insightsBySource,
    List<TranscriptInfo>? transcripts,
    List<SegmentItem>? segments,
    List<NoteItem>? notes,
    this._searchResponse,
    this._exportContent = '# Exportação\n\nConteúdo UTF-8 com acentuação.',
    this._exportContentWithTranscript,
    this._exportFormat = 'md',
    this._subtitleOrigin,
    Map<String, dynamic>? initialSettings,
  }) : _insightsResponse = insightsResponse ?? _defaultInsights,
       _transcripts = transcripts ?? _defaultTranscripts,
       _segments = segments ?? _defaultSegments,
       _notes = List<NoteItem>.from(notes ?? const <NoteItem>[]),
       _settings = initialSettings != null
           ? Map<String, dynamic>.from(initialSettings)
           : null;

  final SourceInsightsResponse _insightsResponse;
  final Map<String, SourceInsightsResponse>? _insightsBySource;
  final List<TranscriptInfo> _transcripts;
  final List<SegmentItem> _segments;
  final List<NoteItem> _notes;
  final SearchResponse? _searchResponse;
  final String _exportContent;
  final String? _exportContentWithTranscript;
  final String _exportFormat;
  final String? _subtitleOrigin;
  final Map<String, dynamic>? _settings;

  String? lastSegmentQuery;
  bool? lastIncludeTranscript;
  String? lastExportFormat;
  String? lastMarkdownPreset;
  bool? lastIncludeFrontmatter;
  String? lastFilenamePattern;
  int exportCallCount = 0;
  final List<Map<String, dynamic>> patchedSettings = <Map<String, dynamic>>[];
  String _lastGeneratedContent = '';
  final List<String> createdNotes = <String>[];

  @override
  Future<bool> hasSourceMedia(String sourceId) async => false;

  @override
  Future<File?> downloadSourceMediaToFile(
    String sourceId,
    File destination,
  ) async => null;

  @override
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

  static final SourceInsightsResponse _defaultInsights =
      SourceInsightsResponse.fromJson(<String, dynamic>{
        'source_id': 'src-1',
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'ins-1',
            'run_id': 'run-1',
            'lens_key': 'tecnica',
            'title': 'Validação de schema',
            'claim': 'Validar argumentos antes de executar operações.',
            'kind': 'fact',
            'support_kind': 'direct',
            'relevance': 3,
            'status': 'valid',
            'evidence': <Map<String, dynamic>>[
              <String, dynamic>{
                'segment_id': 'seg-1',
                'source_id': 'src-1',
                'start_ms': 3433000,
                'end_ms': 3441000,
                'formatted_range': '57:13–57:21',
                'timestamp_precision': 'segment',
                'quote': 'Sempre valide o schema antes de rodar.',
              },
            ],
          },
          <String, dynamic>{
            'id': 'ins-2',
            'run_id': 'run-1',
            'lens_key': 'critica',
            'title': 'Premissa implícita',
            'claim': 'Assume disponibilidade contínua de rede local.',
            'kind': 'risk',
            'support_kind': 'inference',
            'relevance': 2,
            'status': 'valid',
            'evidence': <Map<String, dynamic>>[
              <String, dynamic>{
                'segment_id': 'seg-2',
                'source_id': 'src-1',
                'start_ms': 60000,
                'end_ms': 72000,
                'timestamp_precision': 'subtitle_segment',
                'quote': 'Quando a rede estiver disponível.',
              },
            ],
          },
        ],
        'relevance_map': <Map<String, dynamic>>[
          <String, dynamic>{
            'window_start_ms': 60000,
            'window_end_ms': 120000,
            'formatted_range': '01:00–02:00',
            'insight_count': 1,
            'score': 2,
          },
          <String, dynamic>{
            'window_start_ms': 3420000,
            'window_end_ms': 3480000,
            'formatted_range': '57:00–58:00',
            'insight_count': 1,
            'score': 3,
          },
        ],
      });

  static const List<TranscriptInfo> _defaultTranscripts = <TranscriptInfo>[
    TranscriptInfo(
      id: 'tr-1',
      sourceId: 'src-1',
      method: 'human_caption',
      language: 'pt-BR',
      durationMs: 3600000,
      modelName: 'subtitle-parser',
    ),
  ];

  static const List<SegmentItem> _defaultSegments = <SegmentItem>[
    SegmentItem(
      id: 'seg-1',
      transcriptId: 'tr-1',
      ordinal: 1,
      startMs: 3433000,
      endMs: 3441000,
      text: 'Sempre valide o schema antes de rodar.',
    ),
    SegmentItem(
      id: 'seg-2',
      transcriptId: 'tr-1',
      ordinal: 2,
      startMs: 60000,
      endMs: 72000,
      text: 'Quando a rede estiver disponível.',
    ),
  ];

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async => _insightsBySource?[sourceId] ?? _insightsResponse;

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      _transcripts;

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async {
    lastSegmentQuery = q;
    final clean = q?.trim().toLowerCase() ?? '';
    if (clean.isEmpty) return _segments;
    return _segments
        .where((s) => s.text.toLowerCase().contains(clean))
        .toList(growable: false);
  }

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async =>
      List<NoteItem>.unmodifiable(_notes);

  @override
  Future<NoteItem> createNote(
    String sourceId, {
    required String note,
    String? insightId,
  }) async {
    createdNotes.add(note);
    final item = NoteItem(
      id: 'note-${_notes.length + 1}',
      sourceId: sourceId,
      insightId: insightId,
      note: note,
      createdAt: '2026-12-25T03:00:00Z',
    );
    _notes.add(item);
    return item;
  }

  @override
  Future<void> deleteNote(String noteId) async {
    _notes.removeWhere((n) => n.id == noteId);
  }

  bool includeFakeHighlightsAndNotes = false;
  bool? lastIncludeHighlights;
  bool? lastIncludeNotes;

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
    exportCallCount++;
    lastExportFormat = format;
    lastIncludeTranscript = includeTranscript;
    lastIncludeHighlights = includeHighlights;
    lastIncludeNotes = includeNotes;
    lastMarkdownPreset = markdownPreset;
    lastIncludeFrontmatter = includeFrontmatter;
    lastFilenamePattern = filenamePattern;
    final baseContent =
        includeTranscript && _exportContentWithTranscript != null
        ? _exportContentWithTranscript
        : _exportContent;
    final buffer = StringBuffer();
    if (format == 'md' &&
        (includeFrontmatter == true || markdownPreset == 'obsidian')) {
      buffer.write(
        '---\ntitle: "Episódio de Teste"\n---\n\n> [!info] Source Metadata\n$baseContent',
      );
    } else {
      buffer.write(baseContent);
    }
    if (includeFakeHighlightsAndNotes && format != 'srt') {
      if (includeHighlights) {
        buffer.write('\n## Destaques\n- Trecho destacado\n');
      }
      if (includeNotes) {
        buffer.write('\n## Notas\n- Nota pessoal\n');
      }
    }
    _lastGeneratedContent = buffer.toString();
    final resolvedFormat = format.isEmpty ? _exportFormat : format;
    final suggested = filenamePattern == 'date_title_slug'
        ? '2026-12-25-episodio-de-teste.$resolvedFormat'
        : filenamePattern == 'title_slug'
        ? 'episodio-de-teste.$resolvedFormat'
        : 'destilador-exp-1.$resolvedFormat';
    final encoded = utf8.encode(_lastGeneratedContent);
    return ExportResult(
      exportId: 'exp-${includeTranscript ? "full" : "summary"}',
      format: resolvedFormat,
      contentHash: 'abc123def456',
      bytes: encoded.length,
      includeTranscript: includeTranscript,
      includeHighlights: includeHighlights,
      includeNotes: includeNotes,
      subtitleOrigin: _subtitleOrigin,
      suggestedFilename: suggested,
      markdownPreset: markdownPreset ?? 'default',
      includeFrontmatter: includeFrontmatter ?? false,
      filenamePattern: filenamePattern ?? 'export_id',
    );
  }

  @override
  Future<List<int>> downloadExportBytes(String exportId) async => utf8.encode(
    _lastGeneratedContent.isNotEmpty ? _lastGeneratedContent : _exportContent,
  );

  final List<HighlightItem> _highlights = <HighlightItem>[];

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async =>
      List<HighlightItem>.unmodifiable(
        _highlights.where((h) => h.sourceId == sourceId),
      );

  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) async {
    final seg = _segments.firstWhere(
      (s) => s.id == segmentId,
      orElse: () => SegmentItem(
        id: segmentId,
        transcriptId: 'tr-1',
        ordinal: 0,
        startMs: 0,
        endMs: 1000,
        text: quote ?? '',
      ),
    );
    final item = HighlightItem(
      id: 'hl-${_highlights.length + 1}',
      sourceId: sourceId,
      transcriptId: seg.transcriptId,
      segmentId: segmentId,
      startMs: seg.startMs,
      endMs: seg.endMs,
      formattedRange: seg.formattedRange,
      quote: (quote != null && quote.trim().isNotEmpty)
          ? quote.trim()
          : seg.text,
      note: (note != null && note.trim().isNotEmpty) ? note.trim() : null,
      createdAt: '2026-12-25T10:00:00Z',
    );
    _highlights.add(item);
    return item;
  }

  @override
  Future<HighlightItem> updateHighlight(String highlightId, {String? note}) =>
      throw UnimplementedError();

  @override
  Future<void> deleteHighlight(String highlightId) async {
    _highlights.removeWhere((h) => h.id == highlightId);
  }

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
    if (_searchResponse != null) return _searchResponse;
    throw UnimplementedError();
  }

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
  Future<Map<String, dynamic>> getSettings() async {
    if (_settings != null) {
      return Map<String, dynamic>.from(_settings);
    }
    throw UnimplementedError();
  }

  @override
  Future<Map<String, dynamic>> patchSettings(
    Map<String, dynamic> updates,
  ) async {
    if (_settings != null) {
      _settings.addAll(updates);
      patchedSettings.add(Map<String, dynamic>.from(updates));
      return Map<String, dynamic>.from(_settings);
    }
    throw UnimplementedError();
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
  Future<List<SessionRecord>> listSessions() => throw UnimplementedError();

  @override
  Future<void> revokeSession(String sessionId) => throw UnimplementedError();

  @override
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();
}

class _FakeShellApiClient implements DestiladorApiClient {
  _FakeShellApiClient({required this.sources});

  final List<SourceItem> sources;
  final List<LensItem> lenses = const <LensItem>[];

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
  Future<List<LensItem>> listLenses() async => lenses;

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
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    required String title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) => throw UnimplementedError();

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

Widget _wrapScreen(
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
  testWidgets(
    'Tela 05 carrega insights, mapa de relevância com Semantics, filtra e abre evidência exata',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _FakeReadingApi();
      String? openedSourceId;
      String? openedSegmentId;
      int? openedStartMs;
      int? openedEndMs;

      await tester.pumpWidget(
        _wrapScreen(
          ResultScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio de Teste',
            onOpenEvidence: (sourceId, segmentId, startMs, endMs) {
              openedSourceId = sourceId;
              openedSegmentId = segmentId;
              openedStartMs = startMs;
              openedEndMs = endMs;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verifica normalização automática do mapa de relevância e Semantics
      expect(find.text('Mapa de relevância'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'Janela 57:00–58:00')),
        findsOneWidget,
      );

      // Ambos os insights aparecem inicialmente
      expect(find.text('Validação de schema'), findsOneWidget);
      expect(find.text('Premissa implícita'), findsOneWidget);

      // Clica na evidência tabular e verifica startMs/endMs exatos
      await tester.ensureVisible(find.text('57:13–57:21'));
      await tester.tap(find.text('57:13–57:21'));
      await tester.pump();
      expect(openedSourceId, 'src-1');
      expect(openedSegmentId, 'seg-1');
      expect(openedStartMs, 3433000);
      expect(openedEndMs, 3441000);

      // Filtra por lente 'critica'
      await tester.ensureVisible(find.widgetWithText(FilterChip, 'critica'));
      await tester.tap(find.widgetWithText(FilterChip, 'critica'));
      await tester.pumpAndSettle();
      expect(find.text('Validação de schema'), findsNothing);
      expect(find.text('Premissa implícita'), findsOneWidget);

      // Volta para todas as lentes e filtra por tipo de suporte 'Direta'
      await tester.tap(find.widgetWithText(FilterChip, 'Todas'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilterChip, 'Direta'));
      await tester.tap(find.widgetWithText(FilterChip, 'Direta'));
      await tester.pumpAndSettle();
      expect(find.text('Validação de schema'), findsOneWidget);
      expect(find.text('Premissa implícita'), findsNothing);

      // Cria nota pessoal separada sem alterar a prova original
      await tester.ensureVisible(find.byType(TextField));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'Revisar validação no PR seguinte.',
      );
      await tester.ensureVisible(find.text('Salvar nota'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Salvar nota'));
      await tester.pumpAndSettle();

      expect(api.createdNotes, <String>['Revisar validação no PR seguinte.']);
      expect(find.text('Revisar validação no PR seguinte.'), findsOneWidget);
      expect(
        find.text('Sempre valide o schema antes de rodar.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Tela 06 exibe segmentos tabulares, destaca segmento ativo, filtra busca e mostra tempo manual',
    (WidgetTester tester) async {
      final api = _FakeReadingApi();
      await tester.pumpWidget(
        _wrapScreen(
          TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio de Teste',
            highlightSegmentId: 'seg-1',
            canonicalUrl: 'https://example.org/ep1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('57:13–57:21'), findsOneWidget);
      expect(find.text('01:00–01:12'), findsOneWidget);
      expect(find.text('ATIVO'), findsOneWidget);

      // Expande painel de detalhes para verificar precisão, origem e tempo manual
      await tester.tap(find.byKey(const Key('transcript-details-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Por legenda'), findsOneWidget);
      expect(find.text('subtitle_segment'), findsNothing);
      expect(find.text('https://example.org/ep1'), findsOneWidget);
      expect(find.text('Ir para tempo'), findsOneWidget);

      // Busca filtra segmentos pelo botão inline
      await tester.enterText(
        find.widgetWithText(TextField, 'Buscar na transcrição'),
        'rede',
      );
      await tester.tap(find.byKey(const Key('transcript-search-submit')));
      await tester.pumpAndSettle();

      expect(api.lastSegmentQuery, 'rede');
      expect(find.text('Quando a rede estiver disponível.'), findsOneWidget);
      expect(find.text('Sempre valide o schema antes de rodar.'), findsNothing);
    },
  );

  testWidgets(
    'Tela 09 inicia com includeTranscript false, gera prévia UTF-8 e salva em diretório temporário',
    (WidgetTester tester) async {
      final api = _FakeReadingApi(
        exportContent: '1\n00:01:00,000 --> 00:01:12,000\nTrecho UTF-8 café.\n',
        exportFormat: 'srt',
        subtitleOrigin: 'provided_subtitle',
      );
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final tempDir = Directory.systemTemp.createTempSync('destilador_export_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });
      final targetPath = '${tempDir.path}${Platform.pathSeparator}saida.srt';

      await tester.pumpWidget(
        _wrapScreen(
          ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio de Teste',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // AC-12: checkbox de transcrição integral começa desmarcado
      final transcriptCheckbox = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Incluir transcrição integral'),
      );
      expect(transcriptCheckbox.value, isFalse);

      // Seleciona formato SRT; seção de caminho manual começa recolhida no desktop
      await tester.tap(find.widgetWithText(ChoiceChip, 'SRT'));
      await tester.pump();
      expect(
        find.widgetWithText(TextField, 'Caminho local do arquivo'),
        findsNothing,
      );
      expect(find.text('Salvar exportação'), findsNothing);
      expect(
        find.byKey(const Key('export_native_save_share_button')),
        findsOneWidget,
      );

      // Expande seção avançada de caminho manual no desktop
      await tester.ensureVisible(
        find.byKey(const Key('export_advanced_local_path')),
      );
      await tester.tap(find.byKey(const Key('export_advanced_local_path')));
      await tester.pumpAndSettle();

      // Rejeita caminhos relativos POSIX e Windows sem gravar em disco
      for (final relativePath in const <String>[
        'saida.srt',
        r'sub\saida.srt',
      ]) {
        await tester.enterText(
          find.widgetWithText(TextField, 'Caminho local do arquivo'),
          relativePath,
        );
        await tester.ensureVisible(find.text('Salvar exportação'));
        await tester.tap(find.text('Salvar exportação'));
        await tester.pumpAndSettle();
        expect(find.textContaining('caminho absoluto'), findsOneWidget);
        expect(find.textContaining('Salvar como…'), findsWidgets);
        expect(File(relativePath).existsSync(), isFalse);
      }

      // Informa destino local absoluto temporário
      await tester.enterText(
        find.widgetWithText(TextField, 'Caminho local do arquivo'),
        targetPath,
      );

      // Gera prévia
      await tester.ensureVisible(find.text('Gerar prévia'));
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();

      expect(api.lastExportFormat, 'srt');
      expect(api.lastIncludeTranscript, isFalse);
      expect(find.textContaining('Trecho UTF-8 café.'), findsOneWidget);
      expect(find.textContaining('provided_subtitle'), findsOneWidget);
      expect(find.textContaining('SHA-256: abc123def456'), findsNothing);
      await tester.ensureVisible(
        find.byKey(const Key('export_technical_details')),
      );
      await tester.tap(find.byKey(const Key('export_technical_details')));
      await tester.pumpAndSettle();
      expect(find.textContaining('SHA-256: abc123def456'), findsOneWidget);

      // Salva localmente e exibe caminho absoluto salvo + contagem de bytes
      await tester.ensureVisible(find.text('Salvar exportação'));
      await tester.tap(find.text('Salvar exportação'));
      await tester.pumpAndSettle();

      final savedFile = File(targetPath);
      expect(savedFile.existsSync(), isTrue);
      expect(
        savedFile.readAsStringSync(encoding: utf8),
        contains('Trecho UTF-8 café.'),
      );
      expect(
        find.text(
          'Exportação salva em: ${savedFile.absolute.path} (${savedFile.lengthSync()} bytes).',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Integrações externas (Lúmen / Segundamente)'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Acessibilidade: 360x800 com TextScaler 2.0 sem overflow nas Telas 05, 06 e 09 e alvos >= 48dp',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeReadingApi();

      // Tela 05
      await tester.pumpWidget(
        _wrapScreen(
          ResultScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Fonte Longa de Teste',
            onOpenEvidence: (_, _, _, _) {},
            onOpenTranscript: () {},
            onOpenExport: () {},
            onChooseLenses: () {},
            onBack: () {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Salvar nota'),
        300,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final saveNoteButton = tester.getSize(
        find.widgetWithText(FilledButton, 'Salvar nota'),
      );
      expect(saveNoteButton.height, greaterThanOrEqualTo(48));

      // Tela 06
      await tester.pumpWidget(
        _wrapScreen(
          TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Fonte Longa de Teste',
            highlightSegmentId: 'seg-1',
            onBack: () {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final detailsToggle = find.byKey(const Key('transcript-details-toggle'));
      await tester.ensureVisible(detailsToggle);
      await tester.pumpAndSettle();
      final detailsToggleSize = tester.getSize(detailsToggle);
      expect(detailsToggleSize.height, greaterThanOrEqualTo(48));
      await tester.tap(detailsToggle);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final seekButton = find.widgetWithText(OutlinedButton, 'Ir para tempo');
      await tester.ensureVisible(seekButton);
      await tester.pumpAndSettle();
      final seekButtonSize = tester.getSize(seekButton);
      expect(seekButtonSize.height, greaterThanOrEqualTo(48));

      // Tela 09
      await tester.pumpWidget(
        _wrapScreen(
          ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Fonte Longa de Teste',
            onBack: () {},
          ),
          size: const Size(360, 800),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const Key('export_native_save_share_button')),
        300,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final nativeSaveSize = tester.getSize(
        find.byKey(const Key('export_native_save_share_button')),
      );
      expect(nativeSaveSize.height, greaterThanOrEqualTo(48));

      await tester.scrollUntilVisible(
        find.byKey(const Key('export_advanced_local_path')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('export_advanced_local_path')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Salvar exportação'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final saveExportSize = tester.getSize(
        find.widgetWithText(FilledButton, 'Salvar exportação'),
      );
      expect(saveExportSize.height, greaterThanOrEqualTo(48));
    },
  );

  testWidgets(
    'H4: Mobile (360x800) preserva busca na Tela 07 e filtro de lente na Tela 05 ao voltar da Tela 06 (botão voltar e PopScope)',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final apiClient = _FakeShellApiClient(
        sources: <SourceItem>[
          SourceItem(
            id: 'src-1',
            kind: 'youtube',
            title: 'Episódio de Teste',
            status: 'ready',
            language: 'pt-BR',
          ),
        ],
      );
      final readingApi = _FakeReadingApi(
        searchResponse: SearchResponse.fromJson(<String, dynamic>{
          'query': 'schema',
          'mode': 'fts5',
          'hits': <Map<String, dynamic>>[
            <String, dynamic>{
              'kind': 'segment',
              'source_id': 'src-1',
              'source_title': 'Episódio de Teste',
              'segment_id': 'seg-1',
              'start_ms': 3433000,
              'end_ms': 3441000,
              'snippet': 'Sempre valide o schema antes de rodar.',
            },
          ],
        }),
      );

      await tester.pumpWidget(
        DestiladorApp(
          apiClient: apiClient,
          readingApi: readingApi,
          stateStore: MemoryClientStateStore(),
        ),
      );
      await tester.pumpAndSettle();

      // Vai para a aba Buscar (Tela 07)
      await tester.tap(find.text('Buscar'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Buscar na biblioteca'),
        'schema',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
      await tester.pumpAndSettle();
      expect(
        find.text('Sempre valide o schema antes de rodar.'),
        findsOneWidget,
      );

      // Abre resultado na Tela 06 e volta via botão voltar
      await tester.tap(find.text('Sempre valide o schema antes de rodar.'));
      await tester.pumpAndSettle();
      expect(find.byType(TranscriptScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Voltar'));
      await tester.pumpAndSettle();

      // Consulta e resultados na Tela 07 continuam preservados
      final queryField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Buscar na biblioteca'),
      );
      expect(queryField.controller?.text, 'schema');
      expect(
        find.text('Sempre valide o schema antes de rodar.'),
        findsOneWidget,
      );

      // Abre novamente e volta via PopScope (didPop)
      await tester.tap(find.text('Sempre valide o schema antes de rodar.'));
      await tester.pumpAndSettle();
      expect(find.byType(TranscriptScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.text('Sempre valide o schema antes de rodar.'),
        findsOneWidget,
      );

      // Agora vai para Biblioteca -> Fonte -> Tela 05, filtra por lente 'critica', abre evidência na Tela 06 e volta via PopScope
      await tester.tap(find.text('Biblioteca'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Episódio de Teste'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.widgetWithText(FilterChip, 'critica'));
      await tester.tap(find.widgetWithText(FilterChip, 'critica'));
      await tester.pumpAndSettle();
      expect(find.text('Validação de schema'), findsNothing);
      expect(find.text('Premissa implícita'), findsOneWidget);

      await tester.ensureVisible(find.text('01:00–01:12'));
      await tester.tap(find.text('01:00–01:12'));
      await tester.pumpAndSettle();
      expect(find.byType(TranscriptScreen), findsOneWidget);

      // Volta pelo sistema (PopScope) para a Tela 05 (não para none!)
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('Mapa de relevância'), findsOneWidget);
      expect(find.text('Validação de schema'), findsNothing);
      expect(find.text('Premissa implícita'), findsOneWidget);
    },
  );

  testWidgets(
    'H5: Desktop (1280x800) recarrega painel de leitura ao trocar da Fonte A para Fonte B',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final apiClient = _FakeShellApiClient(
        sources: <SourceItem>[
          SourceItem(
            id: 'src-a',
            kind: 'youtube',
            title: 'Fonte Alpha',
            status: 'ready',
            language: 'pt-BR',
          ),
          SourceItem(
            id: 'src-b',
            kind: 'youtube',
            title: 'Fonte Beta',
            status: 'ready',
            language: 'pt-BR',
          ),
        ],
      );
      final readingApi = _FakeReadingApi(
        insightsBySource: <String, SourceInsightsResponse>{
          'src-a': SourceInsightsResponse.fromJson(<String, dynamic>{
            'source_id': 'src-a',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'ins-a',
                'run_id': 'run-a',
                'lens_key': 'tecnica',
                'title': 'Insight exclusivo Alpha',
                'claim': 'Conteúdo da fonte Alpha.',
                'kind': 'fact',
                'support_kind': 'direct',
                'relevance': 3,
                'status': 'valid',
              },
            ],
          }),
          'src-b': SourceInsightsResponse.fromJson(<String, dynamic>{
            'source_id': 'src-b',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'ins-b',
                'run_id': 'run-b',
                'lens_key': 'pratica',
                'title': 'Insight exclusivo Beta',
                'claim': 'Conteúdo da fonte Beta.',
                'kind': 'fact',
                'support_kind': 'direct',
                'relevance': 3,
                'status': 'valid',
              },
            ],
          }),
        },
      );

      await tester.pumpWidget(
        DestiladorApp(
          apiClient: apiClient,
          readingApi: readingApi,
          stateStore: MemoryClientStateStore(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell_navigation_rail')), findsOneWidget);
      await tester.ensureVisible(find.text('Fonte Alpha'));
      await tester.tap(find.text('Fonte Alpha'));
      await tester.pumpAndSettle();
      expect(find.text('Insight exclusivo Alpha'), findsOneWidget);
      expect(find.text('Insight exclusivo Beta'), findsNothing);

      await tester.ensureVisible(find.text('Fonte Beta'));
      await tester.tap(find.text('Fonte Beta'));
      await tester.pumpAndSettle();
      expect(find.text('Insight exclusivo Beta'), findsOneWidget);
      expect(find.text('Insight exclusivo Alpha'), findsNothing);
    },
  );

  testWidgets(
    'H6: Tela 06 rola automaticamente até o segmento 150 de 260 e o mantém visível no viewport',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final longSegments = List<SegmentItem>.generate(
        260,
        (i) => SegmentItem(
          id: 'seg-$i',
          transcriptId: 'tr-1',
          ordinal: i + 1,
          startMs: i * 10000,
          endMs: (i + 1) * 10000,
          text: 'Texto do segmento número $i na transcrição longa.',
        ),
      );

      final api = _FakeReadingApi(segments: longSegments);
      await tester.pumpWidget(
        _wrapScreen(
          TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio Longo',
            highlightSegmentId: 'seg-150',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining(
          'Texto do segmento número 150 na transcrição longa.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'H7: Tela 09 invalida prévia ao desmarcar includeTranscript e salva novo export sem transcrição integral',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeReadingApi(
        exportContent: '# Resumo\n\nAPENAS_INSIGHTS',
        exportContentWithTranscript:
            '# Resumo\n\nAPENAS_INSIGHTS\n\nTRANSCRICAO_INTEGRAL_COMPLETA',
      );
      final tempDir = Directory.systemTemp.createTempSync('destilador_h7_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });
      final targetPath = '${tempDir.path}${Platform.pathSeparator}saida.md';

      await tester.pumpWidget(
        _wrapScreen(
          ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio H7',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('export_advanced_local_path')),
      );
      await tester.tap(find.byKey(const Key('export_advanced_local_path')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Caminho local do arquivo'),
        targetPath,
      );

      // Marca includeTranscript = true e gera prévia
      await tester.ensureVisible(
        find.widgetWithText(CheckboxListTile, 'Incluir transcrição integral'),
      );
      await tester.tap(
        find.widgetWithText(CheckboxListTile, 'Incluir transcrição integral'),
      );
      await tester.pump();
      await tester.ensureVisible(find.text('Gerar prévia'));
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();

      expect(api.lastIncludeTranscript, isTrue);
      await tester.scrollUntilVisible(
        find.textContaining('TRANSCRICAO_INTEGRAL_COMPLETA'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.textContaining('TRANSCRICAO_INTEGRAL_COMPLETA'),
        findsOneWidget,
      );

      // Desmarca includeTranscript = false e clica diretamente em Salvar exportação
      await tester.scrollUntilVisible(
        find.widgetWithText(CheckboxListTile, 'Incluir transcrição integral'),
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(
        find.widgetWithText(CheckboxListTile, 'Incluir transcrição integral'),
      );
      await tester.pumpAndSettle();

      // A prévia antiga foi invalidada
      expect(
        find.textContaining('TRANSCRICAO_INTEGRAL_COMPLETA'),
        findsNothing,
      );

      await tester.scrollUntilVisible(
        find.text('Salvar exportação'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Salvar exportação'));
      await tester.pumpAndSettle();

      expect(api.lastIncludeTranscript, isFalse);
      final savedContent = File(targetPath).readAsStringSync(encoding: utf8);
      expect(savedContent, contains('APENAS_INSIGHTS'));
      expect(savedContent, isNot(contains('TRANSCRICAO_INTEGRAL_COMPLETA')));
    },
  );

  testWidgets(
    'Tela 09 exibe controles PKM somente para MD, atualiza prévia, persiste preferências e copia para área de transferência',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      String? copiedClipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            copiedClipboardText = args['text']?.toString();
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final api = _FakeReadingApi(
        initialSettings: <String, dynamic>{
          'export_markdown_preset': 'default',
          'export_include_frontmatter': false,
          'export_filename_pattern': 'title_slug',
        },
      );

      await tester.pumpWidget(
        _wrapScreen(
          ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio de Teste',
          ),
          size: const Size(900, 1200),
        ),
      );
      await tester.pumpAndSettle();

      // Controles PKM visíveis quando formato é MD
      expect(find.text('Preset Markdown'), findsOneWidget);
      expect(find.text('Incluir frontmatter YAML'), findsOneWidget);
      expect(find.text('Padrão de nome do arquivo'), findsOneWidget);
      expect(find.text('Copiar Markdown'), findsOneWidget);

      // Gera prévia inicial com preset default
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();
      expect(api.lastMarkdownPreset, 'default');
      expect(api.lastIncludeFrontmatter, isFalse);
      expect(api.lastFilenamePattern, 'title_slug');
      expect(
        find.byKey(const Key('export_suggested_filename')),
        findsOneWidget,
      );
      expect(
        find.text('Arquivo sugerido: episodio-de-teste.md'),
        findsOneWidget,
      );

      // Troca para Obsidian -> ativa frontmatter, persiste e atualiza prévia automaticamente
      await tester.tap(find.widgetWithText(ChoiceChip, 'Obsidian'));
      await tester.pumpAndSettle();
      expect(api.lastMarkdownPreset, 'obsidian');
      expect(api.lastIncludeFrontmatter, isTrue);
      expect(find.textContaining('> [!info] Source Metadata'), findsOneWidget);
      expect(api.patchedSettings, isNotEmpty);
      expect(api.patchedSettings.last['export_markdown_preset'], 'obsidian');
      expect(api.patchedSettings.last['export_include_frontmatter'], isTrue);

      // Troca padrão de nome para Data + Título -> atualiza prévia e nome sugerido sem preencher caminho manual
      await tester.tap(find.widgetWithText(ChoiceChip, 'Data + Título'));
      await tester.pumpAndSettle();
      expect(api.lastFilenamePattern, 'date_title_slug');
      expect(
        find.text('Arquivo sugerido: 2026-12-25-episodio-de-teste.md'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('export_advanced_local_path')),
      );
      await tester.tap(find.byKey(const Key('export_advanced_local_path')));
      await tester.pumpAndSettle();
      final pathField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Caminho local do arquivo'),
      );
      expect(pathField.controller?.text, isEmpty);

      // Copia Markdown para área de transferência
      await tester.ensureVisible(find.text('Copiar Markdown'));
      await tester.tap(find.text('Copiar Markdown'));
      await tester.pumpAndSettle();
      expect(copiedClipboardText, isNotNull);
      expect(copiedClipboardText, contains('title: "Episódio de Teste"'));
      expect(
        find.text('Markdown copiado para a área de transferência.'),
        findsOneWidget,
      );

      // Ao trocar para TXT, controles exclusivos de MD desaparecem
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'TXT'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'TXT'));
      await tester.pumpAndSettle();
      expect(find.text('Preset Markdown'), findsNothing);
      expect(find.text('Incluir frontmatter YAML'), findsNothing);
      expect(find.text('Padrão de nome do arquivo'), findsNothing);
      expect(find.text('Copiar Markdown'), findsNothing);
    },
  );

  testWidgets(
    'S3: Tela 09 inclui destaques manuais e notas por padrão, atualiza prévia ao alternar e oculta toggles em SRT',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(960, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeReadingApi(
        exportContent: '# Resumo da Fonte\n',
        initialSettings: const <String, dynamic>{},
      )..includeFakeHighlightsAndNotes = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio de Teste',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Ambos os checkboxes aparecem marcados por padrão
      final hlBox = tester.widget<CheckboxListTile>(
        find.byKey(const Key('export_include_highlights_checkbox')),
      );
      final notesBox = tester.widget<CheckboxListTile>(
        find.byKey(const Key('export_include_notes_checkbox')),
      );
      expect(hlBox.value, isTrue);
      expect(notesBox.value, isTrue);

      // Gera prévia inicial com destaques e notas incluídos
      await tester.tap(find.text('Gerar prévia'));
      await tester.pumpAndSettle();
      expect(api.lastIncludeHighlights, isTrue);
      expect(api.lastIncludeNotes, isTrue);
      expect(find.textContaining('## Destaques'), findsOneWidget);
      expect(find.textContaining('## Notas'), findsOneWidget);

      // Desmarcar destaques regenera prévia automaticamente sem destaques
      await tester.tap(
        find.byKey(const Key('export_include_highlights_checkbox')),
      );
      await tester.pumpAndSettle();
      expect(api.lastIncludeHighlights, isFalse);
      expect(api.lastIncludeNotes, isTrue);
      expect(find.textContaining('## Destaques'), findsNothing);
      expect(find.textContaining('## Notas'), findsOneWidget);

      // Desmarcar notas regenera prévia automaticamente sem notas
      await tester.tap(find.byKey(const Key('export_include_notes_checkbox')));
      await tester.pumpAndSettle();
      expect(api.lastIncludeHighlights, isFalse);
      expect(api.lastIncludeNotes, isFalse);
      expect(find.textContaining('## Notas'), findsNothing);

      // Trocar para SRT oculta ambos os toggles
      await tester.tap(find.widgetWithText(ChoiceChip, 'SRT'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('export_include_highlights_checkbox')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('export_include_notes_checkbox')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Tela 09 no modo mobile exibe Compartilhar arquivo como ação única e oculta caminho manual avançado',
    (WidgetTester tester) async {
      final api = _FakeReadingApi();
      await tester.pumpWidget(
        _wrapScreen(
          ExportScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Episódio Mobile',
            isMobile: true,
          ),
          size: const Size(390, 844),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('export_native_save_share_button')),
        300,
      );
      expect(find.text('Compartilhar arquivo'), findsOneWidget);
      expect(find.text('Salvar como…'), findsNothing);
      expect(find.byKey(const Key('export_advanced_local_path')), findsNothing);
      expect(
        find.widgetWithText(TextField, 'Caminho local do arquivo'),
        findsNothing,
      );
      expect(find.text('Salvar exportação'), findsNothing);
    },
  );
}
