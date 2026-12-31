import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingYoutubeApiClient implements DestiladorApiClient {
  String? lastPreflightKind;
  String? lastPreflightUrl;
  List<Map<String, dynamic>>? lastBatchPreflightItems;
  String? lastCreateKind;
  String? lastCreateUrl;
  String? lastCreateTitle;
  bool createUrlCalled = false;
  List<String> preflightWarnings = const <String>[
    'YouTube: legendas públicas serão obtidas sem etapa de ASR local.',
  ];
  List<Map<String, dynamic>>? lastBatchCreateItems;

  @override
  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  }) async {
    lastPreflightKind = kind;
    lastPreflightUrl = url;
    return PreflightResult(
      supported: true,
      requiresAsr: false,
      warnings: preflightWarnings,
    );
  }

  @override
  Future<BatchPreflightResult> preflightBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
  }) async {
    lastBatchPreflightItems = items;
    return BatchPreflightResult(
      total: items.length,
      supportedCount: items.length,
      unsupportedCount: 0,
      duplicateCount: 0,
      items: List<BatchPreflightItemResult>.generate(
        items.length,
        (index) => BatchPreflightItemResult(
          index: index,
          kind: items[index]['kind'].toString(),
          url: items[index]['url']?.toString(),
          supported: true,
          requiresAsr: false,
        ),
      ),
    );
  }

  @override
  Future<SourceItem> createUrlSource({
    required String kind,
    required String url,
    String? title,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
  }) async {
    createUrlCalled = true;
    lastCreateKind = kind;
    lastCreateUrl = url;
    lastCreateTitle = title;
    return SourceItem(
      id: 'src-yt-1',
      title: (title == null || title.isEmpty) ? 'YouTube dQw4w9WgXcQ' : title,
      kind: kind,
      language: language,
      status: 'ready',
      canonicalUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
    );
  }

  @override
  Future<BatchImportResult> createUrlSourcesBatch({
    required List<Map<String, dynamic>> items,
    String language = 'pt-BR',
    bool permissionConfirmed = true,
    String permissionBasis = 'user_confirmed',
    int maxEpisodes = 10,
    bool expandRss = true,
  }) async {
    lastBatchCreateItems = items;
    return BatchImportResult(
      total: items.length,
      createdCount: items.length,
      duplicateCount: 0,
      errorCount: 0,
      sourceIds: List<String>.generate(items.length, (i) => 'src-yt-$i'),
      items: List<BatchImportItemResult>.generate(
        items.length,
        (i) => BatchImportItemResult(
          index: i,
          status: 'created',
          kind: items[i]['kind'].toString(),
          url: items[i]['url']?.toString(),
          sourceId: 'src-yt-$i',
          title: 'YouTube $i',
        ),
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'ImportScreen classifies single YouTube URL as youtube and passes preflight without ASR',
    (WidgetTester tester) async {
      final api = _RecordingYoutubeApiClient();
      String? importedSourceId;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(
              apiClient: api,
              onImported: (sourceId, _) => importedSourceId = sourceId,
            ),
          ),
        ),
      );

      // Alterna para o modo URL
      await tester.tap(find.text('Link da web'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('import_url_field')),
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(api.lastPreflightKind, 'youtube');
      expect(
        api.lastPreflightUrl,
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );

      await tester.ensureVisible(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      expect(api.lastCreateKind, 'youtube');
      expect(importedSourceId, 'src-yt-1');
    },
  );

  testWidgets(
    'ImportScreen classifies batch YouTube variants (watch, youtu.be, shorts, live) as youtube',
    (WidgetTester tester) async {
      final api = _RecordingYoutubeApiClient();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(apiClient: api, onImported: (_, _) {}),
          ),
        ),
      );

      await tester.tap(find.text('Link da web'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('import_url_field')),
        'https://youtu.be/dQw4w9WgXcQ\n'
        'https://www.youtube.com/shorts/AbCdEfGhIjK\n'
        'https://www.youtube.com/live/ZyXwVuTsRqP',
      );
      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('import_preflight_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(api.lastBatchPreflightItems, isNotNull);
      expect(api.lastBatchPreflightItems!.length, 3);
      for (final item in api.lastBatchPreflightItems!) {
        expect(item['kind'], 'youtube');
      }

      await tester.ensureVisible(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      expect(api.lastBatchCreateItems, isNotNull);
      expect(api.lastBatchCreateItems!.length, 3);
      for (final item in api.lastBatchCreateItems!) {
        expect(item['kind'], 'youtube');
      }
    },
  );

  testWidgets(
    'ImportScreen sends null title when blank, shows YouTube caption guidance, and strips internal tokens from feedback',
    (WidgetTester tester) async {
      final api = _RecordingYoutubeApiClient()
        ..preflightWarnings = const <String>[
          'YouTube sem legendas: envie arquivo local (upload_file) ou legenda (upload_subtitle).',
        ];
      String? importedTitle;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(
              apiClient: api,
              onImported: (_, title) => importedTitle = title,
            ),
          ),
        ),
      );

      await tester.tap(find.text('Link da web'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('import_url_field')),
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      await tester.pumpAndSettle();

      // YouTube caption-only guidance is shown
      expect(
        find.byKey(const Key('import_youtube_caption_guidance')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('import_preflight_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      // Internal tokens are stripped from displayed preflight warning
      expect(find.textContaining('upload_file'), findsNothing);
      expect(find.textContaining('upload_subtitle'), findsNothing);
      expect(find.textContaining('YouTube sem legendas'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      expect(api.createUrlCalled, isTrue);
      expect(api.lastCreateTitle, isNull);
      expect(importedTitle, 'YouTube dQw4w9WgXcQ');
    },
  );
}
