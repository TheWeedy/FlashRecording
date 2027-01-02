import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/note_item.dart';
import 'app_maintenance.dart';
import 'cloud_sync_service.dart';
import 'deleted_record_service.dart';
import 'local_database.dart';

class NotePersistenceService {
  final DeletedRecordService _deletedRecordService = DeletedRecordService();

  Future<List<NoteItem>> loadActiveNotes() async {
    return _loadNotes(archived: false);
  }

  Future<List<NoteItem>> loadArchivedNotes() async {
    return _loadNotes(archived: true);
  }

  static const _stacksSql =
      'CREATE TABLE stacks(id TEXT PRIMARY KEY, document TEXT NOT NULL, history TEXT NOT NULL)';
  static Database? _backupDatabase;
  static String? _backupPath;

  Future<Database> _backup() async {
    final path = p.join(
      p.dirname((await LocalDatabase.instance.database).path),
      'diary_backup.db',
    );
    final cached = _backupDatabase;
    if (cached != null && _backupPath == path && cached.isOpen) {
      return cached;
    }
    await closeBackup();
    final db = await openDatabase(
      path,
      version: 2,
      onUpgrade: (db, old, _) => db.execute(_stacksSql),
      onCreate: (db, _) async {
        await db.execute(_stacksSql);
        await db.execute(
          'CREATE TABLE versions (id TEXT NOT NULL, updated_at TEXT NOT NULL, title TEXT, delta_json TEXT, created_at TEXT, plain_text_preview TEXT, archived_at TEXT, PRIMARY KEY(id, updated_at))',
        );
      },
    );
    _backupDatabase = db;
    _backupPath = path;
    return db;
  }

  /// Closes the auxiliary recovery database; call before switching or
  /// replacing the main database during backup restore.
  static Future<void> closeBackup() async {
    final db = _backupDatabase;
    _backupDatabase = null;
    _backupPath = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  Future<String?> editorHistory(NoteItem note) async {
    final rows = await (await _backup()).query(
      'stacks',
      columns: ['history'],
      where: 'id=? AND document=?',
      whereArgs: [note.id, note.deltaJson],
    );
    return rows.isEmpty ? null : rows.first['history'] as String?;
  }

  Future<List<Map<String, Object?>>> versions(String id) async =>
      (await _backup()).query(
        'versions',
        where: 'id=?',
        whereArgs: [id],
        orderBy: 'updated_at DESC',
        limit: 20,
      );
  Future<void> upsertNote(
    NoteItem note, {
    String? history,
    bool checkpoint = false,
  }) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final row = <String, Object?>{
        'id': note.id,
        'title': note.title,
        'delta_json': note.deltaJson,
        'plain_text_preview': note.plainTextPreview,
        'created_at': note.createdAt.toIso8601String(),
        'updated_at': note.updatedAt.toIso8601String(),
        'archived_at': note.archivedAt?.toIso8601String(),
      };
      await db.insert(
        'notes',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      // Independent local recovery store: retain the last 20 distinct checkpoints per entry.
      final backup = await _backup();
      await backup.transaction((txn) async {
        if (history != null) {
          await txn.insert('stacks', {
            'id': note.id,
            'document': note.deltaJson,
            'history': history,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        final last = await txn.query(
          'versions',
          where: 'id=?',
          whereArgs: [note.id],
          orderBy: 'updated_at DESC',
          limit: 1,
        );
        if (last.isNotEmpty &&
            (last.first['delta_json'] == note.deltaJson &&
                    last.first['title'] == note.title ||
                !checkpoint &&
                    note.updatedAt.difference(
                          DateTime.parse(last.first['updated_at'] as String),
                        ) <
                        const Duration(minutes: 5))) {
          return;
        }
        await txn.insert(
          'versions',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.rawDelete(
          'DELETE FROM versions WHERE id = ? AND updated_at NOT IN (SELECT updated_at FROM versions WHERE id = ? ORDER BY updated_at DESC LIMIT 20)',
          [note.id, note.id],
        );
      });
      await _deletedRecordService.clearDeletion(
        entityType: DeletedRecordService.entityNote,
        entityId: note.id,
      );
      CloudSyncService.instance.scheduleSync();
      unawaited(
        CloudSyncService.instance.pushLocalRecordNow(
          entityType: DeletedRecordService.entityNote,
          localId: note.id,
        ),
      );
    });
  }

  Future<void> archiveNote(String id) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      await db.update(
        'notes',
        {
          'archived_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      CloudSyncService.instance.scheduleSync();
      unawaited(
        CloudSyncService.instance.pushLocalRecordNow(
          entityType: DeletedRecordService.entityNote,
          localId: id,
        ),
      );
    });
  }

  Future<void> restoreNote(String id) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      await db.update(
        'notes',
        {'archived_at': null, 'updated_at': DateTime.now().toIso8601String()},
        where: 'id = ?',
        whereArgs: [id],
      );
      CloudSyncService.instance.scheduleSync();
      unawaited(
        CloudSyncService.instance.pushLocalRecordNow(
          entityType: DeletedRecordService.entityNote,
          localId: id,
        ),
      );
    });
  }

  Future<void> deleteNotes(Iterable<String> ids) {
    return AppMaintenance.guardWrite(() async {
      if (ids.isEmpty) {
        return;
      }
      final db = await LocalDatabase.instance.database;
      final idList = ids.toSet().toList(growable: false);
      final placeholders = List.filled(idList.length, '?').join(',');
      await db.transaction((txn) async {
        await txn.delete(
          'notes',
          where: 'id IN ($placeholders)',
          whereArgs: idList,
        );
        for (final id in idList) {
          await _deletedRecordService.recordDeletion(
            entityType: DeletedRecordService.entityNote,
            entityId: id,
            executor: txn,
          );
        }
      });
      CloudSyncService.instance.scheduleSync();
      for (final id in idList) {
        unawaited(
          CloudSyncService.instance.pushLocalRecordNow(
            entityType: DeletedRecordService.entityNote,
            localId: id,
          ),
        );
      }
    });
  }

  Future<List<NoteItem>> _loadNotes({required bool archived}) async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'notes',
      where: archived ? 'archived_at IS NOT NULL' : 'archived_at IS NULL',
      orderBy: 'updated_at DESC',
    );

    return rows
        .map(
          (row) => NoteItem(
            id: row['id'] as String,
            title: row['title'] as String,
            deltaJson: row['delta_json'] as String,
            plainTextPreview: row['plain_text_preview'] as String,
            createdAt: DateTime.parse(row['created_at'] as String),
            updatedAt: DateTime.parse(row['updated_at'] as String),
            archivedAt: row['archived_at'] == null
                ? null
                : DateTime.parse(row['archived_at'] as String),
          ),
        )
        .toList();
  }
}
