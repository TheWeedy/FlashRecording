import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../../features/planner/planner_schema.dart';
import '../deleted_record_service.dart';
import '../local_database.dart';
import '../managed_file_cleanup.dart';
import '../managed_file_paths.dart';
import '../storage/knowledge_files.dart';
import 'sync_record.dart';

/// Scope one store to one sync. Record side effects only after SQL commits.
class SyncStore {
  static const _fileItem = DeletedRecordService.entityFileItem;
  static const _fileTag = DeletedRecordService.entityFileTag;
  static const _todoItem = DeletedRecordService.entityTodoItem;
  static const tables = {
    planDefinitions: (table: 'plan_definitions', orderBy: 'id'),
    planCheckins: (table: 'plan_checkins', orderBy: 'id'),
    DeletedRecordService.entityTimeEvent: (
      table: 'time_events',
      orderBy: 'added_at DESC',
    ),
    _todoItem: (table: 'todo_items', orderBy: 'sort_order ASC, created_at ASC'),
    DeletedRecordService.entityNote: (
      table: 'notes',
      orderBy: 'updated_at DESC',
    ),
    _fileItem: (table: 'file_items', orderBy: 'updated_at DESC'),
    _fileTag: (
      table: 'file_tags',
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    ),
  };

  late final _base = ManagedFilePaths.basePath();
  final plans = <String>{};
  bool _todosChanged = false;
  bool _cleanup = false;

  Future<SyncRecord?> one(
    String kind,
    String id, {
    DatabaseExecutor? executor,
  }) async => (await load(kind: kind, id: id, executor: executor))['$kind:$id'];

