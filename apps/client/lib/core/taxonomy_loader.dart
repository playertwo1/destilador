import 'api_client.dart';
import 'models.dart';

/// Resultado compartilhado de carregamento paralelo de coleções e tags.
class TaxonomyLoadResult {
  const TaxonomyLoadResult({
    this.collections = const <CollectionItem>[],
    this.tags = const <TagItem>[],
    this.error,
  });

  final List<CollectionItem> collections;
  final List<TagItem> tags;
  final String? error;
}

/// Carrega coleções e tags em paralelo a partir de um cliente que implemente
/// [DestiladorCollectionsApi], devolvendo erro amigável sem lançar exceção.
Future<TaxonomyLoadResult?> loadCollectionsAndTags(
  DestiladorApiClient? apiClient,
) async {
  if (apiClient is! DestiladorCollectionsApi) return null;
  final groupsApi = apiClient as DestiladorCollectionsApi;
  try {
    final results = await Future.wait<Object>(<Future<Object>>[
      groupsApi.listCollections(),
      groupsApi.listTags(),
    ]);
    return TaxonomyLoadResult(
      collections: results[0] as List<CollectionItem>,
      tags: results[1] as List<TagItem>,
    );
  } on ApiException catch (e) {
    return TaxonomyLoadResult(error: e.message);
  } catch (e) {
    return TaxonomyLoadResult(
      error: 'Não foi possível carregar coleções e tags: $e',
    );
  }
}
