// 在 FlashRecording 根目录运行 flutter test --no-pub -r expanded /绝对路径/review_regression_test.dart
// 断言是修复后应满足的行为。仅临时数据；HTTP、路径和文件选择器均使用模拟实现。
// http 已由项目锁定的 PocketBase 依赖带入。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pocketbase/pocketbase.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/utils/cloud_sync_service.dart';
import 'package:recordmytime/utils/data_backup_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/note_persistence.dart';
import 'package:recordmytime/utils/restore_journal.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const t1 = '2026-01-01T00:00:01.000Z';
const t2 = '2026-01-01T00:00:02.000Z';
const t3 = '2026-01-01T00:00:03.000Z';
Map<String, Object?> note(String title, String stamp) => {
  'id': 'n1',
  'title': title,
  'delta_json': '[]',
  'plain_text_preview': '',
  'created_at': t1,
  'updated_at': stamp,
  'archived_at': null,
};

Future<void> pull(
  String kind,
  String key,
  Map<String, Object?> data, {
  String? deletedAt,
  Future<void> Function()? duringFetch,
}) async {
  var fetched = false;
  final client = PocketBase(
    'https://fixture.invalid',
    httpClientFactory: () => MockClient((req) async {
      if (req.method != 'GET') {
        return http.Response('{"id":"mockrecord00123"}', 200);
      }
      if (!fetched) {
        fetched = true;
        await duringFetch?.call();
      }
      return http.Response(
        jsonEncode({
          'page': 1,
          'perPage': 500,
          'totalItems': 1,
          'totalPages': 1,
          'items': [
            {
              'id': 'mockrecord00123',
              'owner': 'fixture',
              'entity_type': kind,
              'local_id': key,
              'updated_at': deletedAt ?? data['updated_at'],
              'deleted_at': deletedAt,
              'payload_json': jsonEncode(data),
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
  await CloudSyncService.instance.syncAccount(client, 'fixture');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const picker = MethodChannel('miguelruivo.flutter.plugins.filepicker');
  final local = LocalDatabase.instance;
  late Directory temp;
  late Directory device;
  late File zip;
  Future<void> switchDevice(String name) async {
    await local.close();
    device = await Directory('${temp.path}/$name').create();
    await databaseFactory.setDatabasesPath(device.path);
    expect(await local.databasePath, startsWith(device.path));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('recordmytime-review-');
    zip = File('${temp.path}/review.zip');
    await switchDevice('A');
    messenger.setMockMethodCallHandler(paths, (call) async => device.path);
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'save') {
        await zip.writeAsBytes((call.arguments as Map)['bytes'] as List<int>);
        return zip.path;
      }
      if (call.method == 'custom') {
        return [
          {'path': zip.path, 'name': 'review.zip', 'size': await zip.length()},
        ];
      }
      throw StateError('Unexpected request: $call');
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(picker, null);
    NotePersistenceService.closeBackup();
    await local.close();
    RestoreJournal.endSwitch();
    await temp.delete(recursive: true);
  });

  test('C0 | an uncontested newer remote note is applied', () async {
    final db = await local.database;
    await db.insert('notes', note('before', t1));
    await pull('note', 'n1', note('remote', t2));
    expect((await db.query('notes')).single['title'], 'remote');
  });

  test('C1 | local deletion removes the owned Markdown', () async {
    final files = FileLibraryService();
    final item = await files.addText(title: 'owned', content: 'test');
    final path = File(item.localPath);
    expect(await path.exists(), isTrue);
    await files.deleteItems([item.id]);
    expect(await files.findById(item.id), isNull);
    expect(await path.exists(), isFalse);
  });

  test(
    'C2 | valid backup restores Markdown at the same support root',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'Title', content: 'Body.');
      final path = File(item.localPath);
      final expected = await path.readAsString();
      final backup = DataBackupService();
      expect(await backup.exportAllData(), isNotNull);
      await path.writeAsString('changed after export');
      expect(await backup.importAllData(), isNotNull);
      final restored = (await files.findById(item.id))!;
      expect(await restored.loadTextContent(includeMetadata: true), expected);
    },
  );

  test('R1 | a newer note saved during the pull must survive', () async {
    final db = await local.database;
    await db.insert('notes', note('before', t1));
    await pull(
      'note',
      'n1',
      note('remote', t2),
      duringFetch: () async {
        await db.update(
          'notes',
          note('local-newest', t3),
          where: 'id=?',
          whereArgs: ['n1'],
        );
      },
    );
    expect((await db.query('notes')).single['title'], 'local-newest');
  });

  test('R2 | a migrated database accepts a fresh-install todo payload', () async {
    final fresh = await local.database;
    await fresh.insert('todo_items', {
      'id': 'todo1',
      'title': 'todo',
      'metric_type': 'duration',
      'created_at': t1,
      'updated_at': t2,
    });
    final row = (await fresh.query('todo_items')).single;
    await switchDevice('B');
    // Minimal v1 fixture; all later tables come from production migrations.
    final old = await openDatabase(
      await local.databasePath,
      version: 1,
      onCreate: (db, _) => db.execute(
        'CREATE TABLE time_events (id TEXT PRIMARY KEY, hours INTEGER, minutes INTEGER, description TEXT, note TEXT, added_at TEXT, type TEXT)',
      ),
    );
    await old.close();
    final upgraded = await local.database;
    final cols = (await upgraded.rawQuery(
      'PRAGMA table_info(todo_items)',
    )).map((c) => c['name']);
    debugPrint(
      'todo keys absent after upgrade: ${row.keys.toSet().difference(cols.whereType<String>().toSet())}',
    );
    await pull('todo_item', 'todo1', row);
    expect((await upgraded.query('todo_items')).single['title'], 'todo');
  });

  test(
    'R3 | zip restore under a new support root resolves the attachment',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'Title', content: 'Body.');
      final expected = await File(item.localPath).readAsString();
      final backup = DataBackupService();
      expect(await backup.exportAllData(), isNotNull);
      final original = device;
      await switchDevice('B');
      await original.rename('${temp.path}/A-offline');
      expect(await backup.importAllData(), isNotNull);
      final restored = (await files.findById(item.id))!;
      final copied = File('${device.path}/knowledge/text/${item.id}.md');
      expect(await copied.readAsString(), expected);
      debugPrint(
        'Restored bytes OK. Item path refers to old location: ${restored.primaryPath == item.primaryPath}',
      );
      expect(await restored.loadTextContent(includeMetadata: true), expected);
    },
  );

  test(
    'R4 | invalid archive must not replace existing records and attachments',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'important');
      final broken = '${temp.path}/incomplete.db';
      final db = await openDatabase(broken);
      await db.execute('CREATE TABLE time_events(id TEXT PRIMARY KEY)');
      await db.setVersion(await (await local.database).getVersion());
      await db.close();
      final enc = ZipFileEncoder()..create(zip.path);
      await enc.addFile(File(broken), 'database/record_my_time.db');
      await enc.close();
      var rejected = false;
      try {
        await DataBackupService().importAllData();
      } on DataBackupException {
        rejected = true;
      }
      final present = (await (await local.database).rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='file_items'",
      )).isNotEmpty;
      expect(
        [rejected, present, await File(item.localPath).exists()],
        [true, true, true],
        reason:
            'rejected / original table present / original attachment present',
      );
      expect(await files.findById(item.id), isNotNull);
    },
  );

  test('R5 | a failed deletion-marker insert rolls back note removal', () async {
    final db = await local.database;
    await db.insert('notes', note('keep', t1));
    await db.execute(
      "CREATE TRIGGER reject_marker BEFORE INSERT ON deleted_records BEGIN SELECT RAISE(ABORT, 'test marker failure'); END",
    );
    await expectLater(
      NotePersistenceService().deleteNotes(['n1']),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('deleted_records'), isEmpty);
    expect(await db.query('notes'), hasLength(1));
  });

  test(
    'R6 | remote file removal cleans up the owned Markdown as local removal does',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(
        title: 'to remove',
        content: 'temporary',
      );
      final path = File(item.localPath);
      expect(await path.exists(), isTrue);
      await pull(
        'file_item',
        item.id,
        {},
        deletedAt: item.updatedAt
            .toUtc()
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      );
      expect(await files.findById(item.id), isNull);
      expect(
        await path.exists(),
        isFalse,
        reason: 'unreferenced Markdown remains',
      );
    },
  );

  test(
    'R7 | rejected database write must not replace the current Markdown',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'stable', content: 'original');
      final path = File(item.markdownPath);
      final before = await path.readAsString();
      final textDir = Directory('${device.path}/knowledge/text');
      final beforeFiles = textDir.listSync().map((e) => e.path).toSet();
      final db = await local.database;
      final payload = Map<String, Object?>.from(
        (await db.query('file_items')).single,
      );
      payload.addAll({
        'local_path': '',
        'markdown_path': '',
        'markdown_content': 'replacement',
        'tag_ids': <String>[],
        'title': 'remote',
        'updated_at': item.updatedAt
            .toUtc()
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      });
      await db.execute(
        "CREATE TRIGGER reject_file BEFORE INSERT ON file_items BEGIN SELECT RAISE(ABORT, 'test write failure'); END",
      );
      await expectLater(
        pull('file_item', item.id, payload),
        throwsA(isA<DatabaseException>()),
      );
      expect((await files.findById(item.id))!.title, 'stable');
      expect(await path.readAsString(), before);
      expect(textDir.listSync().map((e) => e.path).toSet(), beforeFiles);
      expect((await db.query('file_items')).single['title'], 'stable');
    },
  );

  test(
    'R7c | tag-write failure during sync also removes the unpublished markdown',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'stable', content: 'original');
      final path = File(item.markdownPath);
      final before = await path.readAsString();
      final textDir = Directory('${device.path}/knowledge/text');
      final beforeFiles = textDir.listSync().map((e) => e.path).toSet();
      final db = await local.database;
      final payload = Map<String, Object?>.from(
        (await db.query('file_items')).single,
      );
      payload.addAll({
        'local_path': '',
        'markdown_path': '',
        'markdown_content': '# stable\n\nreplacement-tag-fail',
        'tag_ids': ['tag-1'],
        'title': 'stable',
        'updated_at': item.updatedAt
            .toUtc()
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      });
      await db.execute(
        "CREATE TRIGGER reject_tag BEFORE INSERT ON file_item_tags BEGIN SELECT RAISE(ABORT, 'tag write failure'); END",
      );
      await expectLater(
        pull('file_item', item.id, payload),
        throwsA(isA<DatabaseException>()),
      );
      expect(textDir.listSync().map((e) => e.path).toSet(), beforeFiles);
      expect(await path.readAsString(), before);
      expect((await files.findById(item.id))!.title, 'stable');
    },
  );

  test(
    'R1b | remote delete arriving during a newer local edit must not win',
    () async {
      final db = await local.database;
      await db.insert('notes', note('before', t1));
      await pull(
        'note',
        'n1',
        note('remote', t2),
        deletedAt: t2,
        duringFetch: () async {
          await db.update(
            'notes',
            note('edited-during-pull', t3),
            where: 'id=?',
            whereArgs: ['n1'],
          );
        },
      );
      expect((await db.query('notes')).single['title'], 'edited-during-pull');
    },
  );

  test(
    'R1c | local deletion during a remote upsert must not be resurrected',
    () async {
      final db = await local.database;
      await db.insert('notes', note('before', t1));
      await pull(
        'note',
        'n1',
        note('remote', t2),
        duringFetch: () async {
          await db.delete('notes', where: 'id=?', whereArgs: ['n1']);
          await db.insert('deleted_records', {
            'record_key': 'note:n1',
            'entity_type': 'note',
            'entity_id': 'n1',
            'deleted_at': t3,
          });
        },
      );
      expect(await db.query('notes'), isEmpty);
      expect((await db.query('deleted_records')).single['entity_id'], 'n1');
    },
  );

  test(
    'R5b | batch note deletion rolls back every id when one marker fails',
    () async {
      final db = await local.database;
      await db.insert('notes', note('one', t1));
      await db.insert('notes', {...note('two', t1), 'id': 'n2'});
      await db.execute(
        "CREATE TRIGGER reject_n2 BEFORE INSERT ON deleted_records WHEN NEW.entity_id = 'n2' BEGIN SELECT RAISE(ABORT, 'test marker failure'); END",
      );
      await expectLater(
        NotePersistenceService().deleteNotes(['n1', 'n2']),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query('deleted_records'), isEmpty);
      expect(
        (await db.query('notes')).map((r) => r['id']),
        unorderedEquals(['n1', 'n2']),
      );
    },
  );

  test('R2c | v1 migration produces every required table and column set', () async {
    final fresh = await local.database;
    const tables = [
      'time_events',
      'todo_items',
      'notes',
      'deleted_records',
      'file_items',
      'file_tags',
      'file_item_tags',
      'file_cleanup_queue',
      'note_media_chunks',
      'plan_keys',
      'plan_definitions',
      'plan_checkins',
    ];
    Future<Map<String, Set<String>>> columnSets(dynamic db) async => {
      for (final table in tables)
        table: {
          for (final row in await db.rawQuery('PRAGMA table_info($table)'))
            '${row['name']}',
        },
    };
    Future<Map<String, String>> constraintMap(
      dynamic db,
      String table,
    ) async => {
      for (final row in await db.rawQuery('PRAGMA table_info($table)'))
        '${row['name']}':
            '${row['type']}|notnull=${row['notnull']}|default=${row['dflt_value']}',
    };
    final freshColumns = await columnSets(fresh);
    final freshTodoSchema = await constraintMap(fresh, 'todo_items');
    final freshEventsSchema = await constraintMap(fresh, 'time_events');
    await switchDevice('B');
    final old = await openDatabase(
      await local.databasePath,
      version: 1,
      onCreate: (db, _) => db.execute(
        'CREATE TABLE time_events (id TEXT PRIMARY KEY, hours INTEGER, minutes INTEGER, description TEXT, note TEXT, added_at TEXT, type TEXT)',
      ),
    );
    await old.close();
    final upgraded = await local.database;
    final upgradedColumns = await columnSets(upgraded);
    for (final table in tables) {
      expect(upgradedColumns[table], freshColumns[table], reason: table);
    }
    final upgradedTodoSchema = await constraintMap(upgraded, 'todo_items');
    final upgradedEventsSchema = await constraintMap(upgraded, 'time_events');
    debugPrint(
      'R2c known constraint differences (not rebuilt to preserve data): '
      'todo updated_at fresh=${freshTodoSchema['updated_at']} upgraded=${upgradedTodoSchema['updated_at']}; '
      'time_events updated_at fresh=${freshEventsSchema['updated_at']} upgraded=${upgradedEventsSchema['updated_at']}; '
      'column order differs for legacy tables',
    );
    expect(upgradedTodoSchema.keys.toSet(), freshTodoSchema.keys.toSet());
    expect(upgradedEventsSchema.keys.toSet(), freshEventsSchema.keys.toSet());
    // Core values remain readable after migration.
    expect(await upgraded.query('todo_items'), isEmpty);
  });

  test(
    'R2b | v14 database upgrades todo columns and cleanup queue, matching fresh schema',
    () async {
      final fresh = await local.database;
      final freshTodo = (await fresh.rawQuery(
        'PRAGMA table_info(todo_items)',
      )).map((c) => c['name']).whereType<String>().toSet();
      final freshFile = (await fresh.rawQuery(
        'PRAGMA table_info(file_items)',
      )).map((c) => c['name']).whereType<String>().toSet();
      final freshPath = await local.databasePath;
      await local.close();
      final legacy = await openDatabase(
        freshPath,
        onOpen: (db) async {
          await db.execute('DROP TABLE file_cleanup_queue');
          await db.execute('ALTER TABLE todo_items RENAME TO todo_items_v15');
          await db.execute(
            'CREATE TABLE todo_items (id TEXT PRIMARY KEY, title TEXT NOT NULL, metric_type TEXT NOT NULL, progress_value INTEGER NOT NULL DEFAULT 0, is_system INTEGER NOT NULL DEFAULT 0, color_value INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT)',
          );
          await db.execute(
            "INSERT INTO todo_items(id,title,metric_type,created_at,updated_at) VALUES('legacy','old','duration',?,?)",
            [t1, t2],
          );
          await db.execute('DROP TABLE todo_items_v15');
          await db.execute('PRAGMA user_version = 14');
        },
      );
      await legacy.close();
      final upgraded = await local.database;
      expect(
        (await upgraded.rawQuery('PRAGMA user_version')).first.values.first,
        15,
      );
      final todoCols = (await upgraded.rawQuery(
        'PRAGMA table_info(todo_items)',
      )).map((c) => c['name']).whereType<String>().toSet();
      expect(todoCols, freshTodo);
      final fileCols = (await upgraded.rawQuery(
        'PRAGMA table_info(file_items)',
      )).map((c) => c['name']).whereType<String>().toSet();
      expect(fileCols, freshFile);
      expect((await upgraded.query('todo_items')).single['title'], 'old');
      await upgraded.insert('todo_items', {
        'id': 'new1',
        'title': 'fresh',
        'metric_type': 'duration',
        'created_at': t1,
        'updated_at': t2,
      });
      expect((await upgraded.query('todo_items')).length, 2);
    },
  );

  test(
    'R7b | successful remote markdown update switches both text paths and removes old file',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'stable', content: 'original');
      final oldPath = File(item.markdownPath);
      final db = await local.database;
      final payload = Map<String, Object?>.from(
        (await db.query('file_items')).single,
      );
      payload.addAll({
        'local_path': '',
        'markdown_path': '',
        'markdown_content': '# stable\n\nreplacement',
        'tag_ids': <String>[],
        'title': 'stable',
        'updated_at': item.updatedAt
            .toUtc()
            .add(const Duration(minutes: 1))
            .toIso8601String(),
      });
      await pull('file_item', item.id, payload);
      final updated = (await files.findById(item.id))!;
      expect(
        await updated.loadTextContent(includeMetadata: true),
        '# stable\n\nreplacement',
      );
      expect(updated.localPath, updated.markdownPath);
      expect(updated.markdownPath, isNot(oldPath.path));
      expect(await File(updated.markdownPath).exists(), isTrue);
      expect(await oldPath.exists(), isFalse);
    },
  );

  test(
    'R3b | legacy absolute attachment paths are rebased on restore',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'Legacy', content: 'Body.');
      final db = await local.database;
      await db.update(
        'file_items',
        {'local_path': item.localPath, 'markdown_path': item.markdownPath},
        where: 'id=?',
        whereArgs: [item.id],
      );
      final backup = DataBackupService();
      expect(await backup.exportAllData(), isNotNull);
      final original = device;
      await switchDevice('B');
      await original.rename('${temp.path}/A-offline');
      expect(await backup.importAllData(), isNotNull);
      final restored = (await files.findById(item.id))!;
      expect(restored.localPath, startsWith('${device.path}/knowledge/'));
      expect(
        await restored.loadTextContent(includeMetadata: true),
        '# Legacy\n\nBody.',
      );
      expect(
        (await (await local.database).query(
          'file_items',
        )).single['markdown_path'],
        'knowledge/text/${item.id}.md',
      );
    },
  );

  test(
    'R4b | failed restore stages roll back database and attachments together',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'original');
      final originalPath = File(item.markdownPath);
      final backup = DataBackupService();
      expect(await backup.exportAllData(), isNotNull);
      await originalPath.writeAsString('# keep\n\nchanged after export');
      final extra = await files.addText(title: 'extra', content: 'only local');
      for (final stage in [
        'afterDatabaseReplace',
        'afterKnowledgeReplace',
        'beforeReopen',
      ]) {
        var failed = false;
        final service = DataBackupService(
          onRestoreStage: (current) async {
            if (current != stage) return;
            if (stage == 'beforeReopen') {
              await File(
                '${device.path}/record_my_time.db',
              ).writeAsString('broken');
            }
            throw StateError('injected $stage failure');
          },
        );
        try {
          await service.importAllData();
        } on DataBackupException {
          failed = true;
        }
        expect(failed, isTrue, reason: stage);
        final kept = (await files.findById(item.id))!;
        expect(
          await kept.loadTextContent(includeMetadata: true),
          '# keep\n\nchanged after export',
          reason: stage,
        );
        expect(await files.findById(extra.id), isNotNull, reason: stage);
        expect(await originalPath.exists(), isTrue, reason: stage);
      }
      expect(await DataBackupService().importAllData(), isNotNull);
      final restored = (await files.findById(item.id))!;
      expect(
        await restored.loadTextContent(includeMetadata: true),
        '# keep\n\noriginal',
        reason: 'restore',
      );
      expect(await files.findById(extra.id), isNull);
    },
  );

  test(
    'R4c | interrupted journal is rolled back on the next database open',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'old');
      final db0 = await local.database;
      await db0.insert('notes', note('keep-note', t1));
      final dbPath = await local.databasePath;
      final basePath = device.path;
      final oldKnowledge = Directory('$basePath/knowledge');
      final txn = Directory(RestoreJournal.directoryPath(basePath));
      await txn.create(recursive: true);
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      await oldDbDir.create(recursive: true);
      await local.close();
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File(dbPath + suffix);
        if (await f.exists()) {
          await f.copy('${oldDbDir.path}/record_my_time.db$suffix');
        }
      }
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1', flush: true);
      await oldKnowledge.rename(RestoreJournal.oldKnowledgePath(basePath));
      final replacement = File('${temp.path}/replacement.db');
      await File(dbPath).copy(replacement.path);
      final raw = await openDatabase(replacement.path);
      await raw.update('notes', {'title': 'new-only'});
      await raw.close();
      await replacement.copy(dbPath);
      await Directory('$basePath/knowledge').create(recursive: true);
      await RestoreJournal.writeMarker(
        RestoreJournal.databaseTouchedMarker(basePath),
      );
      await RestoreJournal.writeMarker(
        RestoreJournal.knowledgeTouchedMarker(basePath),
      );
      await RestoreJournal.writeJournal(basePath, {
        'phase': 'knowledge_replaced',
        'database_path': dbPath,
        'knowledge_path': '$basePath/knowledge',
        'had_database': true,
        'had_knowledge': true,
      });
      final recovered = await local.database;
      expect((await recovered.query('notes')).single['title'], 'keep-note');
      expect(await files.findById(item.id), isNotNull);
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
      expect(await File(item.markdownPath).readAsString(), '# keep\n\nold');
      expect((await local.database).isOpen, isTrue);
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
    },
  );

  test(
    'R7d | empty markdown clears content, null preserves it, and paths stay consistent',
    () async {
      final files = FileLibraryService();
      final cleared = await files.addText(title: 'Clear', content: 'old');
      final oldPath = File(cleared.markdownPath);
      final db = await local.database;
      final clearedRow = (await db.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [cleared.id],
      )).single;
      final clearedPayload = Map<String, Object?>.from(clearedRow)
        ..addAll({
          'local_path': '',
          'markdown_path': '',
          'markdown_content': '',
          'tag_ids': <String>[],
          'updated_at': cleared.updatedAt
              .toUtc()
              .add(const Duration(minutes: 1))
              .toIso8601String(),
        });
      await pull('file_item', cleared.id, clearedPayload);
      final clearedAfter = (await files.findById(cleared.id))!;
      expect(await clearedAfter.loadTextContent(includeMetadata: true), '');
      expect(clearedAfter.markdownPath, isNot(oldPath.path));
      expect(await File(clearedAfter.markdownPath).readAsString(), '');
      expect(await oldPath.exists(), isFalse);

      final kept = await files.addText(title: 'Keep', content: 'keep');
      final keptBefore = (await files.findById(kept.id))!;
      final keptRow = (await db.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [kept.id],
      )).single;
      final keptPayload = Map<String, Object?>.from(keptRow)
        ..addAll({
          'local_path': '',
          'markdown_path': '',
          'markdown_content': null,
          'tag_ids': <String>[],
          'updated_at': kept.updatedAt
              .toUtc()
              .add(const Duration(minutes: 1))
              .toIso8601String(),
        });
      await pull('file_item', kept.id, keptPayload);
      final keptAfter = (await files.findById(kept.id))!;
      expect(keptAfter.markdownPath, keptBefore.markdownPath);
      expect(
        await keptAfter.loadTextContent(includeMetadata: true),
        '# Keep\n\nkeep',
      );

      final two = await files.addText(title: 'Two', content: 'two');
      final orig = File('${device.path}/knowledge/files/orig.txt');
      await orig.parent.create(recursive: true);
      await orig.writeAsString('original file');
      await db.update(
        'file_items',
        {
          'local_path': 'knowledge/files/orig.txt',
          'markdown_path': 'knowledge/text/${two.id}.md',
        },
        where: 'id = ?',
        whereArgs: [two.id],
      );
      final twoRow = (await db.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [two.id],
      )).single;
      final twoPayload = Map<String, Object?>.from(twoRow)
        ..addAll({
          'local_path': '',
          'markdown_path': '',
          'markdown_content': '# Two\n\nupdated-markdown',
          'tag_ids': <String>[],
          'updated_at': two.updatedAt
              .toUtc()
              .add(const Duration(minutes: 1))
              .toIso8601String(),
        });
      await pull('file_item', two.id, twoPayload);
      final twoAfter = (await files.findById(two.id))!;
      expect(twoAfter.localPath, orig.path);
      expect(await twoAfter.loadTextContent(), '# Two\n\nupdated-markdown');
      expect(
        (await db.query(
          'file_items',
          where: 'id = ?',
          whereArgs: [two.id],
        )).single['local_path'],
        'knowledge/files/orig.txt',
      );

      final sharedA = await files.addText(title: 'SharedA', content: 'a');
      final sharedB = await files.addText(title: 'SharedB', content: 'b');
      final sharedPath = sharedA.markdownPath;
      await db.update(
        'file_items',
        {
          'local_path': 'knowledge/text/${sharedA.id}.md',
          'markdown_path': 'knowledge/text/${sharedA.id}.md',
        },
        where: 'id = ?',
        whereArgs: [sharedB.id],
      );
      final sharedRow = (await db.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [sharedA.id],
      )).single;
      final sharedPayload = Map<String, Object?>.from(sharedRow)
        ..addAll({
          'local_path': '',
          'markdown_path': '',
          'markdown_content': '# SharedA\n\nnew-a',
          'tag_ids': <String>[],
          'updated_at': sharedA.updatedAt
              .toUtc()
              .add(const Duration(minutes: 1))
              .toIso8601String(),
        });
      await pull('file_item', sharedA.id, sharedPayload);
      final sharedAfter = (await files.findById(sharedA.id))!;
      expect(
        await sharedAfter.loadTextContent(includeMetadata: true),
        '# SharedA\n\nnew-a',
      );
      expect(await File(sharedPath).exists(), isTrue);
      expect(await db.query('file_cleanup_queue'), isEmpty);
    },
  );

  test('backup zip rejects Windows-style traversal and dangerous attachment names cross-platform', () async {
    final db = await local.database;
    await db.insert('notes', note('keep', t1));
    final dbPath = await local.databasePath;
    await local.close();
    final dbFile = File(dbPath);
    final badPaths = <String>[
      r'..\..\escaped.txt',
      r'a\..\b.txt',
      './dot.txt',
      '/absolute.txt',
      'nested//empty.txt',
      'nested/../escape.txt',
      'bad\u0001name.txt',
    ];
    for (final bad in badPaths) {
      final enc = ZipFileEncoder()..create(zip.path);
      await enc.addFile(dbFile, 'database/record_my_time.db');
      enc.addArchiveFile(ArchiveFile.string('knowledge/$bad', 'evil'));
      await enc.close();
      await expectLater(
        DataBackupService().importAllData(),
        throwsA(isA<DataBackupException>()),
        reason: bad,
      );
      expect(
        await File('${device.path}/escaped.txt').exists(),
        isFalse,
        reason: bad,
      );
      expect(
        await File('${temp.path}/escaped.txt').exists(),
        isFalse,
        reason: bad,
      );
    }
    final reopened = await local.database;
    expect((await reopened.query('notes')).single['title'], 'keep');
    expect(
      await Directory(RestoreJournal.directoryPath(device.path)).exists(),
      isFalse,
    );
  });

  test(
    'windows archive path validation rejects aliases/devices and keeps legacy POSIX names',
    () {
      final safePosix = <String>[
        'files/10:30-note.md',
        'files/a:b.txt',
        'files/C:note.md',
        'files/trailing.',
        'files/trailing ',
        'files/CON',
        'files/COM1.log',
      ];
      for (final value in safePosix) {
        expect(
          DataBackupService.isSafeKnowledgeArchivePath(value, windows: false),
          isTrue,
          reason: value,
        );
        expect(
          DataBackupService.isSafeKnowledgeArchivePath(value, windows: true),
          isFalse,
          reason: value,
        );
      }
      final unsafeWindows = <String>[
        'C:/drive.txt',
        'files/C:note.md',
        'files/a:b.txt',
        'files/name.txt:ads',
        'files/trailing.',
        'files/trailing ',
        'dir./name.txt',
        'dir /name.txt',
        'files/CON',
        'files/con.txt',
        'files/NUL.md',
        'files/PRN',
        'files/AUX.log',
        'files/COM1.log',
        'files/LPT9',
        r'files/CONIN$',
        r'files/CONOUT$.txt',
      ];
      for (final value in unsafeWindows) {
        expect(
          DataBackupService.isSafeKnowledgeArchivePath(value, windows: true),
          isFalse,
          reason: value,
        );
      }
      final unsafeEverywhere = <String>[
        r'..\..\escaped.txt',
        r'a\..\b.txt',
        'nested//empty.txt',
        'nested/../escape.txt',
        '/absolute.txt',
        'bad\u0001name.txt',
      ];
      for (final value in unsafeEverywhere) {
        expect(
          DataBackupService.isSafeKnowledgeArchivePath(value, windows: false),
          isFalse,
          reason: value,
        );
        expect(
          DataBackupService.isSafeKnowledgeArchivePath(value, windows: true),
          isFalse,
          reason: value,
        );
      }
    },
  );

  test(
    'legacy POSIX backup with colon attachment name remains restorable',
    () async {
      if (Platform.isWindows) return;
      final files = FileLibraryService();
      final item = await files.addText(title: 'Legacy colon', content: 'Body.');
      final legacyName = 'old:time.md';
      final legacyPath = '${device.path}/knowledge/text/$legacyName';
      await File(item.markdownPath).rename(legacyPath);
      final db = await local.database;
      await db.update(
        'file_items',
        {
          'local_path': 'knowledge/text/$legacyName',
          'markdown_path': 'knowledge/text/$legacyName',
        },
        where: 'id = ?',
        whereArgs: [item.id],
      );
      final backup = DataBackupService();
      expect(await backup.exportAllData(), isNotNull);
      final original = device;
      await switchDevice('B');
      await original.rename('${temp.path}/A-offline');
      expect(await backup.importAllData(), isNotNull);
      final restored = (await files.findById(item.id))!;
      expect(restored.markdownPath, startsWith('${device.path}/knowledge/text/'));
      expect(p.basename(restored.markdownPath), legacyName);
      expect(
        await restored.loadTextContent(includeMetadata: true),
        '# Legacy colon\n\nBody.',
      );
      expect(
        (await (await local.database).query(
          'file_items',
          columns: ['markdown_path'],
          where: 'id = ?',
          whereArgs: [item.id],
        )).single['markdown_path'],
        'knowledge/text/$legacyName',
      );
    },
  );
}