  Future<Map<String, SyncRecord>> load({
    String? kind,
    String? id,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await LocalDatabase.instance.database;
    final records = <String, SyncRecord>{};
    final tags = <String, List<String>>{};
    if (kind == null || kind == _fileItem) {
      for (final row in await db.query(
        'file_item_tags',
        columns: ['file_item_id', 'tag_id'],
        where: id == null ? null : 'file_item_id=?',
        whereArgs: id == null ? null : [id],
        orderBy: 'tag_id ASC',
      )) {
        (tags[row['file_item_id'] as String] ??= []).add(
          row['tag_id'] as String,
        );
      }
    }
    for (final entry in tables.entries) {
      if (kind != null && kind != entry.key) continue;
      final rows = await db.query(
        entry.value.table,
        orderBy: entry.value.orderBy,
        where: id == null ? null : 'id=?',
        whereArgs: id == null ? null : [id],
      );
      for (final row in rows) {
        final key = '${row['id'] ?? ''}';
        if (key.isEmpty) continue;
        final payload = Map<String, dynamic>.of(row);
        if (entry.key == _fileItem) {
          final text = await _readFileItemMarkdownContent(row);
          payload.addAll({
            'local_path': '',
            'markdown_path': '',
            'tag_ids': tags[key] ?? <String>[],
            'markdown_content': text,
            if (text == '' && row['kind'] != 'text') 'markdown_state': 'empty',
          });
        }
        final record = SyncRecord(
          entityType: entry.key,
          localId: key,
          payload: payload,
          updatedAt: SyncRecord.timestamp(row),
        );
        records[record.key] = record;
      }
    }
    for (final row in await db.query(
      'deleted_records',
      where: id == null ? null : 'record_key=?',
      whereArgs: id == null ? null : ['$kind:$id'],
    )) {
      final type = '${row['entity_type']}', key = '${row['entity_id'] ?? ''}';
      if (!tables.containsKey(type) || key.isEmpty) continue;
      final stamp =
          DateTime.tryParse('${row['deleted_at']}') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final marker = SyncRecord(
        entityType: type,
        localId: key,
        payload: const {},
        updatedAt: stamp,
        deletedAt: stamp,
      );
      if (SyncRecord.decide(records[marker.key], marker) == SyncDecision.pull) {
        records[marker.key] = marker;
      }
    }
    return records;
  }

  Future<String?> _readFileItemMarkdownContent(Map<String, Object?> row) async {
    final basePath = await _base;
    final markdownPath = ManagedFilePaths.resolve(
      '${row['markdown_path'] ?? ''}',
      basePath,
    );
    final localPath = ManagedFilePaths.resolve(
      '${row['local_path'] ?? ''}',
      basePath,
    );
    final kind = '${row['kind'] ?? ''}'.trim();
    final candidates = <String>[
      if (markdownPath.isNotEmpty) markdownPath,
      if (kind == 'text' && localPath.isNotEmpty && localPath != markdownPath)
        localPath,
    ];
    if (candidates.isEmpty) return null;
    for (final path in candidates) {
      try {
        final file = File(path);
        if (await file.exists()) {
          return await file.readAsString();
        }
      } catch (_) {
        // Unreadable local files send null (no content provided) rather than
        // an empty string that would erase the remote copy.
      }
    }
    return null;
  }

  /// A concurrent edit can change the winner. Return only a fresh local
  /// winner to the transport, never the old pre-fetch snapshot.
  Future<SyncRecord?> apply(SyncRecord remote) async {
    final db = await LocalDatabase.instance.database;
    final basePath = await _base;
    String? created;
    bool applied = false, cleanup = false;
    try {
      final winner = await db.transaction<SyncRecord?>((txn) async {
        final current = await one(
          remote.entityType,
          remote.localId,
          executor: txn,
        );
        switch (SyncRecord.decide(current, remote)) {
          case SyncDecision.unchanged:
            return null;
          case SyncDecision.push:
            return current;
          case SyncDecision.pull:
            cleanup = remote.isDeleted
                ? await _applyRemoteDelete(txn, remote)
                : await _applyRemoteUpsert(
                    txn,
                    remote,
                    basePath,
                    onFileCreated: (path) => created = path,
                  );
            applied = true;
            return null;
        }
      });
      if (applied) {
        if (planKinds.contains(remote.entityType)) {
          plans.add(remote.localId.split(':').first);
        }
        _todosChanged |= remote.entityType == _todoItem;
        _cleanup |= cleanup;
      }
      return winner;
    } catch (_) {
      // The outcome of a failed COMMIT can be unknown; never unlink a file
      // whose successful installation has not been ruled out.
      if (!applied && created != null) {
        try {
          await File(created!).delete();
        } on FileSystemException {
          /* Already removed or temporarily unavailable. */
        }
      }
      rethrow;
    }
  }

  Future<void> finish() async {
    if (_cleanup) {
      try {
        await ManagedFileCleanup.drain();
      } catch (_) {
        // Already durable in file_cleanup_queue; retry on next startup.
      }
    }
    if (_todosChanged) await _normalizeTodoSortOrder();
  }

  Future<bool> _applyRemoteDelete(Transaction txn, SyncRecord remote) async {
    final spec = tables[remote.entityType]!;
    if (remote.entityType == _fileItem) {
      final existing = await txn.query(
        'file_items',
        columns: ['local_path', 'markdown_path'],
        where: 'id = ?',
        whereArgs: [remote.localId],
        limit: 1,
      );
      final paths = <String>[];
      if (existing.isNotEmpty) {
        final local = '${existing.first['local_path'] ?? ''}';
        final markdown = '${existing.first['markdown_path'] ?? ''}';
        if (local.isNotEmpty) paths.add(local);
        if (markdown.isNotEmpty && markdown != local) paths.add(markdown);
      }
      if (paths.isNotEmpty) {
        await ManagedFileCleanup.enqueue(
          txn,
          paths,
          timestamp: DateTime.now().toUtc().toIso8601String(),
        );
      }
      await txn.delete(
        'file_item_tags',
        where: 'file_item_id = ?',
        whereArgs: [remote.localId],
      );
    } else if (remote.entityType == _fileTag) {
      await txn.delete(
        'file_item_tags',
        where: 'tag_id = ?',
        whereArgs: [remote.localId],
      );
    }
    await txn.delete(spec.table, where: 'id = ?', whereArgs: [remote.localId]);
    await DeletedRecordService().recordDeletion(
      entityType: remote.entityType,
      entityId: remote.localId,
      deletedAt: remote.deletedAt,
      executor: txn,
    );
    return remote.entityType == _fileItem;
  }

  Future<bool> _applyRemoteUpsert(
    Transaction txn,
    SyncRecord remote,
    String basePath, {
    void Function(String absolute)? onFileCreated,
  }) async {
    final spec = tables[remote.entityType]!;
    // Use the ID whose version was checked, even for legacy payloads.
    final payload = {...remote.payload, 'id': remote.localId};
    if (planKinds.contains(remote.entityType)) {
      if (remote.entityType == planDefinitions) {
        await txn.insert('plan_keys', {
          'plan_id': remote.localId,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      } else {
        if (remote.localId != '${payload["plan_id"]}:${payload["day"]}') {
          throw const FormatException('打卡记录标识不匹配');
        }
      }
    }
    final tagIds = payload.remove('tag_ids');
    final markdownContent = payload.remove('markdown_content');
    await DeletedRecordService().clearDeletion(
      entityType: remote.entityType,
      entityId: remote.localId,
      executor: txn,
    );

    var cleanupQueued = false;
    if (remote.entityType == _fileItem) {
      final existing = await txn.query(
        'file_items',
        columns: ['local_path', 'markdown_path'],
        where: 'id = ?',
        whereArgs: [remote.localId],
        limit: 1,
      );
      final existingLocalPath = existing.isNotEmpty
          ? '${existing.first['local_path'] ?? ''}'
          : '';
      final existingMarkdownPath = existing.isNotEmpty
          ? '${existing.first['markdown_path'] ?? ''}'
          : '';
      payload['local_path'] = existingLocalPath;
      payload['markdown_path'] = existingMarkdownPath;
      if (markdownContent is String) {
        final kind = '${payload['kind'] ?? ''}';
        final file = await KnowledgeFiles.markdown(
          itemId: remote.localId,
          preferredPath: existingMarkdownPath,
          directoryName: kind == 'web' ? 'web_markdown' : 'text',
          content: markdownContent,
        );
        onFileCreated?.call(file.path);
        final stored = ManagedFilePaths.encode(file.path, basePath);
        payload['markdown_path'] = stored;
        if (kind == 'text' &&
            (existingLocalPath.isEmpty ||
                existingLocalPath == existingMarkdownPath)) {
          payload['local_path'] = stored;
        }
        if ((payload['size_bytes'] as Object?) == null ||
            '${payload['size_bytes']}'.isEmpty ||
            '${payload['size_bytes']}' == '0') {
          payload['size_bytes'] = await file.length();
        }
        if (existingMarkdownPath.isNotEmpty && existingMarkdownPath != stored) {
          await ManagedFileCleanup.enqueue(txn, [
            existingMarkdownPath,
          ], timestamp: DateTime.now().toUtc().toIso8601String());
          cleanupQueued = true;
        }
      }
    }
    if (remote.entityType == _fileItem || remote.entityType == _todoItem) {
      final columns = await _tableColumns(txn, spec.table);
      payload.removeWhere((key, _) => !columns.contains(key));
    }

    await txn.insert(
      spec.table,
      payload,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    if (remote.entityType == _fileItem && tagIds is List) {
      await txn.delete(
        'file_item_tags',
        where: 'file_item_id = ?',
        whereArgs: [remote.localId],
      );
      final batch = txn.batch();
      for (final tagId in tagIds) {
        batch.insert('file_item_tags', {
          'file_item_id': remote.localId,
          'tag_id': '$tagId',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    }
    return cleanupQueued;
  }

  Future<Set<String>> _tableColumns(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {
      for (final row in rows)
        if (row['name'] is String) row['name'] as String,
    };
  }

  Future<void> _normalizeTodoSortOrder() async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'todo_items',
      columns: ['id'],
      orderBy: 'sort_order ASC, is_system DESC, created_at ASC',
    );
    final batch = db.batch();
    for (var index = 0; index < rows.length; index++) {
      batch.update(
        'todo_items',
        {'sort_order': index},
        where: 'id = ?',
        whereArgs: [rows[index]['id']],
      );
    }
    await batch.commit(noResult: true);
  }
}
