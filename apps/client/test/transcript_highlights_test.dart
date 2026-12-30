import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/transcript/transcript_media_controller.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeMediaPlayer implements TranscriptMediaPlayer {
  final StreamController<Duration> _posController =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();

  bool playCalled = false;
  bool pauseCalled = false;
  double lastPlaybackRate = 1.0;
  Duration? lastSeekPosition;

  @override
  Stream<Duration> get onPositionChanged => _posController.stream;

  @override
  Stream<bool> get onPlayingChanged => _playingController.stream;

  @override
  Future<void> playBytes(
    Uint8List bytes, {
    Duration? position,
    double playbackRate = 1.0,
  }) async {
    playCalled = true;
    lastPlaybackRate = playbackRate;
    lastSeekPosition = position;
    _playingController.add(true);
  }

  @override
  Future<void> playFile(
    String filePath, {
    Duration? position,
    double playbackRate = 1.0,
  }) async {
    playCalled = true;
    lastPlaybackRate = playbackRate;
    lastSeekPosition = position;
    _playingController.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalled = true;
    _playingController.add(false);
  }

  @override
  Future<void> resume() async {
    _playingController.add(true);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeekPosition = position;
  }

  @override
  Future<void> setPlaybackRate(double rate) async {
    lastPlaybackRate = rate;
  }

  @override
  Future<void> dispose() async {
    await _posController.close();
    await _playingController.close();
  }
}

class _HighlightFakeApi implements DestiladorReadingApi {
  _HighlightFakeApi({List<HighlightItem>? initialHighlights, this.mediaBytes})
    : highlights = List<HighlightItem>.from(
        initialHighlights ?? const <HighlightItem>[],
      );

  final List<HighlightItem> highlights;
  final List<int>? mediaBytes;
  int _nextId = 1;

  @override
  Future<bool> hasSourceMedia(String sourceId) async =>
      mediaBytes != null && mediaBytes!.isNotEmpty;

  @override
  Future<File?> downloadSourceMediaToFile(
    String sourceId,
    File destination,
  ) async {
    if (mediaBytes == null || mediaBytes!.isEmpty) return null;
    destination.writeAsBytesSync(mediaBytes!, flush: true);
    return destination;
  }

  @override
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

  final List<SegmentItem> segments = const <SegmentItem>[
    SegmentItem(
      id: 'seg-1',
      transcriptId: 'tr-1',
      ordinal: 0,
      startMs: 0,
      endMs: 14000,
      text: 'Introdução sobre arquitetura local.',
    ),
    SegmentItem(
      id: 'seg-2',
      transcriptId: 'tr-1',
      ordinal: 1,
      startMs: 15000,
      endMs: 28000,
      text: 'Execute pytest -q antes de publicar.',
    ),
    SegmentItem(
      id: 'seg-3',
      transcriptId: 'tr-1',
      ordinal: 2,
      startMs: 30000,
      endMs: 45000,
      text: 'Encerramento e próximos passos.',
    ),
  ];

  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async {
    return SourceInsightsResponse(
      sourceId: sourceId,
      items: const <InsightItem>[],
      relevanceMap: const <RelevanceBucket>[],
    );
  }

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      const <TranscriptInfo>[
        TranscriptInfo(
          id: 'tr-1',
          sourceId: 'src-1',
          method: 'asr',
          language: 'pt-BR',
          durationMs: 45000,
        ),
      ];

  @override
  Future<List<SegmentItem>> listSegments(
    String transcriptId, {
    String? q,
    int? fromMs,
    int? toMs,
  }) async {
    final trimmed = q?.trim().toLowerCase() ?? '';
    if (trimmed.isEmpty) return segments;
    return segments
        .where((s) => s.text.toLowerCase().contains(trimmed))
        .toList(growable: false);
  }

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
      List<HighlightItem>.unmodifiable(highlights);

