import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pr07_library_import_test.dart';

class _FakeReadingApi extends DestiladorReadingApi {
  _FakeReadingApi({
    required this.transcripts,
    required this.segments,
    this.highlights = const <HighlightItem>[],
    this.insightsResponse,
    this.mediaAvailable = false,
  });

  final List<TranscriptInfo> transcripts;
  final List<SegmentItem> segments;
  final List<HighlightItem> highlights;
  final SourceInsightsResponse? insightsResponse;
  final bool mediaAvailable;

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      transcripts;

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async {
    if (q != null && q.trim().isNotEmpty) {
      final needle = q.trim().toLowerCase();
      return segments
          .where((s) => s.text.toLowerCase().contains(needle))
          .toList(growable: false);
    }
    return segments;
  }

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async =>
      highlights;

  @override
  Future<bool> hasSourceMedia(String sourceId) async => mediaAvailable;

  @override
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) async =>
      mediaAvailable ? <int>[1, 2, 3] : null;

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async =>
      insightsResponse ??
      SourceInsightsResponse(
        sourceId: sourceId,
        items: const <InsightItem>[],
        relevanceMap: const <RelevanceBucket>[],
      );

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
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) => throw UnimplementedError();

  @override
  Future<void> deleteHighlight(String highlightId) async {}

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
  }) => throw UnimplementedError();

  @override
  Future<List<int>> downloadExportBytes(String exportId) =>
      throw UnimplementedError();

  @override
  Future<Map<String, dynamic>> getSettings() async => const <String, dynamic>{};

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
  Future<List<SessionRecord>> listSessions() async => const <SessionRecord>[];

  @override
  Future<void> revokeSession(String sessionId) async {}

  @override
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();
}

