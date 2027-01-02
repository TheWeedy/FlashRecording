import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'app_maintenance.dart';
import 'local_database.dart';
import 'managed_file_paths.dart';

/// Shared deletion policy for app-owned knowledge files. Deletions enqueue
/// stored paths inside the same SQLite transaction; files are removed only
/// after commit, after verifying ownership and that no row still references
/// them. Failures stay queued for a later retry.
class ManagedFileCleanup {
  const ManagedFileCleanup._();

  static Future<void> enqueue(
    DatabaseExecutor db,
    Iterable<String> paths, {
    required String timestamp,
  }) async {
    final unique = <String>{};
    for (final raw in paths) {
      final stored = ManagedFilePaths.normalizeStored(raw);
      if (stored.isEmpty) continue;
      if (!ManagedFilePaths.isSafeKnowledgeRelative(stored) &&
          !p.isAbsolute(stored)) {
        continue;
      }
      unique.add(stored);
    }
    if (unique.isEmpty) return;
    final batch = db.batch();
    for (final stored in unique) {
      batch.insert('file_cleanup_queue', {
        'path': stored,
        'created_at': timestamp,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  static Future<void> drain() {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final basePath = await ManagedFilePaths.basePath();
      await drainWith(db, basePath);
    });
  }

  /// For callers that already hold an AppMaintenance write permit.
  static Future<void> drainUnsafe() async {
    final db = await LocalDatabase.instance.database;
    final basePath = await ManagedFilePaths.basePath();
    await drainWith(db, basePath);
  }

  static Future<bool> hasReferences(
    DatabaseExecutor db,
    String pathOrStored, {
    bool includeQueue = false,
  }) async {
    final rows = await db.query(
      'file_items',
      columns: ['local_path', 'markdown_path'],
    );
    for (final row in rows) {
      for (final value in [row['local_path'], row['markdown_path']]) {
        if (ManagedFilePaths.referencesManagedPath(
          '${value ?? ''}',
          pathOrStored,
        )) {
          return true;
        }
      }
    }
    if (includeQueue) {
      final queued = await db.query(
        'file_cleanup_queue',
        columns: ['path'],
      );
      for (final row in queued) {
        if (ManagedFilePaths.referencesManagedPath(
          '${row['path'] ?? ''}',
          pathOrStored,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  static Future<void> drainWith(Database db, String basePath) async {
    final rows = await db.query(
      'file_cleanup_queue',
      orderBy: 'created_at ASC',
    );
    for (final row in rows) {
      final stored = '${row['path'] ?? ''}';
      try {
        Future<void> removeQueueEntry() => db.delete(
          'file_cleanup_queue',
          where: 'path = ?',
          whereArgs: [stored],
        );
        final normalizedStored = ManagedFilePaths.extractKnowledgeRelative(
          stored,
        );
        if (stored.isEmpty ||
            normalizedStored == null ||
            !ManagedFilePaths.isSafeKnowledgeRelative(normalizedStored)) {
          await removeQueueEntry();
          continue;
        }
        final target = p.normalize(
          ManagedFilePaths.resolve(normalizedStored, basePath),
        );
        final disk = File(target);
        if (!await disk.exists()) {
          await removeQueueEntry();
          continue;
        }
        if (await ManagedFilePaths.isControlledKnowledgeFile(
          target,
          basePath,
        ) == false) {
          // Keep both file and queue entry so cleanup can retry later.
          continue;
        }
        if (await hasReferences(db, normalizedStored)) {
          await removeQueueEntry();
          continue;
        }
        if (await ManagedFilePaths.isControlledKnowledgeFile(
          target,
          basePath,
        )) {
          await disk.delete();
        }
        await removeQueueEntry();
      } catch (_) {
        // Leave the queue entry so cleanup can retry later.
      }
    }
  }
}
