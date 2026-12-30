import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/platform_file_service.dart';
import 'package:destilador_client/core/theme.dart';
import 'package:destilador_client/core/ui_labels.dart';
import 'package:destilador_client/features/import/import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pr07_library_import_test.dart';

class _RecordingPreflightApiClient extends FakeDestiladorApiClient {
  final List<Map<String, dynamic>> singlePreflightCalls =
      <Map<String, dynamic>>[];
  List<Map<String, dynamic>>? lastBatchPreflightItems;

  @override
  Future<PreflightResult> preflight({
    required String kind,
    String? filename,
    int? sizeBytes,
    String language = 'pt-BR',
    bool permissionConfirmed = false,
    String? url,
  }) async {
    singlePreflightCalls.add(<String, dynamic>{
      'kind': kind,
      'filename': filename,
      'sizeBytes': sizeBytes,
      'permissionConfirmed': permissionConfirmed,
    });
    return const PreflightResult(
      supported: true,
      requiresAsr: false,
      estimatedCost: 0.0,
      warnings: <String>[
        'Documento fornecido diretamente: extração de texto será feita sem ASR.',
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
      items: <BatchPreflightItemResult>[
        for (var i = 0; i < items.length; i++)
          BatchPreflightItemResult(
            index: i,
            kind: items[i]['kind'] as String,
            filename: items[i]['filename'] as String?,
            supported: true,
            requiresAsr: items[i]['kind'] == 'media',
          ),
      ],
    );
  }
}

class _CapturingFileService implements PlatformFileService {
  _CapturingFileService(this.filesToReturn);

  final List<PickedLocalFile> filesToReturn;
  List<String>? capturedAllowedExtensions;

  @override
  Future<List<PickedLocalFile>> pickMediaFiles({
    required List<String> allowedExtensions,
  }) async {
    capturedAllowedExtensions = List<String>.from(allowedExtensions);
    return filesToReturn;
  }

  @override
  Future<String?> saveOrShareExport({
    required String suggestedFilename,
    required List<int> bytes,
    required String mimeType,
  }) async => null;
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: buildDestiladorTheme(),
    home: Scaffold(body: child),
  );
}

void main() {
  test('ui_labels formats document_extract method', () {
    expect(formatTranscriptMethodLabel('document_extract'), 'Texto extraído');
    expect(formatTranscriptMethodLabel('DOCUMENT_EXTRACT'), 'Texto extraído');
  });

  testWidgets(
    'ImportScreen exposes document extensions in file picker and infers document kind on preflight',
    (tester) async {
      final api = _RecordingPreflightApiClient();
      final fileService = _CapturingFileService(const <PickedLocalFile>[
        PickedLocalFile(
          name: 'artigo.pdf',
          path: '/tmp/artigo.pdf',
          sizeBytes: 2048,
        ),
      ]);

      await tester.pumpWidget(
        _wrapApp(
          ImportScreen(
            apiClient: api,
            fileService: fileService,
            onImported: (_, _) {},
          ),
        ),
      );

      expect(find.text('Arquivo'), findsOneWidget);
      expect(find.text('Link da web'), findsOneWidget);
      expect(
        find.text(
          'Arquivo de áudio, vídeo, legenda ou documento (PDF, EPUB, DOCX, MD, TXT)',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('import_size_bytes_field')), findsNothing);

      await tester.tap(find.byKey(const Key('import_pick_files_button')));
      await tester.pumpAndSettle();

      expect(
        fileService.capturedAllowedExtensions,
        containsAll(<String>['pdf', 'epub', 'docx', 'md', 'txt']),
      );

      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('import_preflight_button')),
      );
      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(api.singlePreflightCalls, hasLength(1));
      expect(api.singlePreflightCalls.first['kind'], 'document');
      expect(api.singlePreflightCalls.first['filename'], 'artigo.pdf');
      expect(find.byKey(const Key('import_preflight_card')), findsOneWidget);
      expect(find.text('Verificação concluída'), findsOneWidget);
      expect(
        find.text('Transcrição automática: não necessária'),
        findsOneWidget,
      );
      expect(find.textContaining('Preflight'), findsNothing);
      expect(find.textContaining('Transcrição (ASR)'), findsNothing);
    },
  );

  testWidgets(
    'ImportScreen infers document kind for epub, docx, md, txt alongside media in batch preflight',
    (tester) async {
      final api = _RecordingPreflightApiClient();

      await tester.pumpWidget(
        _wrapApp(ImportScreen(apiClient: api, onImported: (_, _) {})),
      );

      await tester.enterText(
        find.byKey(const Key('import_file_path_field')),
        '/tmp/notas.md\n/tmp/livro.epub\n/tmp/relatorio.docx\n/tmp/resumo.txt\n/tmp/aula.mp3',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_permission_checkbox')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import_preflight_button')));
      await tester.pumpAndSettle();

      expect(api.lastBatchPreflightItems, isNotNull);
      expect(
        api.lastBatchPreflightItems!.map((e) => e['kind']).toList(),
        <String>['document', 'document', 'document', 'document', 'media'],
      );
    },
  );
}