void main() {
  testWidgets(
    'TranscriptScreen em modo texto (document) oculta controles de áudio e exibe Trecho N',
    (tester) async {
      final api = _FakeReadingApi(
        mediaAvailable: true,
        transcripts: const <TranscriptInfo>[
          TranscriptInfo(
            id: 'tr-doc',
            sourceId: 'src-doc',
            method: 'document_extract',
            language: 'pt-BR',
            sourceKind: 'document',
            isTimed: false,
          ),
        ],
        segments: const <SegmentItem>[
          SegmentItem(
            id: 'seg-0',
            transcriptId: 'tr-doc',
            ordinal: 0,
            startMs: 0,
            endMs: 1000,
            text: 'Primeiro parágrafo do PDF local.',
          ),
          SegmentItem(
            id: 'seg-1',
            transcriptId: 'tr-doc',
            ordinal: 1,
            startMs: 1000,
            endMs: 2000,
            text: 'Segundo parágrafo sobre ancoragem canônica.',
          ),
        ],
        highlights: const <HighlightItem>[
          HighlightItem(
            id: 'hl-1',
            sourceId: 'src-doc',
            transcriptId: 'tr-doc',
            segmentId: 'seg-1',
            startMs: 1000,
            endMs: 2000,
            formattedRange: '00:01–00:02',
            quote: 'Segundo parágrafo sobre ancoragem canônica.',
            note: 'Latência local',
            createdAt: '2026-01-01T00:00:00Z',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-doc',
            sourceTitle: 'Guia de Arquitetura Local.pdf',
            sourceKind: 'document',
            highlightSegmentId: 'seg-1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Texto: Guia de Arquitetura Local.pdf'), findsOneWidget);
      expect(find.text('Buscar no texto'), findsOneWidget);
      expect(find.text('Trecho 1'), findsOneWidget);
      expect(find.text('Trecho 2'), findsOneWidget);
      expect(find.text('Trecho 2 · Latência local'), findsOneWidget);
      expect(find.text('2 trechos · Texto extraído'), findsOneWidget);

      expect(find.text('-15s'), findsNothing);
      expect(find.text('+15s'), findsNothing);
      expect(find.text('Seguir reprodução'), findsNothing);
      expect(find.text('Reproduzir'), findsNothing);
      expect(find.text('00:00–00:01'), findsNothing);
      expect(find.text('00:01–00:02'), findsNothing);

      await tester.tap(find.byKey(const Key('transcript-details-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Origem do texto'), findsOneWidget);
      expect(find.text('Documento local importado'), findsOneWidget);
      expect(find.text('Tempo manual (MM:SS)'), findsNothing);
      expect(find.text('Ir para tempo'), findsNothing);
    },
  );

  testWidgets(
    'TranscriptScreen detecta modo texto por fallback document_extract sem sourceKind',
    (tester) async {
      final api = _FakeReadingApi(
        transcripts: const <TranscriptInfo>[
          TranscriptInfo(
            id: 'tr-art',
            sourceId: 'src-art',
            method: 'document_extract',
            language: 'pt-BR',
          ),
        ],
        segments: const <SegmentItem>[
          SegmentItem(
            id: 'seg-0',
            transcriptId: 'tr-art',
            ordinal: 0,
            startMs: 0,
            endMs: 4000,
            text: 'Parágrafo extraído de artigo web.',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-art',
            sourceTitle: 'Artigo Local-First',
            canonicalUrl: 'https://blog.example.com/local-first',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Texto: Artigo Local-First'), findsOneWidget);
      expect(find.text('Trecho 1'), findsOneWidget);
      expect(find.text('-15s'), findsNothing);
      expect(find.text('Seguir reprodução'), findsNothing);
    },
  );

  testWidgets(
    'LibraryScreen exibe badge de tipo e oculta duração sintética para documentos e artigos',
    (tester) async {
      final api = FakeDestiladorApiClient(
        sources: const <SourceItem>[
          SourceItem(
            id: 's-doc',
            kind: 'document',
            title: 'Manual Local.pdf',
            language: 'pt-BR',
            durationMs: 12000,
            insightsCount: 3,
          ),
          SourceItem(
            id: 's-art',
            kind: 'article',
            title: 'Blog SQLite',
            language: 'pt-BR',
            durationMs: 45000,
            insightsCount: 2,
          ),
          SourceItem(
            id: 's-media',
            kind: 'media',
            title: 'Podcast Arquitetura',
            language: 'pt-BR',
            durationMs: 125000,
            insightsCount: 5,
          ),
          SourceItem(
            id: 's-sub',
            kind: 'subtitle',
            title: 'Palestra Legendada',
            language: 'pt-BR',
            durationMs: 65000,
            insightsCount: 1,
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

      expect(find.text('Documento'), findsOneWidget);
      expect(find.text('Artigo web'), findsOneWidget);
      expect(find.text('Áudio/Vídeo'), findsOneWidget);
      expect(find.text('Legenda'), findsOneWidget);

      expect(find.text('02:05'), findsOneWidget);
      expect(find.text('01:05'), findsOneWidget);
      expect(find.text('00:12'), findsNothing);
      expect(find.text('00:45'), findsNothing);
    },
  );

  testWidgets(
    'ResultScreen exibe Texto original, Trechos 1–10 e Trecho N para documentos e preserva mídia cronometrada',
    (tester) async {
      final docApi = _FakeReadingApi(
        transcripts: const <TranscriptInfo>[],
        segments: const <SegmentItem>[],
        insightsResponse: const SourceInsightsResponse(
          sourceId: 'src-doc',
          sourceKind: 'document',
          isTimed: false,
          items: <InsightItem>[
            InsightItem(
              id: 'ins-1',
              runId: 'run-1',
              lensKey: 'technical',
              title: 'SQLite WAL local',
              claim: 'Leituras concorrentes sem travar o cliente.',
              kind: 'finding',
              supportKind: 'direct',
              relevance: 3,
              status: 'valid',
              evidence: <EvidenceItem>[
                EvidenceItem(
                  segmentId: 'seg-2',
                  segmentOrdinal: 1,
                  sourceId: 'src-doc',
                  startMs: 1000,
                  endMs: 2000,
                  formattedRange: 'Trecho 2',
                  timestampPrecision: 'segment',
                  quote: 'O modo WAL habilita leituras concorrentes.',
                ),
              ],
            ),
          ],
          relevanceMap: <RelevanceBucket>[
            RelevanceBucket(
              windowStartMs: 1000,
              windowEndMs: 2000,
              formattedRange: 'Trechos 1–10',
              score: 3,
              normalizedScore: 1.0,
              insightCount: 1,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ResultScreen(
            readingApi: docApi,
            sourceId: 'src-doc',
            sourceTitle: 'Guia.pdf',
            sourceKind: 'document',
            onOpenEvidence: (_, _, _, _) {},
            onOpenTranscript: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Texto original'), findsOneWidget);
      expect(find.text('Transcrição'), findsNothing);
      expect(find.text('Trechos 1–10'), findsOneWidget);
      expect(find.text('Trecho 2'), findsOneWidget);
      expect(find.text('segment'), findsNothing);

      // Timed media keeps Transcrição and MM:SS labels
      final mediaApi = _FakeReadingApi(
        transcripts: const <TranscriptInfo>[],
        segments: const <SegmentItem>[],
        insightsResponse: const SourceInsightsResponse(
          sourceId: 'src-media',
          sourceKind: 'media',
          isTimed: true,
          items: <InsightItem>[
            InsightItem(
              id: 'ins-m1',
              runId: 'run-m1',
              lensKey: 'technical',
              title: 'Áudio real',
              claim: 'Timestamps reais preservados.',
              kind: 'finding',
              supportKind: 'direct',
              relevance: 3,
              status: 'valid',
              evidence: <EvidenceItem>[
                EvidenceItem(
                  segmentId: 'seg-m1',
                  segmentOrdinal: 0,
                  sourceId: 'src-media',
                  startMs: 10000,
                  endMs: 20000,
                  formattedRange: '00:10–00:20',
                  timestampPrecision: 'segment',
                  quote: 'Trecho cronometrado.',
                ),
              ],
            ),
          ],
          relevanceMap: <RelevanceBucket>[
            RelevanceBucket(
              windowStartMs: 0,
              windowEndMs: 60000,
              formattedRange: '00:00–01:00',
              score: 3,
              normalizedScore: 1.0,
              insightCount: 1,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ResultScreen(
            key: const ValueKey<String>('result-media'),
            readingApi: mediaApi,
            sourceId: 'src-media',
            sourceTitle: 'Podcast.mp3',
            sourceKind: 'media',
            onOpenEvidence: (_, _, _, _) {},
            onOpenTranscript: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Transcrição'), findsOneWidget);
      expect(find.text('Texto original'), findsNothing);
      expect(find.text('00:00–01:00'), findsOneWidget);
      expect(find.text('00:10–00:20'), findsOneWidget);
    },
  );

  testWidgets(
    'Acessibilidade 360x800 com TextScaler 2.0 sem overflow em modo texto',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = _FakeReadingApi(
        transcripts: const <TranscriptInfo>[
          TranscriptInfo(
            id: 'tr-doc',
            sourceId: 'src-doc',
            method: 'document_extract',
            language: 'pt-BR',
            sourceKind: 'document',
            isTimed: false,
          ),
        ],
        segments: const <SegmentItem>[
          SegmentItem(
            id: 'seg-0',
            transcriptId: 'tr-doc',
            ordinal: 0,
            startMs: 0,
            endMs: 1000,
            text: 'Texto de documento em tela pequena com fonte 2x.',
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
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-doc',
            sourceTitle: 'Guia.pdf',
            sourceKind: 'document',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Trecho 1'), findsOneWidget);
    },
  );
}
