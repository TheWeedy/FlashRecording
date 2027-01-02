import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Portable path helpers for files managed under the application's
/// `knowledge/` directory. SQLite stores paths relative to the application
/// support directory (`knowledge/...`) so backups remain valid when restored
/// under a different container path. Legacy rows with absolute paths still
/// resolve and are normalized during backup restore.
class ManagedFilePaths {
  const ManagedFilePaths._();

  static const knowledgeDirName = 'knowledge';

  static Future<String> basePath() async =>
      (await getApplicationSupportDirectory()).path;

  static Future<String> knowledgePath() async =>
      p.join(await basePath(), knowledgeDirName);

  static String normalizeStored(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    return p.posix.joinAll(p.split(trimmed.replaceAll('\\', '/')));
  }

  /// Converts an absolute path inside [basePath] to the stored relative form.
  static String encode(String pathOrStored, String basePath) {
    final trimmed = pathOrStored.trim();
    if (trimmed.isEmpty) return '';
    if (!p.isAbsolute(trimmed)) {
      return normalizeStored(trimmed);
    }
    final rel = p.relative(trimmed, from: basePath);
    if (rel == '.' || rel.startsWith('..')) {
      final legacy = extractKnowledgeRelative(trimmed);
      return legacy ?? trimmed;
    }
    return p.posix.joinAll(p.split(rel));
  }

  /// Resolves a stored path to an absolute path under [basePath]. Legacy
  /// absolute paths inside an old app container's `knowledge/` folder are
  /// re-rooted under the current container when possible.
  static String resolve(String stored, String basePath) {
    final trimmed = stored.trim();
    if (trimmed.isEmpty) return '';
    if (p.isAbsolute(trimmed)) {
      final relative = extractKnowledgeRelative(trimmed);
      if (relative == null) return trimmed;
      return _joinStored(relative, basePath);
    }
    return _joinStored(trimmed, basePath);
  }

  static String _joinStored(String stored, String basePath) {
    final parts = p.posix.split(stored.replaceAll('\\', '/'));
    if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      return stored;
    }
    return p.joinAll([basePath, ...parts]);
  }

  /// Returns `knowledge/...` when [value] is managed by this app, otherwise null.
  static String? extractKnowledgeRelative(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    if (!p.isAbsolute(trimmed)) {
      final norm = normalizeStored(trimmed);
      if (norm == knowledgeDirName) return null;
      return norm.startsWith('$knowledgeDirName/') ? norm : null;
    }
    final normalized = trimmed.replaceAll('\\', '/');
    final marker = '/$knowledgeDirName/';
    final index = normalized.lastIndexOf(marker);
    if (index < 0) return null;
    final relative = normalized.substring(index + 1);
    if (!isSafeKnowledgeRelative(relative)) return null;
    return relative;
  }

  static bool isSafeKnowledgeRelative(String relative) {
    if (!relative.startsWith('$knowledgeDirName/')) return false;
    final parts = p.posix.split(relative);
    if (parts.length < 2) return false;
    return parts.every(
      (part) => part.isNotEmpty && part != '.' && part != '..',
    );
  }

  /// True only when the stored/absolute path belongs to [basePath]/knowledge.
  static bool isOwnedByBase(String pathOrStored, String basePath) {
    final trimmed = pathOrStored.trim();
    if (trimmed.isEmpty) return false;
    if (p.isAbsolute(trimmed)) {
      final knowledgeRoot = p.join(basePath, knowledgeDirName);
      final rel = p.relative(trimmed, from: knowledgeRoot);
      return rel != '.' && !rel.startsWith('..') && !p.isAbsolute(rel);
    }
    return extractKnowledgeRelative(trimmed) != null;
  }

  /// Compares managed paths across stored, legacy absolute and current absolute
  /// representations so shared references are not missed by string equality.
  static bool referencesManagedPath(String value, String target) {
    final left = extractKnowledgeRelative(value) ?? normalizeStored(value);
    final right = extractKnowledgeRelative(target) ?? normalizeStored(target);
    return left.isNotEmpty && left == right;
  }

  static Future<bool> isControlledKnowledgeRoot(String basePath) async {
    try {
      final root = p.normalize(p.join(basePath, knowledgeDirName));
      if (await FileSystemEntity.type(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      final canonicalBase = await Directory(basePath).resolveSymbolicLinks();
      final expectedRoot = p.normalize(p.join(canonicalBase, knowledgeDirName));
      final canonicalRoot = await Directory(root).resolveSymbolicLinks();
      return p.normalize(canonicalRoot) == expectedRoot;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isControlledKnowledgeFile(
    String path,
    String basePath,
  ) {
    return _isControlledKnowledgePath(
      path,
      basePath,
      expectedType: FileSystemEntityType.file,
    );
  }

  static Future<bool> isControlledKnowledgeDirectory(
    String path,
    String basePath,
  ) {
    return _isControlledKnowledgePath(
      path,
      basePath,
      expectedType: FileSystemEntityType.directory,
    );
  }

  static Future<bool> _isControlledKnowledgePath(
    String path,
    String basePath, {
    required FileSystemEntityType expectedType,
  }) async {
    try {
      final normalized = p.normalize(path);
      if (!p.isAbsolute(normalized)) return false;
      final root = p.normalize(p.join(basePath, knowledgeDirName));
      if (!p.isWithin(root, normalized)) return false;
      if (await FileSystemEntity.type(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      var cursor = root;
      final parts = p.split(p.relative(normalized, from: root));
      for (var i = 0; i < parts.length; i++) {
        cursor = p.join(cursor, parts[i]);
        final type = await FileSystemEntity.type(cursor, followLinks: false);
        final isLast = i == parts.length - 1;
        if (isLast) {
          if (type != expectedType) return false;
        } else if (type != FileSystemEntityType.directory) {
          return false;
        }
      }
      final canonicalBase = await Directory(basePath).resolveSymbolicLinks();
      final canonicalRoot = p.join(canonicalBase, knowledgeDirName);
      final canonical = await (expectedType == FileSystemEntityType.directory
              ? Directory(normalized)
              : File(normalized))
          .resolveSymbolicLinks();
      return p.isWithin(canonicalRoot, p.normalize(canonical));
    } catch (_) {
      return false;
    }
  }
}
