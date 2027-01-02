import 'dart:io';

import 'package:path/path.dart' as p;

import '../managed_file_paths.dart';

class FileLibraryException implements Exception {
  const FileLibraryException(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract final class KnowledgeFiles {
  static int _markdownFileSequence = 0;

  static Future<Directory> directory(String child) async {
    final basePath = await ManagedFilePaths.basePath();
    final root = Directory(p.join(basePath, ManagedFilePaths.knowledgeDirName));
    if (await root.exists() &&
        !await ManagedFilePaths.isControlledKnowledgeRoot(basePath)) {
      throw const FileLibraryException(
        'The file library directory is not safe.',
      );
    }
    final directory = Directory(p.join(root.path, child));
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    if (!await ManagedFilePaths.isControlledKnowledgeDirectory(
      directory.path,
      basePath,
    )) {
      throw const FileLibraryException(
        'The file library directory is not safe.',
      );
    }
    return directory;
  }

  static Future<File> markdown({
    required String itemId,
    required String preferredPath,
    required String directoryName,
    required String content,
  }) async {
    final basePath = await ManagedFilePaths.basePath();
    final root = p.normalize(
      p.join(basePath, ManagedFilePaths.knowledgeDirName),
    );
    String? directoryPath;
    if (preferredPath.trim().isNotEmpty) {
      final absolute = ManagedFilePaths.resolve(preferredPath.trim(), basePath);
      final candidate = p.dirname(absolute);
      if (p.isWithin(root, p.normalize(absolute)) &&
          await ManagedFilePaths.isControlledKnowledgeDirectory(
            candidate,
            basePath,
          )) {
        directoryPath = candidate;
      }
    }
    directoryPath ??= (await KnowledgeFiles.directory(directoryName)).path;
    final directory = Directory(directoryPath);
    final safeId = itemId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    late File file;
    while (true) {
      final unique =
          '${DateTime.now().microsecondsSinceEpoch}-${_markdownFileSequence++}';
      file = File(p.join(directory.path, '$safeId-$unique.md'));
      try {
        await file.create(exclusive: true);
        break;
      } on PathExistsException {
        continue;
      }
    }
    try {
      return await file.writeAsString(content, flush: true);
    } catch (_) {
      if (await ManagedFilePaths.isControlledKnowledgeFile(
        file.path,
        basePath,
      )) {
        await file.delete().catchError((_) => file);
      }
      rethrow;
    }
  }
}
