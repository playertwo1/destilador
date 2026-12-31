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
  List<Map<String, dynamic>>? lastBatchCreateItems;
  PreflightResult? customPreflightResult;
  ApiException? createUrlError;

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
    if (customPreflightResult != null) {
      return customPreflightResult!;
    }
    return const PreflightResult(
      supported: true,
      requiresAsr: false,
      warnings: <String>[
        'YouTube: legendas públicas serão obtidas sem etapa de ASR local.',
      ],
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
    if (createUrlError != null) {
      throw createUrlError!;
    }
    return SourceItem(
      id: 'src-yt-1',
      title: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : 'YouTube dQw4w9WgXcQ',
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
    'ImportScreen classifies single YouTube URL as youtube, sends null title when blank, and passes source.title',
    (WidgetTester tester) async {
      final api = _RecordingYoutubeApiClient();
      String? importedSourceId;
      String? importedTitle;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDestiladorTheme(),
          home: Scaffold(
            body: ImportScreen(
              apiClient: api,
              onImported: (sourceId, title) {
                importedSourceId = sourceId;
                importedTitle = title;
              },
            ),
          ),
        ),
      );

      // Alterna para o modo URL
      await tester.tap(find.text('Link da web'));
      await tester.pumpAndSettle();

      // Verifica orientação antecipada do YouTube e hint de título automático
      expect(
        find.text('Link de artigo da web, YouTube, áudio, vídeo ou feed RSS'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('import_youtube_guidance')), findsOneWidget);
      expect(
        find.textContaining('legendas públicas de vídeos individuais'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Se vazio, usa o título do vídeo'),
        findsOneWidget,
      );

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

      expect(api.createUrlCalled, isTrue);
      expect(api.lastCreateKind, 'youtube');
      expect(api.lastCreateTitle, isNull);
      expect(importedSourceId, 'src-yt-1');
      expect(importedTitle, 'YouTube dQw4w9WgXcQ');
    },
  );

  testWidgets(
    'ImportScreen sends custom title when provided and sanitizes embedded tokens in errors and warnings',
    (WidgetTester tester) async {
      final api = _RecordingYoutubeApiClient()
        ..customPreflightResult = const PreflightResult(
          supported: false,
          requiresAsr: false,
          warnings: <String>[
            'Playlists do YouTube não são suportadas; envie um arquivo local (upload_file) ou legenda SRT/VTT (upload_subtitle).',
          ],
          alternatives: <String>['upload_file', 'upload_subtitle'],
        );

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
        'https://www.youtube.com/playlist?list=PL1234567890',
      );
      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('upload_file'), findsNothing);
      expect(find.textContaining('upload_subtitle'), findsNothing);
      expect(
        find.textContaining('Playlists do YouTube não são suportadas'),
        findsOneWidget,
      );

      // Agora testa erro 422 no submit com tokens embutidos (fallback defensivo)
      api.customPreflightResult = null;
      api.createUrlError = const ApiException(
        422,
        'SOURCE_UNSUPPORTED',
        'Link do YouTube inválido. Importe via upload_file/upload_subtitle.',
      );

      await tester.enterText(
        find.byKey(const Key('import_url_field')),
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      await tester.enterText(
        find.byKey(const Key('import_title_field')),
        'Minha Aula Customizada',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      expect(api.lastCreateTitle, 'Minha Aula Customizada');
      expect(find.byKey(const Key('import_error_banner')), findsOneWidget);
      expect(find.textContaining('upload_file'), findsNothing);
      expect(find.textContaining('upload_subtitle'), findsNothing);
      expect(
        find.textContaining('arquivo local ou legenda SRT/VTT'),
        findsOneWidget,
      );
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
}