  @override
  Future<HighlightItem> createHighlight(
    String sourceId, {
    required String segmentId,
    String? note,
    String? quote,
  }) async {
    final seg = segments.firstWhere((s) => s.id == segmentId);
    final item = HighlightItem(
      id: 'hl-${_nextId++}',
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
    highlights.add(item);
    return item;
  }

  @override
  Future<HighlightItem> updateHighlight(
    String highlightId, {
    String? note,
  }) async {
    final idx = highlights.indexWhere((h) => h.id == highlightId);
    final current = highlights[idx];
    final cleanedNote = note?.trim();
    final updated = HighlightItem(
      id: current.id,
      sourceId: current.sourceId,
      transcriptId: current.transcriptId,
      sourceTitle: current.sourceTitle,
      segmentId: current.segmentId,
      startMs: current.startMs,
      endMs: current.endMs,
      formattedRange: current.formattedRange,
      quote: current.quote,
      note: (cleanedNote != null && cleanedNote.isNotEmpty)
          ? cleanedNote
          : null,
      reviewStatus: current.reviewStatus,
      reviewCount: current.reviewCount,
      lastReviewedAt: current.lastReviewedAt,
      nextReviewAt: current.nextReviewAt,
      createdAt: current.createdAt,
    );
    highlights[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteHighlight(String highlightId) async {
    highlights.removeWhere((h) => h.id == highlightId);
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
  Future<List<int>?> fetchSourceMediaBytes(String sourceId) async => mediaBytes;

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
  Future<void> revokeSession(String sessionId) => throw UnimplementedError();

  @override
  Future<PairingCodeInfo> createPairingCode() => throw UnimplementedError();
}

void main() {
  testWidgets(
    'Tela 06: destacar trecho em 1 toque, destacar com nota, pular para destaque e remover',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1024, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = _HighlightFakeApi();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Aula de Arquitetura',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1-tap highlight on seg-2
      await tester.tap(find.byKey(const Key('highlight-toggle-seg-2')));
      await tester.pumpAndSettle();

      expect(api.highlights, hasLength(1));
      expect(api.highlights.first.segmentId, 'seg-2');
      expect(find.text('DESTAQUE'), findsOneWidget);
      expect(
        find.byKey(const Key('transcript-highlights-strip')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('highlight-chip-hl-1')), findsOneWidget);

      // Highlight seg-1 with optional note
      await tester.tap(find.byKey(const Key('highlight-note-seg-1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('highlight-note-input')),
        'Revisar conceito base',
      );
      await tester.tap(find.byKey(const Key('highlight-note-save')));
      await tester.pumpAndSettle();

      expect(api.highlights, hasLength(2));
      expect(find.text('Nota: Revisar conceito base'), findsOneWidget);

      // Jump to saved highlight chip
      await tester.tap(find.byKey(const Key('highlight-chip-hl-1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('00:15'), findsWidgets);

      // Remove highlight from seg-2 (with confirmation dialog)
      await tester.tap(find.byKey(const Key('highlight-toggle-seg-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('destructive_confirm_accept')));
      await tester.pumpAndSettle();
      expect(api.highlights, hasLength(1));
      expect(find.byKey(const Key('highlight-chip-hl-1')), findsNothing);
    },
  );

  testWidgets(
    'Tela 06: botões -15s e +15s atualizam timestamp com clamp e navegam sem mídia local',
    (WidgetTester tester) async {
      final api = _HighlightFakeApi();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Sem mídia local',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Sem mídia local, controles de velocidade não aparecem
      expect(find.byKey(const Key('transcript-media-controls')), findsNothing);

      // +15s a partir de 00:00 -> 00:15 (seg-2)
      await tester.tap(find.byKey(const Key('transcript-skip-forward-15s')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tempo 00:15 localizado'), findsOneWidget);

      // +15s novamente -> 00:30 (seg-3)
      await tester.tap(find.byKey(const Key('transcript-skip-forward-15s')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tempo 00:30 localizado'), findsOneWidget);

      // -15s -> volta para 00:15
      await tester.tap(find.byKey(const Key('transcript-skip-back-15s')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tempo 00:15 localizado'), findsOneWidget);

      // -15s duas vezes faz clamp em 00:00
      await tester.tap(find.byKey(const Key('transcript-skip-back-15s')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('transcript-skip-back-15s')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tempo 00:00 localizado'), findsOneWidget);
    },
  );

  testWidgets(
    'Tela 06: com mídia local retida exibe controles de reprodução e velocidade (1.0x-2.0x)',
    (WidgetTester tester) async {
      final api = _HighlightFakeApi(mediaBytes: <int>[1, 2, 3, 4]);
      final player = _FakeMediaPlayer();
      addTearDown(player.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Com mídia local',
            mediaPlayer: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('transcript-media-play-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('transcript-details-panel')), findsNothing);

      await tester.tap(find.byKey(const Key('transcript-details-toggle')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('transcript-media-controls')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('transcript-speed-1.0x')), findsOneWidget);
      expect(find.byKey(const Key('transcript-speed-1.25x')), findsOneWidget);
      expect(find.byKey(const Key('transcript-speed-1.5x')), findsOneWidget);
      expect(find.byKey(const Key('transcript-speed-2.0x')), findsOneWidget);

      await tester.tap(find.byKey(const Key('transcript-speed-1.5x')));
      await tester.pumpAndSettle();
      expect(player.lastPlaybackRate, 1.5);

      await tester.tap(find.byKey(const Key('transcript-media-play-toggle')));
      await tester.pumpAndSettle();
      expect(player.playCalled, isTrue);
      expect(player.lastPlaybackRate, 1.5);
    },
  );

  testWidgets(
    'Tela 05: destaques salvos aparecem nas anotações pessoais e invocam onOpenEvidence ao tocar',
    (WidgetTester tester) async {
      final api = _HighlightFakeApi(
        initialHighlights: const <HighlightItem>[
          HighlightItem(
            id: 'hl-99',
            sourceId: 'src-1',
            transcriptId: 'tr-1',
            segmentId: 'seg-2',
            startMs: 15000,
            endMs: 28000,
            formattedRange: '00:15–00:28',
            quote: 'Execute pytest -q antes de publicar.',
            note: 'Comando essencial',
            createdAt: '2026-12-25T10:00:00Z',
          ),
        ],
      );

      String? openedSourceId;
      String? openedSegmentId;
      int? openedStartMs;
      int? openedEndMs;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: ResultScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Aula de Arquitetura',
            onOpenEvidence: (srcId, segId, startMs, endMs) {
              openedSourceId = srcId;
              openedSegmentId = segId;
              openedStartMs = startMs;
              openedEndMs = endMs;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final jumpFinder = find.byKey(const Key('result-highlight-jump-hl-99'));
      await tester.ensureVisible(jumpFinder);
      await tester.pumpAndSettle();

      expect(find.text('Destaques salvos (1)'), findsOneWidget);
      expect(find.text('00:15–00:28'), findsOneWidget);
      expect(find.text('Comando essencial'), findsOneWidget);

      await tester.tap(jumpFinder);
      await tester.pumpAndSettle();

      expect(openedSourceId, 'src-1');
      expect(openedSegmentId, 'seg-2');
      expect(openedStartMs, 15000);
      expect(openedEndMs, 28000);
    },
  );

  testWidgets(
    'Acessibilidade: Tela 06 e Tela 05 com destaques e controles de mídia sem overflow em 360x800 200%',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final api = _HighlightFakeApi(
        mediaBytes: <int>[1, 2, 3, 4],
        initialHighlights: const <HighlightItem>[
          HighlightItem(
            id: 'hl-a11y',
            sourceId: 'src-1',
            transcriptId: 'tr-1',
            segmentId: 'seg-2',
            startMs: 15000,
            endMs: 28000,
            formattedRange: '00:15–00:28',
            quote: 'Execute pytest -q antes de publicar.',
            note: 'Nota acessível',
            createdAt: '2026-12-25T10:00:00Z',
          ),
        ],
      );
      final player = _FakeMediaPlayer();
      addTearDown(player.dispose);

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
            sourceId: 'src-1',
            sourceTitle: 'Acessibilidade Tela 06',
            mediaPlayer: player,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: ResultScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Acessibilidade Tela 05',
            onOpenEvidence: (_, _, _, _) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Tela 06: editar nota em destaque salvo preserva revisão via PATCH e exibe SnackBar',
    (WidgetTester tester) async {
      final api = _HighlightFakeApi(
        initialHighlights: const <HighlightItem>[
          HighlightItem(
            id: 'hl-edit-1',
            sourceId: 'src-1',
            transcriptId: 'tr-1',
            segmentId: 'seg-2',
            startMs: 15000,
            endMs: 28000,
            formattedRange: '00:15–00:28',
            quote: 'Execute pytest -q antes de publicar.',
            note: 'Nota inicial',
            reviewStatus: 'reviewed',
            reviewCount: 4,
            createdAt: '2026-12-25T10:00:00Z',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Edição de Nota',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('highlight-edit-note-seg-2')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('highlight-note-input')),
        'Nota atualizada com segurança',
      );
      await tester.tap(find.byKey(const Key('highlight-note-save')));
      await tester.pumpAndSettle();

      expect(api.highlights.single.id, 'hl-edit-1');
      expect(api.highlights.single.note, 'Nota atualizada com segurança');
      expect(api.highlights.single.reviewCount, 4);
      expect(api.highlights.single.reviewStatus, 'reviewed');
      expect(find.text('Nota: Nota atualizada com segurança'), findsOneWidget);
      expect(
        find.text('Nota atualizada sem perder o histórico de revisão.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Tela 06: ticks de reprodução respeitam foco no campo de tempo manual e busca vazia oferece limpar',
    (WidgetTester tester) async {
      final api = _HighlightFakeApi(mediaBytes: <int>[1, 2, 3, 4]);
      final player = _FakeMediaPlayer();
      addTearDown(player.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: TranscriptScreen(
            readingApi: api,
            sourceId: 'src-1',
            sourceTitle: 'Playback e Busca',
            mediaPlayer: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expande detalhes e foca o campo de tempo manual
      await tester.tap(find.byKey(const Key('transcript-details-toggle')));
      await tester.pumpAndSettle();
      final seekField = find.byKey(const Key('transcript-manual-seek-field'));
      await tester.tap(seekField);
      await tester.enterText(seekField, '00:42');
      await tester.pump();

      // Tick de reprodução não sobrescreve campo focado
      player._posController.add(const Duration(seconds: 20));
      await tester.pump();
      expect(tester.widget<TextField>(seekField).controller?.text, '00:42');

      // Busca sem resultados exibe mensagem específica e botão Limpar busca
      await tester.enterText(
        find.byKey(const Key('transcript-search-field')),
        'termo_inexistente',
      );
      await tester.tap(find.byKey(const Key('transcript-search-submit')));
      await tester.pumpAndSettle();
      expect(
        find.text('Nenhum trecho encontrado para "termo_inexistente".'),
        findsOneWidget,
      );
      final clearEmptyBtn = find.byKey(
        const Key('transcript_clear_search_empty_button'),
      );
      await tester.ensureVisible(clearEmptyBtn);
      await tester.tap(clearEmptyBtn);
      await tester.pumpAndSettle();
      expect(find.text('Introdução sobre arquitetura local.'), findsOneWidget);
    },
  );
}
