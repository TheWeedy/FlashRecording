import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:recordmytime/utils/cloud_sync_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_schema.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'v13 migration preserves local reminder ID, all habit fields and dated journals',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await db.execute(
          'CREATE TABLE planner_entries(id INTEGER PRIMARY KEY AUTOINCREMENT,body TEXT NOT NULL)',
        );
        final e = PlanEntry.fresh(true, 1, DateTime(2026, 12))
          ..data['title'] = '测试阅读';
        e.data['reminder'] = 450;
        e.logs['2026-12-04'] = {'count': 2, 'note': '读完'};
        await db.insert('planner_entries', {
          'id': 92,
          'body': jsonEncode(e.data),
        });
        await db.transaction(createPlannerSyncSchema);
        final read = (await PlanStore.read(db)).single;
        expect(read.id, 92);
        expect(read.data, e.data);
      } finally {
        await db.close();
      }
    },
  );
  final url = Platform.environment['PLAN_QA_LOOPBACK'];
  test(
    'two separate device databases sync via PocketBase under a disposable user',
    () async {
      final base = Uri.parse(url!);
      expect(base.host, '127.0.0.1');
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dir = await Directory.systemTemp.createTemp('planner_2device');
      final pb = PocketBase(url),
          user = pb.collection('users'),
          records = pb.collection('sync_records');
      final email =
          'planner-qa-${DateTime.now().microsecondsSinceEpoch}@example.invalid';
      final password = base64UrlEncode(
        List.generate(32, (_) => Random.secure().nextInt(256)),
      );
      final account = await user.create(
        body: {
          'email': email,
          'password': password,
          'passwordConfirm': password,
        },
      );
      Future<void> device(String key) async {
        await LocalDatabase.instance.close();
        final root = await Directory(
          '${dir.path}/$key',
        ).create(recursive: true);
        await databaseFactory.setDatabasesPath(root.path);
      }

      Future<void> sync() =>
          CloudSyncService.instance.syncAccount(pb, account.id);
      final today = DateTime(2026, 12, 4);
      try {
        await user.authWithPassword(email, password);
        await device('android');
        final h = PlanEntry.fresh(true, 0, today)..data['title'] = '习惯';
        h.logs[dateKey(today)] = {'count': 1, 'note': '测试日志'};
        await PlanStore.save(h);
        await sync();
        await device('mac');
        final task = PlanEntry.fresh(false, 1, today)..data['title'] = '四象限';
        task.data['steps'] = [
          {'text': '检查', 'done': false},
        ];
        await PlanStore.save(task);
        expect(task.id, h.id); // both devices allocate the integer 1 locally
        await sync();
        final imported = (await PlanStore.load()).singleWhere((v) => v.habit);
        expect(imported.id, isNot(h.id));
        expect(imported.logs, h.logs);
        imported.logs['2026-12-05'] = {'count': 2, 'note': 'Mac 日志'};
        await PlanStore.save(imported);
        await device('android');
        final a = (await PlanStore.load()).single;
        a.data['title'] = '改名';
        a.logs['2026-12-06'] = {'count': 1, 'note': 'Android 日志'};
        await PlanStore.save(a);
        await sync();
        await device('mac');
        await sync();
        final m = (await PlanStore.load()).singleWhere((v) => v.habit);
        expect(m.logs.length, 3);
        expect(m.title, '改名');
        m.logs.remove('2026-12-05');
        await PlanStore.save(m);
        final t = (await PlanStore.load()).singleWhere((v) => !v.habit);
        t.data['q'] = 3;
        t.data['steps'][0]['done'] = true;
        await PlanStore.save(t);
        await sync();
        await device('android');
        await sync();
        final list = await PlanStore.load(),
            habit = list.singleWhere((v) => v.habit),
            todo = list.singleWhere((v) => !v.habit);
        expect(habit.logs.keys, unorderedEquals(['2026-12-04', '2026-12-06']));
        expect(todo.data['q'], 3);
        expect(todo.data['steps'][0]['done'], true);
        await PlanStore.remove(todo.id!);
        await sync();
        await device('mac');
        final stale = (await PlanStore.load()).singleWhere((v) => !v.habit);
        stale.data['title'] = '离线旧副本';
        await PlanStore.save(stale);
        await sync();
        expect((await PlanStore.load()).single.habit, true);
        await PlanStore.remove(m.id!);
        await sync();
        await device('android');
        await sync();
        expect(await PlanStore.load(), isEmpty);
      } finally {
        await LocalDatabase.instance.close();
        await dir.delete(recursive: true);
        if (!pb.authStore.isValid) await user.authWithPassword(email, password);
        for (final row in await records.getFullList(
          filter: 'owner="${account.id}"',
        )) {
          await records.delete(row.id);
        }
        expect(
          await records.getFullList(filter: 'owner="${account.id}"'),
          isEmpty,
        );
        await user.delete(account.id);
      }
    },
    skip: url == null
        ? 'Set PLAN_QA_LOOPBACK to an SSH-forwarded PocketBase URL to run live QA'
        : false,
  );
}
