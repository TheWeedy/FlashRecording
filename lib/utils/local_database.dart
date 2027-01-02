import 'dart:async';

import '../features/planner/planner_schema.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'restore_journal.dart';
import 'storage/database_session.dart';

export 'storage/database_session.dart' show LocalDatabaseLease;

class LocalDatabase {
  LocalDatabase._();

  static final LocalDatabase instance = LocalDatabase._();

  static const _databaseName = 'record_my_time.db';
  static const _databaseVersion = 15;
  static int get currentVersion => _databaseVersion;

  static const _mediaTable =
      'CREATE TABLE IF NOT EXISTS note_media_chunks(id TEXT PRIMARY KEY, bytes BLOB NOT NULL)';
  static const _plannerTable =
      'CREATE TABLE planner_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)';

  static final _session = DatabaseSession.shared;

  @visibleForTesting
  static Future<void> Function()? debugBeforePublishOpenedDatabase;

  @visibleForTesting
  static set debugOnWaitingForOpenConnections(Future<void> Function()? hook) =>
      _session.onWaiting = hook;

  bool get isInExclusiveMaintenance => _session.locked;
  Future<LocalDatabaseLease> acquireExclusiveMaintenance() =>
      _session.acquire(wait: true);
  Future<LocalDatabaseLease> beginExclusiveMaintenance() => _session.acquire();
  void endExclusiveMaintenance(LocalDatabaseLease lease) =>
      _session.release(lease);
  Future<T> runExclusive<T>(
    LocalDatabaseLease lease,
    Future<T> Function() action,
  ) => _session.exclusive(lease, action);
  Future<void> close() => _session.close();

  Future<String> get databasePath async {
    final databasesPath = await getDatabasesPath();
    return p.join(databasesPath, _databaseName);
  }

  Future<void> recoverForDatabaseOpen() {
    return RestoreJournal.runWithJournalLock(
      (lease) => RestoreJournal.recoverIfNeeded(lease: lease),
    );
  }

  Future<Database> get database => _session.open(
    recover: recoverForDatabaseOpen,
    insideJournal: () => RestoreJournal.isInsideJournalLease,
    beforePublish: debugBeforePublishOpenedDatabase,
    connect: () async => openDatabase(
      await databasePath,
      version: _databaseVersion,
      onCreate: (db, version) async {
        await _createTables(db);
        await db.execute(_mediaTable);
        await db.execute(_plannerTable);
        await createPlannerSyncSchema(db);
      },
      onUpgrade: migrateDatabase,
    ),
  );

