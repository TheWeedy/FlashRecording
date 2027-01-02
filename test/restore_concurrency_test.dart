import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/utils/app_maintenance.dart';
import 'package:recordmytime/models/note_item.dart';
import 'package:recordmytime/utils/cloud_sync_service.dart';
import 'package:recordmytime/utils/data_backup_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/managed_file_cleanup.dart';
import 'package:recordmytime/utils/managed_file_paths.dart';
import 'package:recordmytime/utils/note_persistence.dart';
import 'package:recordmytime/utils/restore_journal.dart';
import 'package:recordmytime/utils/sync_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const t0 = '2026-01-01T00:00:00.000Z';
const t1 = '2026-01-01T00:00:01.000Z';
const t2 = '2026-01-01T00:00:02.000Z';
const t3 = '2026-01-01T00:00:03.000Z';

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
  var zipCounter = 0;

  Future<void> switchDevice(String name) async {
    await local.close();
    device = await Directory('${temp.path}/$name').create(recursive: true);
    await databaseFactory.setDatabasesPath(device.path);
    expect(await local.databasePath, startsWith(device.path));
  }

  Future<void> newZip() async {
    zipCounter++;
    zip = File('${temp.path}/backup-$zipCounter.zip');
  }

  Future<String> exportToZip(DataBackupService service) async {
    await newZip();
    final result = await service.exportAllData();
    expect(result, isNotNull);
    return zip.path;
  }

  Future<void> importZip(DataBackupService service, String path) async {
    if (path != zip.path) {
      await File(path).copy(zip.path);
    }
    await service.importAllData();
  }

  Future<Map<String, String>> snapshotTree(Directory root) async {
    final out = <String, String>{};
    if (!await root.exists()) return out;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        out[entity.path] = base64Encode(await entity.readAsBytes());
      } else if (entity is Directory) {
        out['${entity.path}/'] = 'dir';
      }
    }
    return out;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('recordmytime-restore-');
    await newZip();
    await switchDevice('A');
    messenger.setMockMethodCallHandler(paths, (call) async => device.path);
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'save') {
        await zip.writeAsBytes((call.arguments as Map)['bytes'] as List<int>);
        return zip.path;
      }
      if (call.method == 'custom') {
        return [
          {'path': zip.path, 'name': 'backup.zip', 'size': await zip.length()},
        ];
      }
      throw StateError('Unexpected request: $call');
    });
  });

  tearDown(() async {
    FileLibraryService.debugOnAddTextBeforeUpsert = null;
    RestoreJournal.debugOnBeforeJournalWrite = null;
    AppMaintenance.debugOnLockWaiting = null;
    CloudSyncService.instance.debugOnEnterMaintenanceWaiting = null;
    SyncSettingsService.debugOnConditionalClear = null;
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(picker, null);
    await CloudSyncService.instance.syncNow(force: true);
    NotePersistenceService.closeBackup();
    await local.close();
    RestoreJournal.endSwitch();
    await temp.delete(recursive: true);
  });

  test(
    'stale staging .bak and corrupt journal fail closed, preserve files, repeatable',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'old', content: 'old-body');
      final db = await local.database;
      await db.insert('notes', {
        'id': 'n1',
        'title': 'old-note',
        'delta_json': '[]',
        'plain_text_preview': '',
        'created_at': t1,
        'updated_at': t1,
        'archived_at': null,
      });
      final dbPath = await local.databasePath;
      final basePath = device.path;
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      final oldKnowledge = Directory('$basePath/knowledge');
      await local.close();
      await oldDbDir.create(recursive: true);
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
      await raw.update('notes', {'title': 'new-note'});
      await raw.close();
      await replacement.copy(dbPath);
      await Directory('$basePath/knowledge').create(recursive: true);
      await File('$basePath/knowledge/new.txt').writeAsString('new');
      await RestoreJournal.writeMarker(
        RestoreJournal.databaseTouchedMarker(basePath),
      );
      await RestoreJournal.writeMarker(
        RestoreJournal.knowledgeTouchedMarker(basePath),
      );
      final journal = {
        'phase': 'knowledge_replaced',
        'database_path': dbPath,
        'knowledge_path': '$basePath/knowledge',
        'had_database': true,
        'had_knowledge': true,
      };
      // Create a stale staging backup in .bak, then corrupt the primary journal.
      await RestoreJournal.writeJournal(basePath, {
        ...journal,
        'phase': 'staging',
      });
      await RestoreJournal.writeJournal(basePath, journal);
      await File(
        RestoreJournal.journalPath(basePath),
      ).writeAsString('{"phase":"prep');
      final before = await snapshotTree(Directory(basePath));
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          RestoreJournal.recoverIfNeeded(basePath: basePath),
          throwsA(isA<RestoreRecoveryException>()),
        );
        await expectLater(
          local.database,
          throwsA(isA<RestoreRecoveryException>()),
        );
        final after = await snapshotTree(Directory(basePath));
        expect(after.keys.toSet(), before.keys.toSet());
        expect(after[dbPath], before[dbPath]);
      }
      // All recovery copies, markers and the target pair must still exist unchanged.
      expect(await File('${oldDbDir.path}/record_my_time.db').exists(), isTrue);
      expect(
        await File(RestoreJournal.oldDatabaseCompleteMarker(basePath)).exists(),
        isTrue,
      );
      expect(
        await Directory(RestoreJournal.oldKnowledgePath(basePath)).exists(),
        isTrue,
      );
      expect(
        await File(RestoreJournal.databaseTouchedMarker(basePath)).exists(),
        isTrue,
      );
      expect(
        await File(RestoreJournal.knowledgeTouchedMarker(basePath)).exists(),
        isTrue,
      );
      expect(
        await File('${RestoreJournal.journalPath(basePath)}.bak').exists(),
        isTrue,
      );
      expect(await File('$basePath/knowledge/new.txt').readAsString(), 'new');
      // Also fail closed when the primary is missing and only a lagging .bak remains.
      await File(RestoreJournal.journalPath(basePath)).delete();
      final beforeMissingPrimary = await snapshotTree(Directory(basePath));
      await expectLater(
        RestoreJournal.recoverIfNeeded(basePath: basePath),
        throwsA(isA<RestoreRecoveryException>()),
      );
      final afterMissingPrimary = await snapshotTree(Directory(basePath));
      expect(
        afterMissingPrimary.keys.toSet(),
        beforeMissingPrimary.keys.toSet(),
      );
      expect(afterMissingPrimary, beforeMissingPrimary);
      expect(await File('$basePath/knowledge/new.txt').exists(), isTrue);
      expect(
        await Directory(
          '$basePath/knowledge/../.recordmytime_restore',
        ).exists(),
        isTrue,
      );
    },
  );

  test(
    'incomplete or corrupted old copy and tampered path fail closed',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'keep', content: 'body');
      final dbPath = await local.databasePath;
      final basePath = device.path;
      await local.close();
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      await oldDbDir.create(recursive: true);
      await File(
        RestoreJournal.databaseTouchedMarker(basePath),
      ).writeAsString('1');
      await File('${oldDbDir.path}/record_my_time.db').writeAsString('partial');
      // complete marker exists but file is corrupt -> integrity validation fails
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1');
      final journal = {
        'phase': 'database_replaced',
        'database_path': dbPath,
        'knowledge_path': '$basePath/knowledge',
        'had_database': true,
        'had_knowledge': false,
      };
      await RestoreJournal.writeJournal(basePath, journal);
      final before = await snapshotTree(Directory(basePath));
      final dbBefore = await File(dbPath).readAsBytes();
      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          RestoreJournal.recoverIfNeeded(basePath: basePath),
          throwsA(isA<RestoreRecoveryException>()),
        );
        final after = await snapshotTree(Directory(basePath));
        expect(after.keys.toSet(), before.keys.toSet());
        expect(after, before);
        expect(await File(dbPath).readAsBytes(), dbBefore);
      }
      // Tampered path outside app storage must fail closed without touching it.
      final sentinel = File('${temp.path}/outside.txt');
      await sentinel.writeAsString('sentinel');
      await RestoreJournal.writeJournal(basePath, {
        ...journal,
        'database_path': sentinel.path,
      });
      final beforeTamper = await snapshotTree(Directory(basePath));
      await expectLater(
        RestoreJournal.recoverIfNeeded(basePath: basePath),
        throwsA(isA<RestoreRecoveryException>()),
      );
      final afterTamper = await snapshotTree(Directory(basePath));
      expect(afterTamper, beforeTamper);
      expect(await sentinel.readAsString(), 'sentinel');
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isTrue,
      );
    },
  );

  test(
    'committed cleanup interrupted and rollback partial restart are idempotent',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'old');
      final dbPath = await local.databasePath;
      final basePath = device.path;
      await local.close();
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      await oldDbDir.create(recursive: true);
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File(dbPath + suffix);
        if (await f.exists()) {
          await f.copy('${oldDbDir.path}/record_my_time.db$suffix');
        }
      }
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1');
      await File(
        RestoreJournal.databaseTouchedMarker(basePath),
      ).writeAsString('1');
      final committed = {
        'phase': 'committed',
        'database_path': dbPath,
        'knowledge_path': '$basePath/knowledge',
        'had_database': true,
        'had_knowledge': false,
      };
      await RestoreJournal.writeJournal(basePath, {
        ...committed,
        'phase': 'staging',
      });
      await RestoreJournal.writeJournal(basePath, committed);
      await RestoreJournal.recoverIfNeeded(basePath: basePath);
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
      await RestoreJournal.recoverIfNeeded(basePath: basePath);
      expect(await File(dbPath).exists(), isTrue);

      // Simulate a rollback that restored the DB but stopped before knowledge.
      await Directory(
        RestoreJournal.directoryPath(basePath),
      ).create(recursive: true);
      final oldKnowledge = Directory('$basePath/knowledge');
      await oldKnowledge.rename(RestoreJournal.oldKnowledgePath(basePath));
      await oldDbDir.create(recursive: true);
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1');
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File(dbPath + suffix);
        if (await f.exists()) {
          await f.copy('${oldDbDir.path}/record_my_time.db$suffix');
        }
      }
      final replacement = File('${temp.path}/replacement2.db');
      await File(dbPath).copy(replacement.path);
      final raw = await openDatabase(replacement.path);
      await raw.update('notes', {'title': 'new'});
      await raw.close();
      // Keep old DB at target (simulating partially completed rollback) and a new knowledge folder.
      await Directory('$basePath/knowledge').create(recursive: true);
      await File('$basePath/knowledge/new.txt').writeAsString('new');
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
      final db = await local.database;
      expect(await db.query('file_items'), hasLength(1));
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
      await local.close();
      expect((await local.database).isOpen, isTrue);
      expect(await files.findById(item.id), isNotNull);
      expect(await File('$basePath/knowledge/new.txt').exists(), isFalse);
      expect(await File(item.markdownPath).readAsString(), '# keep\n\nold');
    },
  );

  test(
    'second concurrent import is rejected without touching first staging',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'first', content: 'body');
      final backup = DataBackupService();
      final path = await exportToZip(backup);
      final entered = Completer<void>();
      final release = Completer<void>();
      final first = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'validated') {
            entered.complete();
            await release.future;
          }
        },
      );
      final firstFuture = importZip(first, path);
      await entered.future;
      final staging = File(RestoreJournal.newDatabasePath(device.path));
      expect(await staging.exists(), isTrue);
      final stagingTree = await snapshotTree(
        Directory(RestoreJournal.directoryPath(device.path)),
      );
      await expectLater(
        DataBackupService().importAllData(),
        throwsA(isA<DataBackupException>()),
      );
      final afterTree = await snapshotTree(
        Directory(RestoreJournal.directoryPath(device.path)),
      );
      expect(afterTree.keys.toSet(), stagingTree.keys.toSet());
      release.complete();
      await firstFuture;
      expect(await files.findById(item.id), isNotNull);
      expect(
        await Directory(RestoreJournal.directoryPath(device.path)).exists(),
        isFalse,
      );
    },
  );

  test(
    'export waits for in-flight addText and captures a paired DB + attachment',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      FileLibraryService.debugOnAddTextBeforeUpsert = () async {
        entered.complete();
        await release.future;
      };
      final addFuture = FileLibraryService().addText(
        title: 'late',
        content: 'body',
      );
      await entered.future;
      var exportDone = false;
      final exportFuture = DataBackupService().exportAllData().then((value) {
        exportDone = true;
        return value;
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(exportDone, isFalse);
      release.complete();
      final item = await addFuture;
      final result = await exportFuture;
      expect(result, isNotNull);
      final exportedPath = zip.path;
      final originalDevice = device;
      await switchDevice('B');
      await originalDevice.delete(recursive: true);
      await importZip(DataBackupService(), exportedPath);
      final restored = (await FileLibraryService().findById(item.id))!;
      expect(
        await restored.loadTextContent(includeMetadata: true),
        '# late\n\nbody',
      );
    },
  );

  test(
    'in-flight addText is drained before snapshot; abort restores created db and knowledge',
    () async {
      // Build an empty backup fixture on device A first.
      expect(await DataBackupService().exportAllData(), isNotNull);
      final emptyBackup = zip.path;
      final originalDevice = device;
      await switchDevice('F');
      await originalDevice.delete(recursive: true);
      final entered = Completer<void>();
      final release = Completer<void>();
      FileLibraryService.debugOnAddTextBeforeUpsert = () async {
        entered.complete();
        await release.future;
      };
      final addFuture = FileLibraryService().addText(
        title: 'late',
        content: 'body',
      );
      await entered.future;
      expect(await File('${device.path}/record_my_time.db').exists(), isFalse);
      final stages = <String>[];
      final aborting = DataBackupService(
        onRestoreStage: (stage) async {
          stages.add(stage);
          if (stage == 'beforeDatabaseReplace') {
            throw StateError('abort after snapshot');
          }
        },
      );
      final drainWaiting = Completer<void>();
      AppMaintenance.debugOnLockWaiting = () async {
        if (!drainWaiting.isCompleted) drainWaiting.complete();
      };
      final importFuture = importZip(aborting, emptyBackup);
      await drainWaiting.future.timeout(const Duration(seconds: 5));
      // Import must drain the in-flight writer before validation/staging.
      expect(stages, isNot(contains('validated')));
      expect(stages, isNot(contains('oldBackedUp')));
      release.complete();
      final item = await addFuture;
      await expectLater(importFuture, throwsA(isA<DataBackupException>()));
      expect(stages, contains('validated'));
      expect(stages, contains('beforeDatabaseReplace'));
      final items = await FileLibraryService().loadItems();
      expect(items.single.id, item.id);
      expect(
        await items.single.loadTextContent(includeMetadata: true),
        '# late\n\nbody',
      );
      expect(await File('${device.path}/record_my_time.db').exists(), isTrue);
      expect(await File(item.markdownPath).exists(), isTrue);
    },
  );

  test(
    'maintenance drain timeout aborts restore and preserves partial work and pending sync',
    () async {
      final files = FileLibraryService();
      final old = await files.addText(title: 'old', content: 'old-body');
      final path = await exportToZip(DataBackupService());
      CloudSyncService.instance.scheduleSync();
      await Future<void>.delayed(Duration.zero);
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
      final entered = Completer<void>();
      final release = Completer<void>();
      FileLibraryService.debugOnAddTextBeforeUpsert = () async {
        entered.complete();
        await release.future;
      };
      final addFuture = FileLibraryService().addText(
        title: 'blocked',
        content: 'body',
      );
      await entered.future;
      final stages = <String>[];
      final service = DataBackupService(
        maintenanceDrainTimeout: const Duration(milliseconds: 120),
        onRestoreStage: (stage) async {
          stages.add(stage);
        },
      );
      await expectLater(
        importZip(service, path),
        throwsA(isA<DataBackupException>()),
      );
      expect(stages, isNot(contains('oldBackedUp')));
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
      release.complete();
      final added = await addFuture;
      expect(await files.findById(old.id), isNotNull);
      expect(await files.findById(added.id), isNotNull);
      expect(await File(added.markdownPath).exists(), isTrue);
      expect(
        await Directory(RestoreJournal.directoryPath(device.path)).exists(),
        isFalse,
      );
    },
  );

  test(
    'restore failure after switch preserves pending/dirty; success clears stale dirty and keeps new writes',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'old', content: 'body');
      final path = await exportToZip(DataBackupService());
      CloudSyncService.instance.scheduleSync();
      await Future<void>.delayed(Duration.zero);
      final aborting = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'beforeDatabaseReplace') {
            throw StateError('abort');
          }
        },
      );
      await expectLater(
        importZip(aborting, path),
        throwsA(isA<DataBackupException>()),
      );
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
      expect(await files.findById(item.id), isNotNull);

      // Successful restore clears stale pre-restore dirty/pending.
      await importZip(DataBackupService(), path);
      expect(CloudSyncService.instance.isSyncPending, isFalse);
      expect(await SyncSettingsService().isLocalDirty(), isFalse);

      // A new legitimate write after restore must still mark dirty/pending.
      final now = DateTime.now();
      await NotePersistenceService().upsertNote(
        NoteItem(
          id: 'new-note',
          title: 'new',
          deltaJson: '[]',
          plainTextPreview: '',
          createdAt: now,
          updatedAt: now,
        ),
      );
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
    },
  );

  test('syncAccount in flight is drained before restore switches', () async {
    final db = await local.database;
    await db.insert('notes', {
      'id': 'n1',
      'title': 'before',
      'delta_json': '[]',
      'plain_text_preview': '',
      'created_at': t1,
      'updated_at': t1,
      'archived_at': null,
    });
    final path = await exportToZip(DataBackupService());
    final started = Completer<void>();
    final release = Completer<void>();
    var syncFinished = false;
    final client = PocketBase(
      'https://fixture.invalid',
      httpClientFactory: () => MockClient((req) async {
        if (req.method != 'GET') {
          return http.Response('{"id":"mockrecord00123"}', 200);
        }
        if (!started.isCompleted) started.complete();
        await release.future;
        return http.Response(
          jsonEncode({
            'page': 1,
            'perPage': 500,
            'totalItems': 0,
            'totalPages': 0,
            'items': [],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final syncFuture = CloudSyncService.instance
        .syncAccount(client, 'fixture')
        .whenComplete(() => syncFinished = true);
    await started.future;
    var syncDoneWhenOldBackedUp = false;
    final stages = <String>[];
    final service = DataBackupService(
      onRestoreStage: (stage) async {
        stages.add(stage);
        if (stage == 'oldBackedUp') syncDoneWhenOldBackedUp = syncFinished;
      },
    );
    final enterWaiting = Completer<void>();
    CloudSyncService.instance.debugOnEnterMaintenanceWaiting = () async {
      if (!enterWaiting.isCompleted) enterWaiting.complete();
    };
    final importFuture = importZip(service, path);
    await enterWaiting.future.timeout(const Duration(seconds: 5));
    expect(stages, isNot(contains('validated')));
    expect(stages, isNot(contains('oldBackedUp')));
    release.complete();
    await syncFuture;
    await importFuture;
    expect(syncDoneWhenOldBackedUp, isTrue);
    expect(stages, contains('validated'));
    expect(stages, contains('oldBackedUp'));
  });

  test(
    'invalid archive import does not close active DB or disturb in-flight addText',
    () async {
      final files = FileLibraryService();
      final existing = await files.addText(title: 'existing', content: 'body');
      // Broken archive with current version and only one trivial table.
      final broken = '${temp.path}/broken.db';
      final db = await openDatabase(broken);
      await db.execute('CREATE TABLE time_events(id TEXT PRIMARY KEY)');
      await db.setVersion(LocalDatabase.currentVersion);
      await db.close();
      await newZip();
      final enc = ZipFileEncoder()..create(zip.path);
      await enc.addFile(File(broken), 'database/record_my_time.db');
      await enc.close();
      final entered = Completer<void>();
      final release = Completer<void>();
      FileLibraryService.debugOnAddTextBeforeUpsert = () async {
        entered.complete();
        await release.future;
      };
      final addFuture = FileLibraryService().addText(
        title: 'during',
        content: 'body',
      );
      await entered.future;
      await expectLater(
        DataBackupService().importAllData(),
        throwsA(isA<DataBackupException>()),
      );
      release.complete();
      final added = await addFuture;
      expect(await files.findById(existing.id), isNotNull);
      expect(await files.findById(added.id), isNotNull);
      expect(await File(added.markdownPath).exists(), isTrue);
    },
  );

  test(
    'upstream sync uses latest local snapshot when edited during fetch and serializes concurrent syncs',
    () async {
      final db = await local.database;
      await db.insert('notes', {
        'id': 'n1',
        'title': 'before',
        'delta_json': '[]',
        'plain_text_preview': '',
        'created_at': t1,
        'updated_at': t1,
        'archived_at': null,
      });
      final getStarted = Completer<void>();
      final releaseGet = Completer<void>();
      final postedBodies = <Map<String, dynamic>>[];
      var getCount = 0;
      final client = PocketBase(
        'https://fixture.invalid',
        httpClientFactory: () => MockClient((req) async {
          if (req.method == 'GET') {
            getCount++;
            if (getCount == 1) {
              if (!getStarted.isCompleted) getStarted.complete();
              await releaseGet.future;
            }
            return http.Response(
              jsonEncode({
                'page': 1,
                'perPage': 500,
                'totalItems': 0,
                'totalPages': 0,
                'items': [],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          postedBodies.add(
            Map<String, dynamic>.from(jsonDecode(req.body) as Map),
          );
          return http.Response(
            jsonEncode({'id': 'mockrecord00123'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final firstSync = CloudSyncService.instance.syncAccount(
        client,
        'fixture',
      );
      await getStarted.future;
      // A local edit lands while the remote snapshot request is still in flight.
      await db.update(
        'notes',
        {'title': 'local-newest', 'updated_at': t3},
        where: 'id = ?',
        whereArgs: ['n1'],
      );
      final secondSync = CloudSyncService.instance.syncAccount(
        client,
        'fixture',
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      // Second sync must not start its remote read while the first is in flight.
      expect(getCount, 1);
      releaseGet.complete();
      await Future.wait([firstSync, secondSync]);
      expect(getCount, greaterThanOrEqualTo(2));
      expect(postedBodies, isNotEmpty);
      final firstPayload =
          jsonDecode(postedBodies.first['payload_json'] as String) as Map;
      expect(firstPayload['title'], 'local-newest');
    },
  );

  test(
    'failed upload can be retried and pushes the current local row',
    () async {
      final db = await local.database;
      await db.insert('notes', {
        'id': 'n2',
        'title': 'retry-me',
        'delta_json': '[]',
        'plain_text_preview': '',
        'created_at': t1,
        'updated_at': t1,
        'archived_at': null,
      });
      var failPost = true;
      final postedTitles = <String?>[];
      final client = PocketBase(
        'https://fixture.invalid',
        httpClientFactory: () => MockClient((req) async {
          if (req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'page': 1,
                'perPage': 500,
                'totalItems': 0,
                'totalPages': 0,
                'items': [],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          final body = jsonDecode(req.body) as Map;
          final payload = jsonDecode(body['payload_json'] as String) as Map;
          postedTitles.add(payload['title'] as String?);
          if (failPost) {
            return http.Response('{"message":"temporary failure"}', 500);
          }
          return http.Response(
            jsonEncode({'id': 'mockrecord00123'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      await expectLater(
        CloudSyncService.instance.syncAccount(client, 'fixture'),
        throwsA(anything),
      );
      expect(await db.query('notes'), hasLength(1));
      failPost = false;
      await db.update(
        'notes',
        {'title': 'retry-newest', 'updated_at': t3},
        where: 'id = ?',
        whereArgs: ['n2'],
      );
      await CloudSyncService.instance.syncAccount(client, 'fixture');
      expect(postedTitles.last, 'retry-newest');
    },
  );

  test(
    'upload rechecks newer remote before update and does not overwrite it',
    () async {
      final db = await local.database;
      await db.insert('notes', {
        'id': 'n1',
        'title': 'local-old',
        'delta_json': '[]',
        'plain_text_preview': '',
        'created_at': t0,
        'updated_at': t1,
        'archived_at': null,
      });
      var getCount = 0;
      var writes = 0;
      Map<String, Object?> remote(String title, String stamp) => {
        'id': 'mockrecord00123',
        'owner': 'fixture',
        'entity_type': 'note',
        'local_id': 'n1',
        'updated_at': stamp,
        'deleted_at': null,
        'payload_json': jsonEncode({
          'id': 'n1',
          'title': title,
          'delta_json': '[]',
          'plain_text_preview': '',
          'created_at': t0,
          'updated_at': stamp,
          'archived_at': null,
        }),
      };
      final client = PocketBase(
        'https://fixture.invalid',
        httpClientFactory: () => MockClient((req) async {
          if (req.method == 'GET') {
            getCount++;
            final row = getCount == 1
                ? remote('remote-old', t0)
                : remote('remote-newer', t3);
            return http.Response(
              jsonEncode({
                'page': 1,
                'perPage': 500,
                'totalItems': 1,
                'totalPages': 1,
                'items': [row],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          writes++;
          return http.Response(
            jsonEncode({'id': 'mockrecord00123'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      await CloudSyncService.instance.syncAccount(client, 'fixture');
      expect(writes, 0);
      expect(getCount, greaterThanOrEqualTo(2));
      expect((await db.query('notes')).single['title'], 'remote-newer');
    },
  );

  test(
    'local edit during upload keeps pending/dirty and next sync pushes newest row',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'stable', content: 'original');
      final db = await local.database;
      final patchStarted = Completer<void>();
      final releasePatch = Completer<void>();
      final uploads = <String, List<String?>>{};
      var getCount = 0;
      final client = PocketBase(
        'https://fixture.invalid',
        httpClientFactory: () => MockClient((req) async {
          if (req.method == 'GET') {
            getCount++;
            if (getCount == 1) {
              return http.Response(
                jsonEncode({
                  'page': 1,
                  'perPage': 500,
                  'totalItems': 0,
                  'totalPages': 0,
                  'items': [],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(
              jsonEncode({
                'page': 1,
                'perPage': 500,
                'totalItems': 0,
                'totalPages': 0,
                'items': [],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          final body = jsonDecode(req.body) as Map;
          final payload = jsonDecode(body['payload_json'] as String) as Map;
          final entityType = '${body['entity_type'] ?? ''}';
          final localId = '${body['local_id'] ?? ''}';
          uploads
              .putIfAbsent(
                '$entityType:$localId',
                () => <String?>[],
              )
              .add(payload['title'] as String?);
          if (!patchStarted.isCompleted) {
            patchStarted.complete();
            await releasePatch.future;
          }
          return http.Response(
            jsonEncode({'id': 'mockrecord00123'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final sync = CloudSyncService.instance.syncAccount(client, 'fixture');
      await patchStarted.future;
      await NotePersistenceService().upsertNote(
        NoteItem(
          id: 'note-during-push',
          title: 'note-during-push-new',
          deltaJson: '[]',
          plainTextPreview: '',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
      await db.update(
        'file_items',
        {'title': 'file-during-push-new'},
        where: 'id = ?',
        whereArgs: [item.id],
      );
      CloudSyncService.instance.scheduleSync();
      await Future<void>.delayed(Duration.zero);
      releasePatch.complete();
      await sync;
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
      expect((await files.findById(item.id))!.title, 'file-during-push-new');
      final savedNotes = await db.query(
        'notes',
        where: 'id = ?',
        whereArgs: ['note-during-push'],
      );
      expect(savedNotes.single['title'], 'note-during-push-new');
      // The scheduled follow-up sync uploads the newest row instead of the
      // stale snapshot captured when the first upload started. Attribute each
      // upload to its entity so a note upload cannot mask a stale file upload.
      uploads.clear();
      await CloudSyncService.instance.syncAccount(client, 'fixture');
      final noteUploads =
          uploads['note:note-during-push'] ?? const <String?>[];
      final fileUploads =
          uploads['file_item:${item.id}'] ?? const <String?>[];
      expect(noteUploads, isNotEmpty);
      expect(fileUploads, isNotEmpty);
      expect(noteUploads.last, 'note-during-push-new');
      expect(fileUploads.last, 'file-during-push-new');
      expect(noteUploads, isNot(contains('file-during-push-new')));
      expect(fileUploads, isNot(contains('note-during-push-new')));
      expect(noteUploads, isNot(contains('during-push')));
      expect(fileUploads, isNot(contains('during-push')));
      expect(fileUploads, isNot(contains('stable')));
    },
  );

  test(
    'queued file cleanup survives restart, excludes deleted file from backup, keeps shared reference',
    () async {
      final files = FileLibraryService();
      final deleted = await files.addText(title: 'deleted', content: 'gone');
      final shared = await files.addText(title: 'shared', content: 'keep');
      final shared2 = await files.addText(title: 'shared2', content: 'keep2');
      final db = await local.database;
      final deletedStored =
          (await db.query(
                'file_items',
                where: 'id = ?',
                whereArgs: [deleted.id],
              )).single['markdown_path']
              as String;
      final sharedStored =
          (await db.query(
                'file_items',
                where: 'id = ?',
                whereArgs: [shared.id],
              )).single['markdown_path']
              as String;
      // Simulate committed deletion with pending queue entries and a restart
      // before drain: one unreferenced file, one still referenced by another row.
      await db.delete('file_items', where: 'id = ?', whereArgs: [deleted.id]);
      await db.delete('file_items', where: 'id = ?', whereArgs: [shared.id]);
      await db.update(
        'file_items',
        {'local_path': sharedStored, 'markdown_path': sharedStored},
        where: 'id = ?',
        whereArgs: [shared2.id],
      );
      await db.transaction((txn) async {
        await ManagedFileCleanup.enqueue(txn, [
          deletedStored,
          sharedStored,
        ], timestamp: DateTime.now().toUtc().toIso8601String());
      });
      await local.close();
      final deletedPath = ManagedFilePaths.resolve(deletedStored, device.path);
      final sharedPath = ManagedFilePaths.resolve(sharedStored, device.path);
      expect(await File(deletedPath).exists(), isTrue);
      expect(await File(sharedPath).exists(), isTrue);
      await exportToZip(DataBackupService());
      expect(await File(deletedPath).exists(), isFalse);
      expect(await File(sharedPath).exists(), isTrue);
      final reopened = await local.database;
      expect(await reopened.query('file_cleanup_queue'), isEmpty);
      expect(await files.findById(shared2.id), isNotNull);
      final archive = ZipDecoder().decodeBytes(
        await File(zip.path).readAsBytes(),
      );
      expect(
        archive.files.any((f) => f.name == 'knowledge/text/${shared.id}.md'),
        isTrue,
      );
      expect(
        archive.files.any((f) => f.name == 'knowledge/text/${deleted.id}.md'),
        isFalse,
      );
    },
  );

  test(
    'ambiguous rollback knowledge state across restart fails closed repeatedly',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'keep', content: 'old');
      final dbPath = await local.databasePath;
      final basePath = device.path;
      final knowledgePath = '$basePath/knowledge';
      await local.close();
      final txn = Directory(RestoreJournal.directoryPath(basePath));
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      await oldDbDir.create(recursive: true);
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File(dbPath + suffix);
        if (await f.exists()) {
          await f.copy('${oldDbDir.path}/record_my_time.db$suffix');
        }
      }
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1');
      await File(
        RestoreJournal.databaseTouchedMarker(basePath),
      ).writeAsString('1');
      await File(
        RestoreJournal.knowledgeTouchedMarker(basePath),
      ).writeAsString('1');
      // State after a hypothetical rollback rename: oldKnowledge is gone,
      // target exists, staged new folder is gone, rollback marker exists.
      await File(
        RestoreJournal.rollbackKnowledgeMarker(basePath),
      ).writeAsString('1');
      await Directory(knowledgePath).create(recursive: true);
      await File('$knowledgePath/ambiguous.txt').writeAsString('old-or-new');
      await RestoreJournal.writeJournal(basePath, {
        'phase': 'knowledge_replaced',
        'database_path': dbPath,
        'knowledge_path': knowledgePath,
        'had_database': true,
        'had_knowledge': true,
      });
      final before = await snapshotTree(Directory(basePath));
      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          RestoreJournal.recoverIfNeeded(basePath: basePath),
          throwsA(isA<RestoreRecoveryException>()),
        );
        final after = await snapshotTree(Directory(basePath));
        expect(after, before);
        expect(
          await File('$knowledgePath/ambiguous.txt').readAsString(),
          'old-or-new',
        );
        expect(
          await File(RestoreJournal.journalPath(basePath)).exists(),
          isTrue,
        );
      }
      expect(await Directory(txn.path).exists(), isTrue);
    },
  );

  test(
    'conditional dirty clear is serialized and never clears a newer mark',
    () async {
      final service = SyncSettingsService();
      await service.markLocalDirty();
      final revision = await service.currentLocalRevision();
      expect(await service.isLocalDirty(), isTrue);
      final entered = Completer<void>();
      final release = Completer<void>();
      SyncSettingsService.debugOnConditionalClear = () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      };
      addTearDown(() => SyncSettingsService.debugOnConditionalClear = null);
      final clearFuture = service.clearLocalDirtyIfRevisionUnchanged(revision);
      await entered.future;
      final markFuture = service.markLocalDirty();
      release.complete();
      expect(await clearFuture, isTrue);
      await markFuture;
      expect(await service.isLocalDirty(), isTrue);
      expect(await service.currentLocalRevision(), revision + 1);
      expect(
        await service.clearLocalDirtyIfRevisionUnchanged(revision),
        isFalse,
      );
      expect(await service.isLocalDirty(), isTrue);
    },
  );

  test('dirty mark survives simulated restart after aborted restore', () async {
    final files = FileLibraryService();
    final old = await files.addText(title: 'old', content: 'body');
    final path = await exportToZip(DataBackupService());
    CloudSyncService.instance.scheduleSync();
    await Future<void>.delayed(Duration.zero);
    final aborting = DataBackupService(
      onRestoreStage: (stage) async {
        if (stage == 'beforeDatabaseReplace') throw StateError('abort');
      },
    );
    await expectLater(
      importZip(aborting, path),
      throwsA(isA<DataBackupException>()),
    );
    await local.close();
    final restarted = SyncSettingsService();
    expect(await restarted.isLocalDirty(), isTrue);
    final reopened = await local.database;
    expect(await reopened.query('file_items'), hasLength(1));
    expect(await files.findById(old.id), isNotNull);
  });

  test(
    'exclusive database gate blocks unrelated callers during export and import',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'gate', content: 'body');
      final path = await exportToZip(DataBackupService());
      final entered = Completer<void>();
      final release = Completer<void>();
      final exporting = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'exportGateHeld') {
            entered.complete();
            await release.future;
          }
        },
      );
      final exportFuture = exporting.exportAllData();
      await entered.future;
      var externalDone = false;
      final externalFuture = local.database.then((db) {
        externalDone = true;
        return db;
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(externalDone, isFalse);
      release.complete();
      await exportFuture;
      await externalFuture;
      expect(externalDone, isTrue);

      final importEntered = Completer<void>();
      final importRelease = Completer<void>();
      final importing = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'beforeDatabaseReplace') {
            importEntered.complete();
            await importRelease.future;
          }
        },
      );
      final importFuture = importZip(importing, path);
      await importEntered.future;
      var blockedDone = false;
      final blockedFuture = local.database.then((db) {
        blockedDone = true;
        return db;
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(blockedDone, isFalse);
      importRelease.complete();
      await importFuture;
      await blockedFuture;
      expect(blockedDone, isTrue);
    },
  );

  test(
    'database open finishing across a full maintenance cycle is not published',
    () async {
      final db = await local.database;
      await db.insert('notes', {
        'id': 'n1',
        'title': 'backup-note',
        'delta_json': '[]',
        'plain_text_preview': '',
        'created_at': t1,
        'updated_at': t1,
        'archived_at': null,
      });
      final path = await exportToZip(DataBackupService());
      final reopenedCurrent = await local.database;
      await reopenedCurrent.update(
        'notes',
        {'title': 'local-only', 'updated_at': t2},
        where: 'id = ?',
        whereArgs: ['n1'],
      );
      await local.close();
      final entered = Completer<void>();
      final release = Completer<void>();
      var first = true;
      LocalDatabase.debugBeforePublishOpenedDatabase = () async {
        if (!first) return;
        first = false;
        entered.complete();
        await release.future;
      };
      addTearDown(() => LocalDatabase.debugBeforePublishOpenedDatabase = null);
      final staleOpen = local.database;
      await entered.future;
      final waitingOpen = Completer<void>();
      LocalDatabase.debugOnWaitingForOpenConnections = () async {
        if (!waitingOpen.isCompleted) waitingOpen.complete();
      };
      final importFuture = importZip(DataBackupService(), path);
      await waitingOpen.future.timeout(const Duration(seconds: 5));
      release.complete();
      await importFuture;
      final opened = await staleOpen;
      final notes = await opened.query('notes');
      expect(notes.single['title'], 'backup-note');
    },
  );

  test(
    'maintenance lease rejects concurrent/nested/bypass access and releases on exception',
    () async {
      await local.database;
      await local.close();
      final lease = await LocalDatabase.instance.beginExclusiveMaintenance();
      var ended = false;
      try {
        await expectLater(
          LocalDatabase.instance.beginExclusiveMaintenance(),
          throwsA(isA<StateError>()),
        );
        var outsideDone = false;
        final outside = local.database.then((db) {
          outsideDone = true;
          return db;
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(outsideDone, isFalse);
        await expectLater(
          local.runExclusive(
            LocalDatabaseLease.debugForTestOnly(),
            () async => local.database,
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          local.runExclusive(lease, () async {
            await expectLater(
              local.runExclusive(lease, () async => local.database),
              throwsA(isA<StateError>()),
            );
            final db = await local.database;
            return db.rawQuery('SELECT 1');
          }),
          completes,
        );
        await expectLater(
          local.runExclusive(lease, () async => throw StateError('boom')),
          throwsA(isA<StateError>()),
        );
        // A failed exclusive block still releases the token for the same lease.
        await expectLater(
          local.runExclusive(lease, () async {
            final db = await local.database;
            return db.rawQuery('SELECT 1');
          }),
          completes,
        );
        LocalDatabase.instance.endExclusiveMaintenance(lease);
        ended = true;
        await outside;
        expect(outsideDone, isTrue);
        expect(
          () => LocalDatabase.instance.endExclusiveMaintenance(lease),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          local.runExclusive(lease, () async => local.database),
          throwsA(isA<StateError>()),
        );
      } finally {
        if (!ended) {
          LocalDatabase.instance.endExclusiveMaintenance(lease);
        }
      }
    },
  );

  test(
    'raw database handle is closed by export and cannot write afterwards',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'body');
      final held = await local.database;
      await exportToZip(DataBackupService());
      await expectLater(
        Future<void>.sync(
          () => held.insert('notes', {
            'id': 'late',
            'title': 'late',
            'delta_json': '[]',
            'plain_text_preview': '',
            'created_at': t1,
            'updated_at': t1,
            'archived_at': null,
          }),
        ),
        throwsA(anything),
      );
      final db = await local.database;
      expect(await db.query('notes'), isEmpty);
      expect(await files.findById(item.id), isNotNull);
    },
  );

  test(
    'missing path provider fails closed and preserves pending journal files',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'old', content: 'body');
      final dbPath = await local.databasePath;
      await local.close();
      final pendingDir = Directory(RestoreJournal.directoryPath(device.path));
      await pendingDir.create(recursive: true);
      final sentinel = File('${pendingDir.path}/sentinel.txt');
      await sentinel.writeAsString('keep');
      final before = await File(dbPath).readAsBytes();
      messenger.setMockMethodCallHandler(paths, null);
      await expectLater(local.database, throwsA(isA<MissingPluginException>()));
      expect(await sentinel.readAsString(), 'keep');
      expect(await File(dbPath).readAsBytes(), before);
      messenger.setMockMethodCallHandler(paths, (_) async => device.path);
    },
  );

  test(
    'journal lock serializes recovery with import/export, rejects nesting, releases on error',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'base', content: 'body');
      final path = await exportToZip(DataBackupService());
      final entered = Completer<void>();
      final release = Completer<void>();
      final importing = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'validated') {
            entered.complete();
            await release.future;
          }
        },
      );
      final importFuture = importZip(importing, path);
      await entered.future;
      var recovered = false;
      final recoverFuture =
          RestoreJournal.recoverIfNeeded(basePath: device.path).then((_) {
            recovered = true;
          });
      var externalOpenDone = false;
      final externalOpen = local.database.then((db) {
        externalOpenDone = true;
        return db;
      });
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(recovered, isFalse);
      expect(externalOpenDone, isFalse);
      expect(
        await File(RestoreJournal.newDatabasePath(device.path)).exists(),
        isTrue,
      );
      release.complete();
      await importFuture;
      await recoverFuture;
      await externalOpen;
      expect(recovered, isTrue);
      expect(externalOpenDone, isTrue);

      final exportEntered = Completer<void>();
      final exportRelease = Completer<void>();
      final exporting = DataBackupService(
        onRestoreStage: (stage) async {
          if (stage == 'exportGateHeld') {
            exportEntered.complete();
            await exportRelease.future;
          }
        },
      );
      final exportFuture = exporting.exportAllData();
      await exportEntered.future;
      var recoverAfterExport = false;
      final recover2 = RestoreJournal.recoverIfNeeded(basePath: device.path)
          .then((_) {
            recoverAfterExport = true;
          });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(recoverAfterExport, isFalse);
      exportRelease.complete();
      await exportFuture;
      await recover2;
      expect(recoverAfterExport, isTrue);

      RestoreJournalLease? expired;
      await expectLater(
        RestoreJournal.runWithJournalLock((lease) async {
          expired = lease;
          await expectLater(
            RestoreJournal.runWithJournalLock((_) async {}),
            throwsA(isA<StateError>()),
          );
          await expectLater(
            RestoreJournal.recoverIfNeeded(basePath: device.path, lease: lease),
            completes,
          );
          throw StateError('boom');
        }),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        RestoreJournal.recoverIfNeeded(basePath: device.path, lease: expired),
        throwsA(isA<StateError>()),
      );
      expect(await RestoreJournal.runWithJournalLock((_) async => 'ok'), 'ok');
    },
  );

  test(
    'same lease invalidates recovery on switch/write and expired detached zone is not nested',
    () async {
      await local.database;
      await local.close();
      late Future<void> Function() expiredZoneTask;
      await RestoreJournal.runWithJournalLock((lease) async {
        await RestoreJournal.recoverIfNeeded(
          basePath: device.path,
          lease: lease,
        );
        expect(RestoreJournal.isInsideJournalLease, isTrue);
        expect(RestoreJournal.isCurrentLeaseRecoveryCompleted, isTrue);
        await expectLater(local.database, throwsA(isA<StateError>()));
        RestoreJournal.beginSwitch();
        expect(RestoreJournal.isCurrentLeaseRecoveryCompleted, isFalse);
        await RestoreJournal.recoverIfNeeded(
          basePath: device.path,
          lease: lease,
        );
        expect(RestoreJournal.isCurrentLeaseRecoveryCompleted, isFalse);
        RestoreJournal.endSwitch();
        await RestoreJournal.recoverIfNeeded(
          basePath: device.path,
          lease: lease,
        );
        expect(RestoreJournal.isCurrentLeaseRecoveryCompleted, isTrue);

        final firstStarted = Completer<void>();
        final firstRelease = Completer<void>();
        var firstWrite = true;
        var secondStarted = false;
        RestoreJournal.debugOnBeforeJournalWrite = () async {
          if (firstWrite) {
            firstWrite = false;
            firstStarted.complete();
            await firstRelease.future;
          } else {
            secondStarted = true;
          }
        };
        final journal = {
          'phase': 'staging',
          'database_path': '$device/record_my_time.db',
          'knowledge_path': '$device/knowledge',
          'had_database': false,
          'had_knowledge': false,
        };
        final write1 = RestoreJournal.writeJournal(device.path, journal);
        await firstStarted.future;
        var secondDone = false;
        final write2 = RestoreJournal.writeJournal(
          device.path,
          journal,
        ).whenComplete(() => secondDone = true);
        await Future<void>.microtask(() {});
        expect(secondStarted, isFalse);
        expect(secondDone, isFalse);
        firstRelease.complete();
        await Future.wait([write1, write2]);
        expect(secondStarted, isTrue);
        RestoreJournal.debugOnBeforeJournalWrite = null;
        await RestoreJournal.deleteDirectory(device.path);

        final bound = Zone.current.bindCallback(() async {
          expect(RestoreJournal.isInsideJournalLease, isFalse);
          expect(
            await RestoreJournal.runWithJournalLock((_) async => 'ok'),
            'ok',
          );
          final db = await local.database;
          expect(db.isOpen, isTrue);
        });
        expiredZoneTask = bound;
      });
      await expiredZoneTask();
      await local.close();
    },
  );

  test(
    'rolled_back cleanup and interrupted knowledge copy restore are idempotent',
    () async {
      final files = FileLibraryService();
      final item = await files.addText(title: 'keep', content: 'old-body');
      final dbPath = await local.databasePath;
      final basePath = device.path;
      final knowledgePath = '$basePath/knowledge';
      await local.close();
      final oldKnowledge = Directory(RestoreJournal.oldKnowledgePath(basePath));
      await oldKnowledge.parent.create(recursive: true);
      await Directory(knowledgePath).rename(oldKnowledge.path);
      await Directory(knowledgePath).create(recursive: true);
      await File('$knowledgePath/partial.txt').writeAsString('partial-copy');
      final oldDbDir = Directory(RestoreJournal.oldDatabaseDir(basePath));
      await oldDbDir.create(recursive: true);
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File(dbPath + suffix);
        if (await f.exists()) {
          await f.copy('${oldDbDir.path}/record_my_time.db$suffix');
        }
      }
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).writeAsString('1');
      await File(
        RestoreJournal.databaseTouchedMarker(basePath),
      ).writeAsString('1');
      await File(
        RestoreJournal.knowledgeTouchedMarker(basePath),
      ).writeAsString('1');
      await RestoreJournal.writeJournal(basePath, {
        'phase': 'knowledge_replaced',
        'database_path': dbPath,
        'knowledge_path': knowledgePath,
        'had_database': true,
        'had_knowledge': true,
      });
      final db = await local.database;
      expect(await db.query('file_items'), hasLength(1));
      expect(await File('$knowledgePath/partial.txt').exists(), isFalse);
      expect(
        await File('$knowledgePath/text/${item.id}.md').readAsString(),
        '# keep\n\nold-body',
      );
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
      await local.close();
      // Once journal is in rolled_back phase, restart cleanup must not touch target.
      await Directory(
        RestoreJournal.directoryPath(basePath),
      ).create(recursive: true);
      await File(
        RestoreJournal.oldDatabaseCompleteMarker(basePath),
      ).parent.create(recursive: true);
      await RestoreJournal.writeJournal(basePath, {
        'phase': 'rolled_back',
        'database_path': dbPath,
        'knowledge_path': knowledgePath,
        'had_database': true,
        'had_knowledge': true,
      });
      await RestoreJournal.recoverIfNeeded(basePath: basePath);
      expect(
        await Directory(RestoreJournal.directoryPath(basePath)).exists(),
        isFalse,
      );
      expect(
        await File('$knowledgePath/text/${item.id}.md').readAsString(),
        '# keep\n\nold-body',
      );
      await RestoreJournal.recoverIfNeeded(basePath: basePath);
      final reopened = await local.database;
      expect(await reopened.query('file_items'), hasLength(1));
    },
  );

  test(
    'new scheduleSync during successful restore clear is preserved',
    () async {
      final files = FileLibraryService();
      await files.addText(title: 'old', content: 'body');
      final path = await exportToZip(DataBackupService());
      CloudSyncService.instance.scheduleSync();
      await Future<void>.delayed(Duration.zero);
      final entered = Completer<void>();
      final release = Completer<void>();
      SyncSettingsService.debugOnConditionalClear = () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      };
      final importFuture = importZip(DataBackupService(), path);
      await entered.future.timeout(const Duration(seconds: 5));
      CloudSyncService.instance.scheduleSync();
      await Future<void>.delayed(Duration.zero);
      release.complete();
      await importFuture;
      expect(CloudSyncService.instance.isSyncPending, isTrue);
      expect(await SyncSettingsService().isLocalDirty(), isTrue);
    },
  );
}
