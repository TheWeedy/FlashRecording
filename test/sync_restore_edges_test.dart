import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pocketbase/pocketbase.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/models/note_item.dart';
import 'package:recordmytime/utils/app_maintenance.dart';
import 'package:recordmytime/utils/cloud_sync_service.dart';
import 'package:recordmytime/utils/data_backup_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/note_media.dart';
import 'package:recordmytime/utils/note_persistence.dart';
import 'package:recordmytime/utils/persistence.dart';
import 'package:recordmytime/utils/restore_journal.dart';
import 'package:recordmytime/utils/sync/sync_record.dart';
import 'package:recordmytime/utils/sync_settings_service.dart';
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

Map<String, Object?> plan(String title, String stamp) => {
  'id': 'p1',
  'updated_at': stamp,
  'body': jsonEncode(
    PlanEntry.fresh(false, 0, DateTime(2026)).data
      ..remove('logs')
      ..['title'] = title,
  ),
};
Future<List<Map<String, dynamic>>> exchange(
  String kind,
  String id,
  Map<String, Object?> payload, {
  String? deletedAt,
  Map<String, Object?>? atRecheck,
  String? deletedAtRecheck,
}) async {
  var gets = 0;
  final writes = <Map<String, dynamic>>[];
  final client = PocketBase(
    'https://fixture.invalid',
    httpClientFactory: () => MockClient((req) async {
      if (req.method != 'GET') {
        writes.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response('{"id":"mockrecord00123"}', 200);
      }
      final now = ++gets == 1 ? payload : (atRecheck ?? payload);
      final deleted = gets == 1 ? deletedAt : (deletedAtRecheck ?? deletedAt);
      final row = {
        'id': 'mockrecord00123',
        'owner': 'fixture',
        'entity_type': kind,
        'local_id': id,
        'updated_at': deleted ?? now['updated_at'],
        'deleted_at': deleted,
        'payload_json': jsonEncode(now),
      };
      final items = [
        row,
        if (gets == 1 && kind == 'planner_checkin')
          {
            'id': 'mockrecord00124',
            'owner': 'fixture',
            'entity_type': 'planner_definition',
            'local_id': 'p1',
            'updated_at': t1,
            'deleted_at': null,
            'payload_json': jsonEncode(plan('parent', t1)),
          },
      ];
      return http.Response(
        jsonEncode({
          'page': 1,
          'perPage': 500,
          'totalItems': items.length,
          'totalPages': 1,
          'items': items,
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
  await CloudSyncService.instance.syncAccount(client, 'fixture');
  return writes;
}

// Only the second journal temp -> primary rename is interrupted. All other IO is real.
class _StopBeforeRename implements File {
  final File delegate;
  _StopBeforeRename(this.delegate);
  @override
  String get path => delegate.path;
  @override
  Future<File> writeAsString(
    String s, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => delegate.writeAsString(s, mode: mode, encoding: encoding, flush: flush);
  @override
  Future<File> rename(String newPath) async =>
      throw FileSystemException('interrupted at journal install', path);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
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
    await CloudSyncService.instance.syncNow(force: true);
    await NotePersistenceService.closeBackup();
    FileLibraryService.debugOnBeforeMarkdownPublish = null;
    await local.close();
    RestoreJournal.endSwitch();
    await temp.delete(recursive: true);
  });

  for (final stamp in [t1, t3]) {
    test(
      stamp == t1
          ? 'P1 | deletion is final even against later edits'
          : 'C1 | deletion after earlier remote edit',
      () async {
        final db = await local.database;
        await db.insert('deleted_records', {
          'record_key': 'planner_definition:p1',
          'entity_type': 'planner_definition',
          'entity_id': 'p1',
          'deleted_at': stamp,
        });
        await SyncSettingsService().markLocalDirty();
        final writes = await exchange(
          'planner_definition',
          'p1',
          plan('still active', t2),
        );
        expect(writes.map((e) => e['deleted_at']), [stamp]);
      },
    );
  }
  test(
    'P2 | a remote deletion discovered at recheck beats local edits',
    () async {
      final db = await local.database;
      await db.insert('plan_keys', {'plan_id': 'p1'});
      await db.insert('plan_definitions', plan('local', t3));
      final writes = await exchange(
        'planner_definition',
        'p1',
        plan('old', t1),
        atRecheck: {},
        deletedAtRecheck: t2,
      );
      expect(
        [writes.length, (await db.query('plan_definitions')).length],
        [0, 0],
      );
    },
  );
  test('P3 | same-time check-in deletion takes precedence', () async {
    final db = await local.database;
    await db.insert('plan_keys', {'plan_id': 'p1'});
    await db.insert('plan_definitions', plan('parent', t1));
    const id = 'p1:2026-01-01';
    await db.insert('plan_checkins', {
      'id': id,
      'day': '2026-01-01',
      'plan_id': 'p1',
      'body': '{"count":1}',
      'updated_at': t2,
    });
    final writes = await exchange('planner_checkin', id, {}, deletedAt: t2);
    expect([writes.length, (await db.query('plan_checkins')).length], [0, 0]);
  });
  test('P4 | revision notified on remote update during recheck', () async {
    final db = await local.database;
    await db.insert('plan_keys', {'plan_id': 'p1'});
    await db.insert('plan_definitions', plan('local', t2));
    final rev = CloudSyncService.instance.plannerRevision;
    final old = rev.value;
    final writes = await exchange(
      'planner_definition',
      'p1',
      plan('old', t1),
      atRecheck: plan('latest', t3),
    );
    expect(writes, isEmpty);
    final row = (await db.query('plan_definitions')).single;
    expect(jsonDecode(row['body'] as String)['title'], 'latest');
    expect(rev.value, greaterThan(old));
  });
  for (final missing in [false, true]) {
    test(
      missing
          ? 'M1 | absent local markdown must not blank remote body'
          : 'C2 | intact markdown round trip has no write',
      () async {
        final files = FileLibraryService();
        final item = await files.addText(title: 'stable', content: 'original');
        final db = await local.database;
        final content = await File(item.markdownPath).readAsString();
        final payload =
            Map<String, Object?>.of((await db.query('file_items')).single)
              ..addAll({
                'markdown_content': content,
                'tag_ids': <String>[],
                'local_path': '',
                'markdown_path': '',
              });
        if (missing) await File(item.markdownPath).delete();
        final writes = await exchange('file_item', item.id, payload);
        expect(writes, isEmpty);
        final repaired = (await files.findById(item.id))!;
        expect(await File(repaired.markdownPath).readAsString(), content);
      },
    );
  }
  test(
    'M2 | legacy blank placeholder must not mark pending image OCR complete',
    () async {
      final db = await local.database;
      final photo = File(p.join(device.path, 'knowledge', 'photo.jpg'));
      await photo.create(recursive: true);
      await photo.writeAsBytes([255, 216, 255, 217]);
      await db.insert('file_items', {
        'id': 'photo',
        'title': 'img',
        'kind': 'image',
        'mime_type': 'image/jpeg',
        'created_at': t1,
        'updated_at': t1,
        'local_path': 'knowledge/photo.jpg',
      });
      final payload =
          Map<String, Object?>.of((await db.query('file_items')).single)
            ..addAll({
              'markdown_content': '',
              'tag_ids': <String>[],
              'local_path': '',
              'markdown_path': '',
              'updated_at': t2,
            });
      await exchange('file_item', 'photo', payload);
      final item = (await FileLibraryService().findById('photo'))!;
      expect(await File(item.localPath).exists(), isTrue);
      expect(item.markdownPath, isEmpty);
    },
  );
  test(
    'B1 | restore must not replace readable audio with an incomplete copy',
    () async {
      final bytes = Uint8List.fromList([9, 2, 7, 4, 6]);
      final card = await NoteMedia.store('audio', 'voice.aac', bytes);
      final db = await local.database;
      await db.insert(
        'notes',
        note('with audio', t1)
          ..['delta_json'] = jsonEncode([
            {
              'insert': {diaryCardKey: card.encode()},
            },
            {'insert': '\n'},
          ]),
      );
      expect(await NoteMedia.read(card), bytes);
      final service = DataBackupService();
      expect(await service.exportAllData(), isNotNull);
      // Create an incomplete older backup even when new exports reject it.
      final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
      final manifest = archive.findFile('manifest.json')!;
      final active = await local.database;
      await active.delete('note_media_chunks');
      await local.close();
      final enc = ZipFileEncoder()..create(zip.path);
      enc.addArchiveFile(manifest);
      await enc.addFile(
        File(await local.databasePath),
        'database/record_my_time.db',
      );
      await enc.close();
      await archive.clear();
      await expectLater(
        service.exportAllData(),
        throwsA(isA<DataBackupException>()),
      );
      await NoteMedia.store('audio', 'voice.aac', bytes);
      expect(await NoteMedia.read(card), bytes);
      await expectLater(
        service.importAllData(),
        throwsA(
          isA<DataBackupException>().having(
            (e) => e.message,
            'validation error',
            contains('note attachments'),
          ),
        ),
      );
      expect(await NoteMedia.read(card), bytes);
    },
  );
  test('B2 | successful export must pass its own attachment checks', () async {
    final item = await FileLibraryService().addText(
      title: 'stable',
      content: 'real text',
    );
    await File(item.markdownPath).delete();
    await expectLater(
      DataBackupService().exportAllData(),
      throwsA(isA<DataBackupException>()),
    );
    expect(await zip.exists(), isFalse);
  });
  test('B3 | picker should be outside all maintenance locks', () async {
    await local.database;
    final locks = <bool>[];
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'save');
      locks.addAll([
        AppMaintenance.isLocked,
        CloudSyncService.instance.isInMaintenance,
        local.isInExclusiveMaintenance,
      ]);
      await PersistenceService().loadEvents();
      return null;
    });
    await DataBackupService().exportAllData();
    expect(locks, [false, false, false]);
  });
  test(
    'B4 | a preferences error at restore commit must not leave sync paused',
    () async {
      await local.database;
      final sync = CloudSyncService.instance;
      final service = DataBackupService();
      expect(await service.exportAllData(), isNotNull);
      var injected = false;
      try {
        SyncSettingsService.debugOnConditionalClear = () async {
          injected = true;
          throw StateError('simulated preference write error');
        };
        await expectLater(
          service.importAllData(),
          throwsA(
            isA<DataBackupException>().having(
              (e) => e.message,
              'commit status',
              contains('committed'),
            ),
          ),
        );
        expect(injected, isTrue);
        expect(sync.isInMaintenance, isFalse);
      } finally {
        SyncSettingsService.debugOnConditionalClear = null;
        if (sync.isInMaintenance) await sync.leaveMaintenance(aborted: true);
      }
    },
  );
  test(
    'J1 | interrupted journal publication should leave the previous phase readable',
    () async {
      await PersistenceService().loadEvents();
      await local.close();
      final base = device.path;
      final current = File(RestoreJournal.journalPath(base));
      final tmp = File('${current.path}.tmp');
      final prior = {
        'format_version': 1,
        'phase': 'staging',
        'created_at': t1,
        'database_path': await local.databasePath,
        'knowledge_path': p.join(base, 'knowledge'),
        'had_database': false,
        'had_knowledge': false,
      };
      await RestoreJournal.writeJournal(base, prior);
      expect((await RestoreJournal.readJournal(base))?['phase'], 'staging');
      final parent = Zone.current;
      await expectLater(
        IOOverrides.runZoned(
          () => RestoreJournal.writeJournal(base, {
            ...prior,
            'phase': 'prepared',
            'had_database': true,
          }),
          createFile: (name) => name == tmp.path
              ? _StopBeforeRename(tmp)
              : parent.run(() => File(name)),
        ),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.message,
            'detail',
            'interrupted at journal install',
          ),
        ),
      );
      final read = await RestoreJournal.readJournal(base);
      await PersistenceService().loadEvents();
      await local.close();
      await PersistenceService().loadEvents();
      expect(read?['phase'], 'staging');
    },
  );
  test('N1 | delayed note history must not remove a later deletion', () async {
    final notes = NotePersistenceService();
    final db = await local.database;
    await notes.versions('n1');
    final history = await openDatabase(
      p.join(p.dirname(db.path), 'diary_backup.db'),
    );
    final entered = Completer<void>(), release = Completer<void>();
    final holding = history.transaction((txn) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final saving = notes.upsertNote(
      NoteItem(
        id: 'n1',
        title: 'edited',
        deltaJson: '[]',
        plainTextPreview: '',
        createdAt: DateTime.parse(t1),
        updatedAt: DateTime.parse(t2),
      ),
    );
    try {
      for (int i = 0; i < 100 && (await db.query('notes')).isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect((await db.query('notes')).single['title'], 'edited');
      await notes.deleteNotes(['n1']);
      expect(
        (await db.query('deleted_records')).single['record_key'],
        'note:n1',
      );
    } finally {
      release.complete();
      await holding;
      await saving;
    }
    final tombstones = await db.query('deleted_records');
    expect(tombstones.single['record_key'], 'note:n1');
    await exchange('note', 'n1', note('old remote copy', t1));
    final after = await db.query('notes');
    expect(after, isEmpty);
  });

  test(
    'newer metadata without a local file retains the last remote markdown',
    () async {
      final item = await FileLibraryService().addText(
        title: 'old',
        content: 'keep',
      );
      final db = await local.database;
      final row = (await db.query('file_items')).single;
      final text = await File(item.markdownPath).readAsString();
      await File(item.markdownPath).delete();
      await db.update('file_items', {'title': 'new', 'updated_at': t3});
      final writes = await exchange('file_item', item.id, {
        ...row,
        'updated_at': t2,
        'markdown_content': text,
        'markdown_path': '',
        'local_path': '',
        'tag_ids': [],
      });
      final data = jsonDecode(writes.single['payload_json'] as String);
      expect(data['markdown_content'], text);
      expect(data['title'], 'new');
    },
  );

  test('plan decisions are symmetric for deletions in both directions', () {
    for (final kind in ['planner_definition', 'planner_checkin']) {
      for (final stamp in [t1, t2, t3]) {
        final live = SyncRecord(
          entityType: kind,
          localId: 'p',
          payload: const {'a': 1},
          updatedAt: DateTime.parse(t2),
        );
        final deleted = SyncRecord(
          entityType: kind,
          localId: 'p',
          payload: const {},
          updatedAt: DateTime.parse(stamp),
          deletedAt: DateTime.parse(stamp),
        );
        final wins = kind == 'planner_definition' || stamp != t1;
        expect(
          SyncRecord.decide(live, deleted),
          wins ? SyncDecision.pull : SyncDecision.push,
        );
        expect(
          SyncRecord.decide(deleted, live),
          wins ? SyncDecision.push : SyncDecision.pull,
        );
        expect(SyncRecord.decide(live, live), SyncDecision.unchanged);
      }
    }
  });

  test(
    'interruption before the first touched marker retains the original database',
    () async {
      final db = await local.database;
      await db.insert('notes', note('original', t1));
      await local.close();
      final base = device.path;
      await RestoreJournal.writeJournal(base, {
        'phase': 'copying_database',
        'database_path': await local.databasePath,
        'knowledge_path': p.join(base, 'knowledge'),
        'had_database': true,
        'had_knowledge': false,
      });
      await Directory(
        RestoreJournal.oldDatabaseDir(base),
      ).create(recursive: true);
      expect(
        (await (await local.database).query('notes')).single['title'],
        'original',
      );
      expect(
        await Directory(RestoreJournal.directoryPath(base)).exists(),
        isFalse,
      );
    },
  );

  for (final fallback in [false, true]) {
    test(
      'batch deletion wins against a newer edit (fallback: $fallback)',
      () async {
        final db = await local.database;
        await db.insert('deleted_records', {
          'record_key': 'planner_definition:p1',
          'entity_type': 'planner_definition',
          'entity_id': 'p1',
          'deleted_at': t1,
        });
        await db.insert('notes', note('additional local note', t1));
        final remote = {
          'id': 'mockrecord00123',
          'owner': 'fixture',
          'entity_type': 'planner_definition',
          'local_id': 'p1',
          'updated_at': t2,
          'deleted_at': null,
          'payload_json': jsonEncode(plan('active', t2)),
        };
        final writes = <Map>[];
        var batchCount = 0;
        final pb = PocketBase(
          'https://fixture.invalid',
          httpClientFactory: () => MockClient((request) async {
            if (request.method == 'GET') {
              final noteLookup =
                  request.url.queryParameters['filter']?.contains('n1') ??
                  false;
              final items = noteLookup ? [] : [remote];
              return http.Response(
                jsonEncode({
                  'page': 1,
                  'perPage': 500,
                  'totalItems': items.length,
                  'totalPages': 1,
                  'items': items,
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            final body = jsonDecode(request.body) as Map;
            if (request.url.path.endsWith('/batch')) {
              batchCount++;
              if (fallback) {
                return http.Response('{"message":"batch disabled"}', 400);
              }
              final requests = body['requests'] as List;
              writes.addAll(requests.map((e) => e['body'] as Map));
              return http.Response(
                jsonEncode([
                  for (final _ in requests) {'status': 200, 'body': {}},
                ]),
                200,
              );
            }
            writes.add(body);
            return http.Response('{}', 200);
          }),
        );
        await CloudSyncService.instance.syncAccount(pb, 'fixture');
        expect(batchCount, 1);
        expect(writes, hasLength(2));
        expect(
          writes.singleWhere(
            (e) => e['entity_type'] == 'planner_definition',
          )['deleted_at'],
          t1,
        );
      },
    );
  }
}
