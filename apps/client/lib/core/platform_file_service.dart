import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:share_plus/share_plus.dart';

/// Arquivo selecionado pelo usuário via seletor nativo do sistema operacional.
class PickedLocalFile {
  const PickedLocalFile({
    required this.name,
    this.path,
    this.sizeBytes,
    this.bytes,
  });

  final String name;
  final String? path;
  final int? sizeBytes;
  final List<int>? bytes;

  bool get hasLocalPath => path != null && path!.trim().isNotEmpty;
}

/// Abstração para seleção nativa de arquivos e salvamento/compartilhamento de
/// exportações (injetável para testes determinísticos).
abstract class PlatformFileService {
  Future<List<PickedLocalFile>> pickMediaFiles({
    required List<String> allowedExtensions,
  });

  Future<String?> saveOrShareExport({
    required String suggestedFilename,
    required List<int> bytes,
    required String mimeType,
  });
}

/// Implementação padrão usando `file_selector` e `share_plus`.
class DefaultPlatformFileService implements PlatformFileService {
  const DefaultPlatformFileService();

  @override
  Future<List<PickedLocalFile>> pickMediaFiles({
    required List<String> allowedExtensions,
  }) async {
    final typeGroup = XTypeGroup(
      label: 'Mídia e legendas',
      extensions: allowedExtensions,
    );
    final selected = await openFiles(
      acceptedTypeGroups: <XTypeGroup>[typeGroup],
    );
    if (selected.isEmpty) {
      return const <PickedLocalFile>[];
    }

    final results = <PickedLocalFile>[];
    for (final xfile in selected) {
      final path = xfile.path.trim();
      int? size;
      List<int>? bytes;
      if (path.isNotEmpty) {
        try {
          final file = File(path);
          if (await file.exists()) {
            size = await file.length();
          }
        } catch (_) {
          // Alguns provedores SAF no Android não expõem caminho POSIX direto.
        }
      }
      if (size == null) {
        final rawBytes = await xfile.readAsBytes();
        bytes = rawBytes;
        size = rawBytes.length;
      }
      results.add(
        PickedLocalFile(
          name: xfile.name.isNotEmpty
              ? xfile.name
              : (path.isNotEmpty
                    ? path.split(RegExp(r'[/\\]')).last
                    : 'arquivo'),
          path: path.isNotEmpty ? path : null,
          sizeBytes: size,
          bytes: bytes,
        ),
      );
    }
    return List<PickedLocalFile>.unmodifiable(results);
  }

  @override
  Future<String?> saveOrShareExport({
    required String suggestedFilename,
    required List<int> bytes,
    required String mimeType,
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      final safeName = suggestedFilename.replaceAll(
        RegExp(r'[^A-Za-z0-9._-]'),
        '_',
      );
      final tmpDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}destilador_exports',
      );
      if (!await tmpDir.exists()) {
        await tmpDir.create(recursive: true);
      }
      final tmpFile = File('${tmpDir.path}${Platform.pathSeparator}$safeName');
      await tmpFile.writeAsBytes(bytes, flush: true);
      await Share.shareXFiles(<XFile>[
        XFile(tmpFile.path, mimeType: mimeType, name: suggestedFilename),
      ], text: 'Exportação do Destilador: $suggestedFilename');
      return tmpFile.path;
    }

    final location = await getSaveLocation(suggestedName: suggestedFilename);
    if (location == null || location.path.trim().isEmpty) {
      return null;
    }
    final outFile = File(location.path);
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }
}