  /// Shared with backup validation so restored databases are migrated in a
  /// temporary file before the live database is replaced.
  static Future<void> migrateDatabase(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 13) await db.execute(_plannerTable);
    if (oldVersion < 14) await createPlannerSyncSchema(db);
    if (oldVersion < 12) await db.execute(_mediaTable);
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE todo_items (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          metric_type TEXT NOT NULL,
          progress_value INTEGER NOT NULL DEFAULT 0,
          is_system INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          archived_at TEXT
        )
      ''');
    }
    if (oldVersion < 3) {
      await db.execute(
        'ALTER TABLE time_events ADD COLUMN linked_todo_id TEXT',
      );
      await db.execute(
        'ALTER TABLE time_events ADD COLUMN linked_todo_title TEXT',
      );
      await db.execute(
        "ALTER TABLE time_events ADD COLUMN record_mode TEXT NOT NULL DEFAULT 'duration'",
      );
    }
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE notes (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          delta_json TEXT NOT NULL,
          plain_text_preview TEXT NOT NULL DEFAULT '',
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          archived_at TEXT
        )
      ''');
    }
    if (oldVersion < 5) {
      await db.execute(
        'ALTER TABLE todo_items ADD COLUMN color_value INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 6) {
      await db.execute(
        'ALTER TABLE todo_items ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 7) {
      await db.execute('ALTER TABLE time_events ADD COLUMN updated_at TEXT');
      await db.execute(
        'UPDATE time_events SET updated_at = added_at WHERE updated_at IS NULL',
      );
      await db.execute('ALTER TABLE todo_items ADD COLUMN updated_at TEXT');
      await db.execute(
        'UPDATE todo_items SET updated_at = created_at WHERE updated_at IS NULL',
      );
      await db.execute('''
        CREATE TABLE deleted_records (
          record_key TEXT PRIMARY KEY,
          entity_type TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          deleted_at TEXT NOT NULL
        )
      ''');
    }
    if (oldVersion < 8) {
      await _createFileLibraryTables(db);
    }
    if (oldVersion < 9) {
      await _addFileTagUpdatedAt(db);
    }
    if (oldVersion < 10) {
      await _addFileTagSortOrder(db);
    }
    if (oldVersion < 11) {
      await _addColumn(db, 'file_items', 'ai_title_generated_at TEXT');
    }
    if (oldVersion < 15) {
      await _addColumn(db, 'todo_items', 'ai_title_generated_at TEXT');
      await _createFileCleanupQueue(db);
    }
  }

  Future<void> _createTables(Database db) async {
    await db.execute('''
      CREATE TABLE time_events (
        id TEXT PRIMARY KEY,
        hours INTEGER NOT NULL,
        minutes INTEGER NOT NULL,
        description TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        added_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        type TEXT NOT NULL,
        linked_todo_id TEXT,
        linked_todo_title TEXT,
        record_mode TEXT NOT NULL DEFAULT 'duration'
      )
    ''');

    await db.execute('''
      CREATE TABLE todo_items (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        metric_type TEXT NOT NULL,
        progress_value INTEGER NOT NULL DEFAULT 0,
        is_system INTEGER NOT NULL DEFAULT 0,
        color_value INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        ai_title_generated_at TEXT,
        archived_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE notes (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        delta_json TEXT NOT NULL,
        plain_text_preview TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        archived_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE deleted_records (
        record_key TEXT PRIMARY KEY,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        deleted_at TEXT NOT NULL
      )
    ''');

    await _createFileLibraryTables(db);
  }

  static Future<void> _createFileLibraryTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS file_items (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        kind TEXT NOT NULL,
        mime_type TEXT NOT NULL DEFAULT '',
        original_url TEXT NOT NULL DEFAULT '',
        local_path TEXT NOT NULL DEFAULT '',
        markdown_path TEXT NOT NULL DEFAULT '',
        plain_text_preview TEXT NOT NULL DEFAULT '',
        size_bytes INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        archived_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS file_tags (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await _addFileTagUpdatedAt(db);
    await _addFileTagSortOrder(db);
    await _addColumn(db, 'file_items', 'ai_title_generated_at TEXT');

    await _createFileCleanupQueue(db);

    await db.execute('''
      CREATE TABLE IF NOT EXISTS file_item_tags (
        file_item_id TEXT NOT NULL,
        tag_id TEXT NOT NULL,
        PRIMARY KEY (file_item_id, tag_id),
        FOREIGN KEY (file_item_id) REFERENCES file_items(id) ON DELETE CASCADE,
        FOREIGN KEY (tag_id) REFERENCES file_tags(id) ON DELETE CASCADE
      )
    ''');
  }

  static Future<void> _addFileTagUpdatedAt(Database db) async {
    await _addColumn(db, 'file_tags', "updated_at TEXT NOT NULL DEFAULT ''");
    await db.execute(
      "UPDATE file_tags SET updated_at = created_at WHERE updated_at = ''",
    );
  }

  static Future<void> _addFileTagSortOrder(Database db) async {
    await _addColumn(db, 'file_tags', 'sort_order INTEGER NOT NULL DEFAULT 0');
    final rows = await db.query(
      'file_tags',
      columns: ['id'],
      orderBy: 'name COLLATE NOCASE ASC, created_at ASC',
    );
    final batch = db.batch();
    for (var index = 0; index < rows.length; index++) {
      batch.update(
        'file_tags',
        {'sort_order': index},
        where: 'id = ? AND sort_order = 0',
        whereArgs: [rows[index]['id']],
      );
    }
    await batch.commit(noResult: true);
  }

  static Future<void> _addColumn(
    Database db,
    String table,
    String definition,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    if (columns.isNotEmpty &&
        !columns.any((c) => c['name'] == definition.split(' ').first)) {
      await db.execute('ALTER TABLE $table ADD COLUMN $definition');
    }
  }

  static Future<void> _createFileCleanupQueue(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS file_cleanup_queue (
        path TEXT PRIMARY KEY,
        created_at TEXT NOT NULL
      )
    ''');
  }
}
