import 'dart:async';

import '../features/planner/planner_schema.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'restore_journal.dart';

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
  Database? _database;
  bool _exclusiveMaintenance = false;
  int _maintenanceGeneration = 0;
  LocalDatabaseLease? _maintenanceLease;
  int _openingCount = 0;
  Completer<void>? _opensIdle;
  _ExclusiveAccessToken? _activeExclusiveToken;
  static final Object _exclusiveZoneKey = Object();

  @visibleForTesting
  static Future<void> Function()? debugBeforePublishOpenedDatabase;

  @visibleForTesting
  static Future<void> Function()? debugOnWaitingForOpenConnections;
  Completer<void>? _maintenanceReleased;

  /// Starts an exclusive maintenance window (restore/export swap). Throws if
  /// one is already active instead of overwriting the waiting completers.
  Future<LocalDatabaseLease> acquireExclusiveMaintenance() async {
    while (_exclusiveMaintenance) {
      final released = _maintenanceReleased;
      if (released != null) await released.future;
    }
    return beginExclusiveMaintenance();
  }

  Future<LocalDatabaseLease> beginExclusiveMaintenance() async {
    if (_exclusiveMaintenance) {
      throw StateError('Exclusive database maintenance is already active.');
    }
    _exclusiveMaintenance = true;
    _maintenanceGeneration++;
    _maintenanceReleased = Completer<void>();
    final lease = LocalDatabaseLease._();
    _maintenanceLease = lease;
    if (_openingCount > 0) {
      final hook = debugOnWaitingForOpenConnections;
      if (hook != null) await hook();
      final idle = Completer<void>();
      _opensIdle = idle;
      await idle.future;
    }
    return lease;
  }

  void endExclusiveMaintenance(LocalDatabaseLease lease) {
    if (!identical(lease, _maintenanceLease) || lease._ended) {
      throw StateError('Invalid or already released maintenance lease.');
    }
    lease._ended = true;
    _maintenanceLease = null;
    _exclusiveMaintenance = false;
    _maintenanceGeneration++;
    final released = _maintenanceReleased;
    _maintenanceReleased = null;
    if (released != null && !released.isCompleted) released.complete();
  }

  bool get isInExclusiveMaintenance => _exclusiveMaintenance;

  bool get _hasExclusiveAccess {
    final token = Zone.current[_exclusiveZoneKey];
    return token is _ExclusiveAccessToken &&
        token.active &&
        identical(token, _activeExclusiveToken);
  }

  /// Runs [action] with access to the database only for the holder of [lease]
  /// and only while no other exclusive call is active. Access is scoped to
  /// this async Zone and invalidated when the call completes.
  Future<T> runExclusive<T>(
    LocalDatabaseLease lease,
    Future<T> Function() action,
  ) async {
    if (!_exclusiveMaintenance ||
        lease._ended ||
        !identical(lease, _maintenanceLease)) {
      throw StateError('Invalid or expired database maintenance lease.');
    }
    if (_activeExclusiveToken != null) {
      throw StateError('Exclusive database access is already in progress.');
    }
    final token = _ExclusiveAccessToken();
    _activeExclusiveToken = token;
    try {
      return await runZoned(action, zoneValues: {_exclusiveZoneKey: token});
    } finally {
      token.active = false;
      if (identical(_activeExclusiveToken, token)) {
        _activeExclusiveToken = null;
      }
    }
  }

  Future<String> get databasePath async {
    final databasesPath = await getDatabasesPath();
    return p.join(databasesPath, _databaseName);
  }

  Future<void> recoverForDatabaseOpen() {
    return RestoreJournal.runWithJournalLock(
      (lease) => RestoreJournal.recoverIfNeeded(lease: lease),
    );
  }

  Future<Database> get database async {
    while (true) {
      if (_exclusiveMaintenance && !_hasExclusiveAccess) {
        final released = _maintenanceReleased;
        if (released != null) await released.future;
        continue;
      }
      final generation = _maintenanceGeneration;
      if (!_hasExclusiveAccess) {
        if (RestoreJournal.isInsideJournalLease) {
          throw StateError(
            'Database access inside journal lock requires a maintenance lease.',
          );
        }
        final existing = _database;
        if (existing != null && existing.isOpen) {
          return existing;
        }
        await recoverForDatabaseOpen();
        if (_maintenanceGeneration != generation) continue;
        if (_exclusiveMaintenance && !_hasExclusiveAccess) continue;
      } else {
        final existing = _database;
        if (existing != null && existing.isOpen) {
          return existing;
        }
      }

      final databasePath = await this.databasePath;
      if (_maintenanceGeneration != generation) continue;
      if (_exclusiveMaintenance && !_hasExclusiveAccess) continue;
      _openingCount++;
      try {
        final opened = await openDatabase(
          databasePath,
          version: _databaseVersion,
          onCreate: (db, version) async {
            await _createTables(db);
            await db.execute(_mediaTable);
            await db.execute(_plannerTable);
            await createPlannerSyncSchema(db);
          },
          onUpgrade: migrateDatabase,
        );
        final hook = debugBeforePublishOpenedDatabase;
        if (hook != null) await hook();
        if (_maintenanceGeneration != generation ||
            (_exclusiveMaintenance && !_hasExclusiveAccess)) {
          if (opened.isOpen) await opened.close();
          continue;
        }
        final current = _database;
        if (current != null && current.isOpen && !identical(current, opened)) {
          if (opened.isOpen) await opened.close();
          return current;
        }
        _database = opened;
        return opened;
      } finally {
        _openingCount--;
        if (_openingCount == 0) {
          final idle = _opensIdle;
          _opensIdle = null;
          if (idle != null && !idle.isCompleted) idle.complete();
        }
      }
    }
  }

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
      await _addFileAiTitleGeneratedAt(db);
    }
    if (oldVersion < 15) {
      await _addTodoAiTitleGeneratedAt(db);
      await _createFileCleanupQueue(db);
    }
  }

  Future<void> close() async {
    if (_exclusiveMaintenance &&
        !_hasExclusiveAccess &&
        !RestoreJournal.isInsideJournalLease) {
      throw StateError(
        'Database is locked by exclusive maintenance; close through its owner.',
      );
    }
    final database = _database;
    if (database == null) {
      return;
    }
    _database = null;
    await database.close();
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
    await _addFileAiTitleGeneratedAt(db);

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
    final columns = await db.rawQuery('PRAGMA table_info(file_tags)');
    final hasUpdatedAt = columns.any(
      (column) => column['name'] == 'updated_at',
    );
    if (!hasUpdatedAt) {
      await db.execute(
        "ALTER TABLE file_tags ADD COLUMN updated_at TEXT NOT NULL DEFAULT ''",
      );
    }
    await db.execute(
      "UPDATE file_tags SET updated_at = created_at WHERE updated_at = ''",
    );
  }

  static Future<void> _addFileTagSortOrder(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(file_tags)');
    final hasSortOrder = columns.any(
      (column) => column['name'] == 'sort_order',
    );
    if (!hasSortOrder) {
      await db.execute(
        'ALTER TABLE file_tags ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0',
      );
    }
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

  static Future<void> _addFileAiTitleGeneratedAt(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(file_items)');
    final hasAiTitleGeneratedAt = columns.any(
      (column) => column['name'] == 'ai_title_generated_at',
    );
    if (!hasAiTitleGeneratedAt) {
      await db.execute(
        'ALTER TABLE file_items ADD COLUMN ai_title_generated_at TEXT',
      );
    }
  }

  static Future<void> _addTodoAiTitleGeneratedAt(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(todo_items)');
    if (columns.isEmpty) return; // Synthetic legacy fixture without todo table.
    final hasColumn = columns.any(
      (column) => column['name'] == 'ai_title_generated_at',
    );
    if (!hasColumn) {
      await db.execute(
        'ALTER TABLE todo_items ADD COLUMN ai_title_generated_at TEXT',
      );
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

class _ExclusiveAccessToken {
  bool active = true;
}

class LocalDatabaseLease {
  LocalDatabaseLease._();
  bool _ended = false;

  /// A lease that was never issued by [LocalDatabase], for negative tests.
  factory LocalDatabaseLease.debugForTestOnly() => LocalDatabaseLease._();
}
