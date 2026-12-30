import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/export/export_screen.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:destilador_client/features/lenses/lenses_screen.dart';
import 'package:destilador_client/features/library/library_screen.dart';
import 'package:destilador_client/features/processing/processing_screen.dart';
import 'package:destilador_client/features/qa/qa_screen.dart';
import 'package:destilador_client/features/result/result_screen.dart';
import 'package:destilador_client/features/search/search_screen.dart';
import 'package:destilador_client/features/settings/settings_screen.dart';
import 'package:destilador_client/features/transcript/transcript_screen.dart';
import 'package:destilador_client/shared/actionable_empty_state.dart';
import 'package:destilador_client/shared/destructive_confirm_dialog.dart';
import 'package:destilador_client/shared/inline_error_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

double _linearizeChannel(double c) {
  return c <= 0.03928
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

double _relativeLuminance(Color color) {
  final r = _linearizeChannel(color.r);
  final g = _linearizeChannel(color.g);
  final b = _linearizeChannel(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

double _contrastRatio(Color a, Color b) {
  final l1 = _relativeLuminance(a);
  final l2 = _relativeLuminance(b);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

class _Ac21FakeApi implements DestiladorApiClient, DestiladorJobEventsApi {
  _Ac21FakeApi({
    this.healthError,
    this.jobResponses = const <JobStatus>[],
    this.sseStream,
    this.failSse = false,
  });

  final List<SourceItem> sources = _defaultSources;
  final List<LensItem> lenses = _defaultLenses;

  static const List<SourceItem> _defaultSources = <SourceItem>[
    SourceItem(
      id: 'src-1',
      kind: 'youtube',
      title: 'Arquitetura Local-First e Acessibilidade WCAG',
      status: 'ready',
      language: 'pt-BR',
      durationMs: 2450000,
    ),
    SourceItem(
      id: 'src-2',
      kind: 'audio',
      title: 'Notas de Engenharia de Áudio',
      status: 'ready',
      language: 'pt-BR',
      durationMs: 1200000,
    ),
  ];

  static const List<LensItem> _defaultLenses = <LensItem>[
    LensItem(
      id: 'lens-tech',
      key: 'tecnica',
      title: 'Técnica',
      description: 'Arquitetura, decisões técnicas e restrições.',
      prompt: 'Extrair decisões técnicas.',
    ),
    LensItem(
      id: 'lens-crit',
      key: 'critica',
      title: 'Crítica',
      description: 'Riscos, premissas implícitas e lacunas.',
      prompt: 'Extrair riscos e lacunas.',
    ),
  ];

  Object? healthError;
  final List<JobStatus> jobResponses;
  final Stream<JobStatus>? sseStream;
  final bool failSse;

  int healthCalls = 0;
  int getJobCalls = 0;
  final List<({String sourceId, List<String> lensIds, bool reuseTranscript})>
  distillCalls =
      <({String sourceId, List<String> lensIds, bool reuseTranscript})>[];

  @override
  Future<Map<String, dynamic>> health() async {
    healthCalls += 1;
    if (healthError != null) {
      throw healthError!;
    }
    return <String, dynamic>{'status': 'ok'};
  }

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
  Future<JobStatus> getJob(String jobId) async {
    final idx = getJobCalls < jobResponses.length
        ? getJobCalls
        : jobResponses.length - 1;
    getJobCalls += 1;
    if (jobResponses.isEmpty) {
      return JobStatus(
        jobId: jobId,
        sourceId: 'src-1',
        state: 'succeeded',
        stage: 'done',
        workDone: 4,
        workTotal: 4,
      );
    }
    return jobResponses[idx];
  }

  @override
  Stream<JobStatus> watchJobEvents(
    String jobId, {
    String? lastEventId,
    bool follow = true,
  }) {
    if (failSse) {
      return Stream<JobStatus>.error(
        const ApiException(503, 'SSE_UNAVAILABLE', 'Stream SSE indisponível.'),
      );
    }
    return sseStream ?? const Stream<JobStatus>.empty();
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
    distillCalls.add((
      sourceId: sourceId,
      lensIds: List<String>.from(lensIds),
      reuseTranscript: reuseTranscript,
    ));
    return JobStatus(
      jobId: 'job-retry-${distillCalls.length}',
      sourceId: sourceId,
      state: 'queued',
      stage: 'queued',
    );
  }

  @override
  Future<JobStatus> cancelJob(String jobId) async => JobStatus(
    jobId: jobId,
    sourceId: 'src-1',
    state: 'canceled',
    stage: 'done',
  );

  @override
  Future<JobStatus> retryJob(String jobId) async => JobStatus(
    jobId: '$jobId-retry',
    sourceId: 'src-1',
    state: 'queued',
    stage: 'queued',
  );

  @override
  Future<void> deleteSource(String sourceId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Ac21FakeReadingApi implements DestiladorReadingApi {
  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async => SourceInsightsResponse.fromJson(<String, dynamic>{
    'source_id': sourceId,
    'items': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'ins-1',
        'run_id': 'run-1',
        'lens_key': 'tecnica',
        'title': 'Contraste de bordas interativas',
        'claim': 'Bordas de controles devem atingir pelo menos 3:1.',
        'kind': 'fact',
        'support_kind': 'direct',
        'relevance': 3,
        'status': 'valid',
        'evidence': <Map<String, dynamic>>[
          <String, dynamic>{
            'segment_id': 'seg-1',
            'source_id': sourceId,
            'start_ms': 60000,
            'end_ms': 72000,
            'formatted_range': '01:00–01:12',
            'timestamp_precision': 'segment',
            'quote': 'Bordas de controles devem atingir 3:1.',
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
        'score': 3,
      },
    ],
  });

  @override
  Future<List<TranscriptInfo>> listTranscripts(String sourceId) async =>
      <TranscriptInfo>[
        TranscriptInfo(
          id: 'tr-1',
          sourceId: sourceId,
          method: 'whisper',
          language: 'pt-BR',
          durationMs: 120000,
          modelName: 'medium',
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
      startMs: 60000,
      endMs: 72000,
      text: 'Bordas de controles devem atingir pelo menos 3:1.',
    ),
  ];

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async => const <NoteItem>[];

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async =>
      const <HighlightItem>[];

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
  }) async => SearchResponse.fromJson(<String, dynamic>{
    'query': query,
    'mode': 'fts5',
    'hits': const <Map<String, dynamic>>[],
  });

  @override
  Future<List<QaSessionSummary>> listQaSessions({
    int limit = 20,
    int offset = 0,
  }) async => const <QaSessionSummary>[];

  @override
  Future<Map<String, dynamic>> getSettings() async => <String, dynamic>{
    'llm_profile': 'local_ollama',
    'whisper_model': 'medium',
    'data_dir': '/tmp/destilador',
    'pairing_required': false,
    'hybrid_search_enabled': false,
  };

  @override
  Future<List<BackupInfo>> listBackups() async => const <BackupInfo>[];

  @override
  Future<List<SessionRecord>> listSessions() async => const <SessionRecord>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapViewport({
  required Widget child,
  required Size size,
  required double textScale,
  EdgeInsets viewInsets = EdgeInsets.zero,
  ThemeData? theme,
}) {
  return MaterialApp(
    theme: theme ?? buildDestiladorTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
        viewInsets: viewInsets,
      ),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('WCAG 2.1 AA Themes & Focus Tokens', () {
    test('dark palette tokens match approved WCAG 2.1 AA values', () {
      expect(DestiladorColors.bg, const Color(0xFF101713));
      expect(DestiladorColors.surface, const Color(0xFF202B24));
      expect(DestiladorColors.border, const Color(0xFF6F8B78));
      expect(DestiladorColors.divider, const Color(0xFF34463A));
      expect(DestiladorColors.focusRing, const Color(0xFFF2D06B));
      expect(DestiladorColors.focusHalo, const Color(0xFF101713));
      expect(
        _contrastRatio(DestiladorColors.border, DestiladorColors.bg),
        greaterThanOrEqualTo(4.8),
      );
      expect(
        _contrastRatio(DestiladorColors.border, DestiladorColors.surface),
        greaterThanOrEqualTo(3.9),
      );
    });

    test(
      'all 4 themes satisfy WCAG 2.1 AA text (>=4.5:1) and UI (>=3.0:1)',
      () {
        final themes = <String, ThemeData>{
          'dark': buildDestiladorTheme(),
          'light': buildDestiladorLightTheme(),
          'highContrastDark': buildDestiladorHighContrastDarkTheme(),
          'highContrastLight': buildDestiladorHighContrastLightTheme(),
        };

        for (final entry in themes.entries) {
          final name = entry.key;
          final palette = entry.value.extension<DestiladorThemeColors>()!;

          expect(
            _contrastRatio(palette.text, palette.bg),
            greaterThanOrEqualTo(4.5),
            reason: '$name text on bg',
          );
          expect(
            _contrastRatio(palette.text, palette.surface),
            greaterThanOrEqualTo(4.5),
            reason: '$name text on surface',
          );
          expect(
            _contrastRatio(palette.textSecondary, palette.bg),
            greaterThanOrEqualTo(4.5),
            reason: '$name textSecondary on bg',
          );
          expect(
            _contrastRatio(palette.textSecondary, palette.surface),
            greaterThanOrEqualTo(4.5),
            reason: '$name textSecondary on surface',
          );
          expect(
            _contrastRatio(palette.onAction, palette.action),
            greaterThanOrEqualTo(4.5),
            reason: '$name onAction on action',
          );

          expect(
            _contrastRatio(palette.border, palette.bg),
            greaterThanOrEqualTo(3.0),
            reason: '$name interactive border on bg',
          );
          expect(
            _contrastRatio(palette.border, palette.surface),
            greaterThanOrEqualTo(3.0),
            reason: '$name interactive border on surface',
          );
          expect(
            _contrastRatio(palette.focusRing, palette.focusHalo),
            greaterThanOrEqualTo(3.0),
            reason: '$name focusRing on focusHalo',
          );
          expect(
            _contrastRatio(palette.focusRing, palette.bg),
            greaterThanOrEqualTo(3.0),
            reason: '$name focusRing on bg',
          );
          expect(
            _contrastRatio(palette.focusRing, palette.surface),
            greaterThanOrEqualTo(3.0),
            reason: '$name focusRing on surface',
          );

          final isHighContrast = name.startsWith('highContrast');
          final minTextRatio = isHighContrast ? 7.0 : 4.5;

          expect(
            _contrastRatio(palette.text, palette.bg),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name primary text on bg',
          );
          expect(
            _contrastRatio(palette.text, palette.surface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name primary text on surface',
          );
          expect(
            _contrastRatio(palette.text, palette.surfaceLow),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name text on surfaceLow',
          );
          expect(
            _contrastRatio(palette.text, palette.surfaceHigh),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name text on surfaceHigh',
          );
          expect(
            _contrastRatio(palette.danger, palette.dangerSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name danger on dangerSurface',
          );
          expect(
            _contrastRatio(palette.text, palette.dangerSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name text on dangerSurface',
          );
          expect(
            _contrastRatio(palette.warning, palette.warningSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name warning on warningSurface',
          );
          expect(
            _contrastRatio(palette.text, palette.warningSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name text on warningSurface',
          );
          expect(
            _contrastRatio(palette.action, palette.accentSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name action on accentSurface',
          );
          expect(
            _contrastRatio(palette.text, palette.accentSurface),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name text on accentSurface',
          );
          expect(
            _contrastRatio(palette.onDanger, palette.danger),
            greaterThanOrEqualTo(minTextRatio),
            reason: '$name onDanger on danger',
          );
        }
      },
    );

    test('static guard: no DestiladorColors or hardcoded Color(0xFF...) outside core/theme.dart', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final forbiddenPattern = RegExp(
        r'DestiladorColors\.|Color\(0xFF[0-9A-Fa-f]{6}\)',
      );
      final violations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalizedPath = entity.path.replaceAll('\\', '/');
        if (normalizedPath.endsWith('lib/core/theme.dart')) continue;

        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (forbiddenPattern.hasMatch(lines[i])) {
            violations.add('$normalizedPath:${i + 1}: ${lines[i].trim()}');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'All UI widgets must use DestiladorThemeColors.of(context):\n'
            '${violations.join('\n')}',
      );
    });

    testWidgets(
      'shared primitives and key screens render themed surfaces in Light and High-Contrast modes',
      (tester) async {
        final palettesByTheme = <String, ThemeData>{
          'light': buildDestiladorLightTheme(),
          'highContrastLight': buildDestiladorHighContrastLightTheme(),
          'highContrastDark': buildDestiladorHighContrastDarkTheme(),
        };

        for (final entry in palettesByTheme.entries) {
          final themeName = entry.key;
          final theme = entry.value;
          final expected = theme.extension<DestiladorThemeColors>()!;

          // 1. InlineErrorBanner
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationDuration: Duration.zero,
              home: Scaffold(
                body: InlineErrorBanner(
                  message: 'Falha ao carregar dados',
                  onRetry: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final bannerContainer = tester.widget<Container>(
            find.byType(Container).first,
          );
          final bannerDecoration = bannerContainer.decoration! as BoxDecoration;
          expect(
            bannerDecoration.color,
            expected.dangerSurface,
            reason: '$themeName InlineErrorBanner surface',
          );
          expect(
            (bannerDecoration.border! as Border).top.color,
            expected.danger,
            reason: '$themeName InlineErrorBanner border',
          );

          // 2. ActionableEmptyState
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationDuration: Duration.zero,
              home: const Scaffold(
                body: ActionableEmptyState(
                  icon: Icons.inbox_outlined,
                  title: 'Nada por aqui',
                  message: 'Adicione conteúdo para começar.',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final emptyContainer = tester.widget<Container>(
            find.byType(Container).first,
          );
          final emptyDecoration = emptyContainer.decoration! as BoxDecoration;
          expect(
            emptyDecoration.color,
            expected.surface,
            reason: '$themeName ActionableEmptyState surface',
          );
          expect(
            (emptyDecoration.border! as Border).top.color,
            expected.border,
            reason: '$themeName ActionableEmptyState border',
          );

          // 3. DestructiveConfirmDialog
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      showDestructiveConfirmDialog(
                        context,
                        title: 'Excluir item?',
                        itemLabel: 'Item A',
                        message: 'Ação irreversível.',
                        confirmLabel: 'Excluir',
                      );
                    },
                    child: const Text('Abrir'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Abrir'));
          await tester.pumpAndSettle();
          final confirmButton = tester.widget<FilledButton>(
            find.byKey(const Key('destructive_confirm_accept')),
          );
          expect(
            confirmButton.style?.backgroundColor?.resolve(<WidgetState>{}),
            expected.danger,
            reason: '$themeName DestructiveConfirmDialog confirm background',
          );
          expect(
            confirmButton.style?.foregroundColor?.resolve(<WidgetState>{}),
            expected.onDanger,
            reason: '$themeName DestructiveConfirmDialog confirm foreground',
          );
          await tester.tap(find.byKey(const Key('destructive_confirm_cancel')));
          await tester.pumpAndSettle();

          // 4. SettingsScreen uses themed surface cards
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: SettingsScreen(
                  apiClient: _Ac21FakeApi(),
                  readingApi: _Ac21FakeReadingApi(),
                  stateStore: MemoryClientStateStore(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byWidgetPredicate(
              (w) => w is Material && w.color == expected.surface,
            ),
            findsWidgets,
            reason: '$themeName SettingsScreen section card surface',
          );

          // 5. QaScreen renders themed surfaces cleanly
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: QaScreen(
                  apiClient: _Ac21FakeApi(),
                  readingApi: _Ac21FakeReadingApi(),
                  onOpenReference: (_, _, _, _, _) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 6. LibraryScreen renders cleanly in theme
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: LibraryScreen(
                  apiClient: _Ac21FakeApi(
                    healthError: const ApiException(
                      503,
                      'unavailable',
                      'Offline',
                    ),
                  ),
                  onNewContent: () {},
                  onOpenSource: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      },
    );

    test(
      'FileClientStateStore persists theme_mode without writing secrets',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'destilador_theme_store_',
        );
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final stateFile = File('${tempDir.path}/client_state.json');
        final store = FileClientStateStore(
          file: stateFile,
          tokenStore: MemoryTokenStore(),
        );

        expect(await store.loadThemeMode(), isNull);

        await store.saveThemeMode('light');
        expect(await store.loadThemeMode(), 'light');

        final rawJson =
            jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
        expect(rawJson['theme_mode'], 'light');
        expect(rawJson.containsKey('token'), isFalse);

        await store.saveThemeMode('system');
        expect(await store.loadThemeMode(), 'system');

        // Unrecognized value in disk file is still readable as raw string and
        // safely ignored by DestiladorApp (which falls back to ThemeMode.dark).
        await store.saveThemeMode(null);
        expect(await store.loadThemeMode(), isNull);
      },
    );

    testWidgets(
      'DestiladorApp persists and restores ThemeMode across restarts and falls back safely',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = MemoryClientStateStore();

        // First launch: default dark -> cycle to light -> persisted
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey<String>('launch-1'),
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: store,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark,
        );

        await tester.tap(find.byKey(const Key('shell_theme_toggle_button')));
        await tester.pumpAndSettle();
        expect(await store.loadThemeMode(), 'light');

        // Second launch (fresh State, same store): restores ThemeMode.light
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey<String>('launch-2'),
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: store,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.light,
        );
        expect(find.text('Tema: Claro'), findsOneWidget);

        // Cycle to system and verify restore on third launch
        await tester.tap(find.byKey(const Key('shell_theme_toggle_button')));
        await tester.pumpAndSettle();
        expect(await store.loadThemeMode(), 'system');

        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey<String>('launch-3'),
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: store,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.system,
        );
        expect(find.text('Tema: Sistema'), findsOneWidget);

        // Unrecognized persisted value falls back safely to ThemeMode.dark
        await store.saveThemeMode('unknown_theme_value');
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey<String>('launch-4'),
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: store,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark,
        );
        expect(find.text('Tema: Escuro'), findsOneWidget);
      },
    );

    testWidgets(
      'DestiladorApp wires all 4 MaterialApp theme slots and cycles theme',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();

        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(app.theme, isNotNull);
        expect(app.darkTheme, isNotNull);
        expect(app.highContrastTheme, isNotNull);
        expect(app.highContrastDarkTheme, isNotNull);
        expect(app.themeMode, ThemeMode.dark);

        expect(find.text('Tema: Escuro'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell_theme_toggle_button')));
        await tester.pumpAndSettle();
        expect(find.text('Tema: Claro'), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell_theme_toggle_button')));
        await tester.pumpAndSettle();
        expect(find.text('Tema: Sistema'), findsOneWidget);
      },
    );
  });

  group('Three-Tier Adaptive Shell, Shortcuts & Live Reachability', () {
    testWidgets(
      'Desktop 1280x800 supports manual collapse/expand and pinned + Novo conteúdo',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell_navigation_rail')), findsOneWidget);
        expect(
          find.byKey(const Key('rail_new_content_button')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('desktop_list_column')), findsOneWidget);

        await tester.tap(find.byKey(const Key('desktop_toggle_list_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_list_column')), findsNothing);
        expect(
          find.byKey(const Key('desktop_toggle_list_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('rail_new_content_button')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('desktop_toggle_list_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_list_column')), findsOneWidget);
      },
    );

    testWidgets(
      'Desktop 1100x800 auto-collapses list column at 1.5x textScale',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 800));
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell_navigation_rail')), findsOneWidget);
        expect(find.byKey(const Key('desktop_list_column')), findsNothing);
        expect(
          find.byKey(const Key('desktop_toggle_list_button')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Tablet 768x1024 shows NavigationRail, full-width pane, and toggleable list Drawer',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(768, 1024));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell_navigation_rail')), findsOneWidget);
        expect(find.byKey(const Key('tablet_reading_pane')), findsOneWidget);
        expect(find.byKey(const Key('tablet_list_drawer')), findsNothing);

        await tester.tap(
          find.byKey(const Key('tablet_toggle_list_drawer_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tablet_list_drawer')), findsOneWidget);

        await tester.tap(find.byKey(const Key('tablet_close_drawer_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tablet_list_drawer')), findsNothing);
      },
    );

    testWidgets(
      'Global modifier-key shortcuts navigate tabs, focus search, toggle list, and close panel',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          DestiladorApp(
            apiClient: _Ac21FakeApi(),
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();

        // Ctrl+K -> switches to Search and focuses search_query_field
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('search_query_field')), findsOneWidget);

        // Ctrl+B -> collapses desktop list column
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_list_column')), findsNothing);

        // Ctrl+N -> opens Import panel
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('Importar'), findsWidgets);

        // Escape -> closes active panel
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ImportScreen), findsNothing);
      },
    );

    testWidgets(
      'Paired host bar reports online, offline, and 401 revoked states in liveRegion',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final offlineApi = _Ac21FakeApi(
          healthError: Exception('Connection refused'),
        );
        await tester.pumpWidget(
          DestiladorApp(
            apiClient: offlineApi,
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Sem conexão ao motor'), findsOneWidget);
        expect(
          find.byKey(const Key('shell_retry_reachability_button')),
          findsOneWidget,
        );
        final liveRegion = tester.widget<Semantics>(
          find.byKey(const Key('shell_host_reachability_live_region')),
        );
        expect(liveRegion.properties.liveRegion, isTrue);

        // Retry transitions to online
        offlineApi.healthError = null;
        await tester.tap(
          find.byKey(const Key('shell_retry_reachability_button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Motor conectado'), findsOneWidget);

        // 401 Revoked pairing state
        final revokedApi = _Ac21FakeApi(
          healthError: const ApiException(
            401,
            'UNAUTHORIZED',
            'Token revogado',
          ),
        );
        await tester.pumpWidget(
          DestiladorApp(
            key: const ValueKey<String>('revoked-app'),
            apiClient: revokedApi,
            readingApi: _Ac21FakeReadingApi(),
            stateStore: MemoryClientStateStore(),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Pareamento revogado (401)'),
          findsOneWidget,
        );
        expect(find.text('Parear novamente'), findsOneWidget);
      },
    );
  });

  group('SSE Streaming, Polling Fallback, Per-Lens Retry & Live Regions', () {
    testWidgets(
      'ProcessingScreen consumes SSE stream and announces updates in liveRegion',
      (tester) async {
        final controller = StreamController<JobStatus>();
        addTearDown(controller.close);
        final api = _Ac21FakeApi(sseStream: controller.stream);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: Scaffold(
              body: ProcessingScreen(
                api: api,
                jobId: 'job-sse-1',
                stateStore: MemoryClientStateStore(),
                onOpenResult: () {},
              ),
            ),
          ),
        );
        await tester.pump();

        controller.add(
          const JobStatus(
            jobId: 'job-sse-1',
            sourceId: 'src-1',
            state: 'running',
            stage: 'extracting',
            workDone: 2,
            workTotal: 4,
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Tempo real'), findsOneWidget);
        expect(find.text('Atualização ao vivo (SSE)'), findsNothing);
        final live = tester.widget<Semantics>(
          find.byKey(const Key('job_state_live_region')),
        );
        expect(live.properties.liveRegion, isTrue);

        controller.add(
          const JobStatus(
            jobId: 'job-sse-1',
            sourceId: 'src-1',
            state: 'succeeded',
            stage: 'done',
            workDone: 4,
            workTotal: 4,
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('job_succeeded_banner')), findsOneWidget);
      },
    );

    testWidgets(
      'ProcessingScreen falls back to polling when SSE fails and offers per-lens retry in partial state',
      (tester) async {
        final api = _Ac21FakeApi(
          failSse: true,
          jobResponses: const <JobStatus>[
            JobStatus(
              jobId: 'job-partial-1',
              sourceId: 'src-1',
              state: 'partial',
              stage: 'done',
              workDone: 3,
              workTotal: 4,
              canRetry: true,
              failedLensIds: <String>['lens-crit'],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildDestiladorTheme(),
            home: Scaffold(
              body: ProcessingScreen(
                api: api,
                jobId: 'job-partial-1',
                stateStore: MemoryClientStateStore(),
                onOpenResult: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Atualização periódica'), findsOneWidget);
        expect(find.text('Polling (fallback)'), findsNothing);
        expect(
          find.byKey(const Key('job_sse_fallback_banner')),
          findsOneWidget,
        );
        final fallbackLiveFinder = find.ancestor(
          of: find.byKey(const Key('job_sse_fallback_banner')),
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        );
        expect(fallbackLiveFinder, findsOneWidget);

        expect(
          find.byKey(const Key('partial_lens_retry_section')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('retry_lens_lens-crit')), findsOneWidget);
        expect(find.byKey(const Key('retry_job_button')), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const Key('retry_lens_lens-crit')),
        );
        await tester.tap(find.byKey(const Key('retry_lens_lens-crit')));
        await tester.pumpAndSettle();

        expect(api.distillCalls, isNotEmpty);
        expect(api.distillCalls.first.sourceId, 'src-1');
        expect(api.distillCalls.first.lensIds, const <String>['lens-crit']);
        expect(api.distillCalls.first.reuseTranscript, isTrue);
      },
    );

    test('HttpDestiladorApiClient.watchJobEvents parses text/event-stream from local HTTP server', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          expect(request.uri.path, '/v1/jobs/job-live/events');
          expect(request.uri.queryParameters['follow'], 'true');
          request.response.headers.set('content-type', 'text/event-stream');
          request.response.write(
            'event: job.progress\n'
            'data: ${jsonEncode(<String, dynamic>{'job_id': 'job-live', 'source_id': 'src-1', 'state': 'running', 'stage': 'transcribing', 'work_done': 1, 'work_total': 4})}\n\n',
          );
          request.response.write(
            'event: job.completed\n'
            'data: ${jsonEncode(<String, dynamic>{'job_id': 'job-live', 'source_id': 'src-1', 'state': 'succeeded', 'stage': 'done', 'work_done': 4, 'work_total': 4})}\n\n',
          );
          await request.response.close();
        });

        final client = HttpDestiladorApiClient(
          baseUrl: 'http://${server.address.address}:${server.port}',
        );
        addTearDown(client.close);
        final updates = await client.watchJobEvents('job-live').toList();
        expect(updates.length, 2);
        expect(updates.first.stage, 'transcribing');
        expect(updates.first.workDone, 1);
        expect(updates.last.state, 'succeeded');
        expect(updates.last.workDone, 4);
      } finally {
        HttpOverrides.global = prevOverrides;
      }
    });
  });

  group('AC-21 Zero-Overflow Responsive Matrix (All 10 Screens)', () {
    final viewports =
        <({String label, Size size, double scale, EdgeInsets insets})>[
          (
            label: '1280x800@1.5x',
            size: const Size(1280, 800),
            scale: 1.5,
            insets: EdgeInsets.zero,
          ),
          (
            label: '768x1024@1.5x',
            size: const Size(768, 1024),
            scale: 1.5,
            insets: EdgeInsets.zero,
          ),
          (
            label: '768x1024@2.0x',
            size: const Size(768, 1024),
            scale: 2.0,
            insets: EdgeInsets.zero,
          ),
          (
            label: '360x640+kbd@1.5x',
            size: const Size(360, 640),
            scale: 1.5,
            insets: const EdgeInsets.only(bottom: 280),
          ),
          (
            label: '360x640+kbd@2.0x',
            size: const Size(360, 640),
            scale: 2.0,
            insets: const EdgeInsets.only(bottom: 280),
          ),
          (
            label: '320x568@1.5x',
            size: const Size(320, 568),
            scale: 1.5,
            insets: EdgeInsets.zero,
          ),
          (
            label: '320x568@2.0x',
            size: const Size(320, 568),
            scale: 2.0,
            insets: EdgeInsets.zero,
          ),
        ];

    final api = _Ac21FakeApi();
    final readingApi = _Ac21FakeReadingApi();

    final screens = <String, Widget Function()>{
      '01_Library': () => LibraryScreen(
        apiClient: api,
        onNewContent: () {},
        onOpenSource: (_) {},
      ),
      '02_Import': () =>
          ImportScreen(apiClient: api, onImported: (_, _) {}, onBack: () {}),
      '03_Lenses': () => LensesScreen(
        api: api,
        stateStore: MemoryClientStateStore(),
        sourceId: 'src-1',
        sourceTitle: 'Arquitetura Local-First',
        onJobStarted: (_) {},
        onBack: () {},
      ),
      '04_Processing': () => ProcessingScreen(
        api: api,
        jobId: 'job-1',
        stateStore: MemoryClientStateStore(),
        enableSse: false,
        onOpenResult: () {},
        onBackToLibrary: () {},
      ),
      '05_Result': () => ResultScreen(
        readingApi: readingApi,
        sourceId: 'src-1',
        sourceTitle: 'Arquitetura Local-First',
        onOpenEvidence: (_, _, _, _) {},
        onOpenTranscript: () {},
        onOpenExport: () {},
        onChooseLenses: () {},
        onBack: () {},
      ),
      '06_Transcript': () => TranscriptScreen(
        readingApi: readingApi,
        sourceId: 'src-1',
        sourceTitle: 'Arquitetura Local-First',
        highlightSegmentId: 'seg-1',
        onBack: () {},
      ),
      '07_Search': () => SearchScreen(
        readingApi: readingApi,
        apiClient: api,
        onOpenHit: (_, _, _, _, _) {},
      ),
      '08_QA': () => QaScreen(
        readingApi: readingApi,
        apiClient: api,
        onOpenReference: (_, _, _, _, _) {},
      ),
      '09_Export': () => ExportScreen(
        readingApi: readingApi,
        sourceId: 'src-1',
        sourceTitle: 'Arquitetura Local-First',
        onBack: () {},
      ),
      '10_Settings': () => SettingsScreen(
        readingApi: readingApi,
        apiClient: api,
        stateStore: MemoryClientStateStore(),
      ),
    };

    for (final vp in viewports) {
      testWidgets(
        'All 10 screens render without RenderFlex overflow at ${vp.label}',
        (tester) async {
          await tester.binding.setSurfaceSize(vp.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          for (final entry in screens.entries) {
            await tester.pumpWidget(
              _wrapViewport(
                size: vp.size,
                textScale: vp.scale,
                viewInsets: vp.insets,
                child: entry.value(),
              ),
            );
            await tester.pumpAndSettle();
            final ex = tester.takeException();
            expect(
              ex,
              isNull,
              reason: '${entry.key} failed/overflowed at ${vp.label}: $ex',
            );
          }
        },
      );
    }

    testWidgets(
      'DestiladorApp shell renders without overflow at 320x568@2.0x and 360x640@2.0x',
      (tester) async {
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.binding.setSurfaceSize(null);
        });

        for (final size in const <Size>[Size(320, 568), Size(360, 640)]) {
          await tester.binding.setSurfaceSize(size);
          tester.platformDispatcher.textScaleFactorTestValue = 2.0;

          await tester.pumpWidget(
            DestiladorApp(
              key: ValueKey<String>('shell-${size.width}x${size.height}'),
              apiClient: _Ac21FakeApi(),
              readingApi: _Ac21FakeReadingApi(),
              stateStore: MemoryClientStateStore(),
            ),
          );
          await tester.pumpAndSettle();

          final ex = tester.takeException();
          expect(
            ex,
            isNull,
            reason: 'DestiladorApp shell overflowed at $size @2.0x: $ex',
          );
        }
      },
    );
  });
}
