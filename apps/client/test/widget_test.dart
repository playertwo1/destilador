import 'package:destilador_client/core/api_client.dart';
import 'package:destilador_client/core/models.dart';
import 'package:destilador_client/core/session_store.dart';
import 'package:destilador_client/main.dart';
import 'package:flutter_test/flutter_test.dart';

class _SmokeFakeApiClient implements DestiladorApiClient {
  @override
  Future<JobStatus> cancelJob(String jobId) => throw UnimplementedError();

  @override
  Future<LensItem> createCustomLens({
    required String key,
    required String title,
    required String description,
    required String prompt,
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
  Future<void> deleteSource(String sourceId) async {}

  @override
  Future<List<JobStatus>> listJobs({
    bool activeOnly = false,
    int limit = 50,
  }) async => const <JobStatus>[];
  @override
  Future<JobStatus> getJob(String jobId) => throw UnimplementedError();

  @override
  Future<Map<String, dynamic>> health() async => <String, dynamic>{
    'status': 'ok',
  };

  @override
  Future<List<LensItem>> listLenses() async => const <LensItem>[];

  @override
  Future<List<SourceItem>> listSources({
    String? q,
    String? language,
    String? status,
    String? lens,
    String? collectionId,
    String? tag,
  }) async => const <SourceItem>[];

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
  Future<JobStatus> retryJob(String jobId) => throw UnimplementedError();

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

void main() {
  testWidgets('DestiladorApp smoke test renders empty Biblioteca', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      DestiladorApp(
        apiClient: _SmokeFakeApiClient(),
        stateStore: MemoryClientStateStore(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Biblioteca'), findsWidgets);
    expect(find.text('Novo conteúdo'), findsWidgets);
    expect(find.text('Sua biblioteca está vazia'), findsOneWidget);
  });
}
