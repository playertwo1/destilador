import 'dart:async';

import 'package:destilador_client/app/destilador_app.dart';
import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/api_client_pr08.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/models_pr08.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/core/ui_labels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _DuplicateSourceApiClient implements DestiladorApiClient {
  _DuplicateSourceApiClient({
    required this.duplicateSourceId,
    required this.librarySources,
    this.listSourcesCompleter,
  });

  final String duplicateSourceId;
  final List<SourceItem> librarySources;
  final Completer<List<SourceItem>>? listSourcesCompleter;
  int listSourcesCalls = 0;

  @override
  Future<Map<String, dynamic>> health() async => <String, dynamic>{
    'status': 'ok',
  };

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async {
    listSourcesCalls += 1;
    if (listSourcesCalls >= 2 && listSourcesCompleter != null) {
      return listSourcesCompleter!.future;
    }
    return librarySources;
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
    throw ApiException(
      409,
      'conflict',
      'Fonte já cadastrada.',
      existingSourceId: duplicateSourceId,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubReadingApi implements DestiladorReadingApi {
  @override
  Future<SourceInsightsResponse> getSourceInsights(
    String sourceId, {
    String? lensId,
    String? kind,
  }) async => SourceInsightsResponse(
    sourceId: sourceId,
    items: const <InsightItem>[],
    relevanceMap: const <RelevanceBucket>[],
  );

  @override
  Future<List<NoteItem>> listNotes(String sourceId) async => const <NoteItem>[];

  @override
  Future<List<HighlightItem>> listHighlights(String sourceId) async =>
      const <HighlightItem>[];

  @override
  Future<List<CollectionItem>> listCollections() async =>
      const <CollectionItem>[];

  @override
  Future<List<TagItem>> listTags() async => const <TagItem>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('ui_labels formatters', () {
    test('formatSearchModeLabel maps backend modes to plain Portuguese', () {
      expect(formatSearchModeLabel('hybrid'), 'Busca inteligente');
      expect(
        formatSearchModeLabel('lexical_fallback'),
        'Busca por palavras (modo básico)',
      );
      expect(formatSearchModeLabel('lexical'), 'Busca por palavras');
      expect(formatSearchModeLabel('unknown'), 'Busca por palavras');
    });

    test('formatStreamModeLabel maps stream modes to plain Portuguese', () {
      expect(formatStreamModeLabel('sse'), 'Tempo real');
      expect(
        formatStreamModeLabel('polling_fallback'),
        'Atualização periódica',
      );
      expect(formatStreamModeLabel('polling'), 'Atualização periódica');
    });

    test('formatTranscriptPrecisionLabel maps precision tokens to plain Portuguese', () {
      expect(formatTranscriptPrecisionLabel('subtitle_segment'), 'Por legenda');
      expect(formatTranscriptPrecisionLabel('word'), 'Por palavra');
      expect(formatTranscriptPrecisionLabel('segment'), 'Por trecho');
      expect(formatTranscriptPrecisionLabel('other'), 'Por trecho');
    });

    test(
      'formatProviderStatusLabel maps provider statuses to plain Portuguese',
      () {
        expect(formatProviderStatusLabel('configured'), 'Configurado');
        expect(formatProviderStatusLabel('available'), 'Configurado');
        expect(formatProviderStatusLabel('unavailable'), 'Indisponível');
        expect(formatProviderStatusLabel('disabled'), 'Desativado');
        expect(formatProviderStatusLabel('error'), 'Erro na verificação');
      },
    );

    test('formatExportFilenamePatternLabel maps filename patterns to plain Portuguese', () {
      expect(
        formatExportFilenamePatternLabel('title_slug'),
        'Nome pelo título',
      );
      expect(
        formatExportFilenamePatternLabel('date_title_slug'),
        'Data + Título',
      );
      expect(formatExportFilenamePatternLabel('export_id'), 'ID da exportação');
    });
  });

  testWidgets(
    'Abrir existente on duplicate import shows neutral placeholder then real title without raw sourceId UUID',
    (tester) async {
      const uuid = '9f8e7d6c-5b4a-4321-9876-abcdef123456';
      final completer = Completer<List<SourceItem>>();
      final api = _DuplicateSourceApiClient(
        duplicateSourceId: uuid,
        librarySources: const <SourceItem>[
          SourceItem(
            id: uuid,
            kind: 'document',
            title: 'Relatório Trimestral 2026',
            language: 'pt-BR',
          ),
        ],
        listSourcesCompleter: completer,
      );

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        DestiladorApp(
          apiClient: api,
          readingApi: _StubReadingApi(),
          stateStore: MemoryClientStateStore(
            baseUrl: 'http://127.0.0.1:8765',
            token: 'test-token',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('rail_new_content_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('import_file_path_field')),
        '/tmp/relatorio-trimestral.pdf',
      );
      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_submit_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_open_existing_button')));
      await tester.pump();
      await tester.pump();

      // While loading, raw UUID must never appear; neutral placeholder is shown.
      expect(find.textContaining(uuid), findsNothing);
      expect(find.text('Carregando fonte...'), findsOneWidget);

      // Once resolved, real source title replaces placeholder.
      completer.complete(api.librarySources);
      await tester.pumpAndSettle();

      expect(find.textContaining(uuid), findsNothing);
      expect(find.text('Relatório Trimestral 2026'), findsWidgets);
    },
  );
}
