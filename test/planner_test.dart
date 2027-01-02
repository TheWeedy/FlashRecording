import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_form.dart';
import 'package:recordmytime/utils/local_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final friday = DateTime(2026, 12, 4);
  test(
    'goal and planned weekdays govern streak, before start and after end are excluded',
    () {
      final e = PlanEntry.fresh(true, 0, DateTime(2026, 11, 30));
      e.data.addAll({
        'week': [1, 3, 5],
        'goal': 2,
        'end': '2026-12-06',
      });
      for (final d in ['2026-11-30', '2026-12-02']) {
        e.logs[d] = {'count': 2, 'note': ''};
      }
      expect(e.streak(friday), 2);
      expect(e.scheduled(DateTime(2026, 12, 7)), false);
      expect(e.scheduled(DateTime(2026, 11, 27)), false);
      e.logs[dateKey(friday)] = {'count': 1, 'note': ''};
      expect(e.complete(friday), false);
      e.logs[dateKey(friday)]['count'] = 2;
      expect(e.streak(friday), 3);
    },
  );
  test('deadline buckets and recurring task completion across months', () {
    final e = PlanEntry.fresh(false, 1, friday);
    expect(e.period(friday), 3);
    for (final p in [
      ('2026-12-03', 0),
      ('2026-12-04', 1),
      ('2026-12-10', 1),
      ('2026-12-11', 2),
    ]) {
      e.data['due'] = p.$1;
      expect(e.period(friday), p.$2);
    }
    e.markTask(true, friday);
    expect(e.period(friday), 4);
    e.data.addAll({
      'repeatDays': 7,
      'due': '2026-11-20',
      'steps': [
        {'text': 'Read', 'done': true},
      ],
    });
    e.markTask(true, friday);
    expect(e.data['due'], '2026-12-11');
    expect(e.data['steps'][0]['done'], false);
    expect(e.data['done'], false);
  });
  test('upgrade v12 preserves old rows and planner entries roundtrip', () async {
    final dir = await Directory.systemTemp.createTemp('planner_qa');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(dir.path);
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => dir.path);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
    });
    final path = await LocalDatabase.instance.databasePath;
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 12,
        onCreate: (db, _) async {
          await db.execute(
            "CREATE TABLE deleted_records(record_key TEXT PRIMARY KEY,entity_type TEXT,entity_id TEXT,deleted_at TEXT)",
          );
          await db.execute("CREATE TABLE notes (title TEXT)");
          await db.insert('notes', {'title': '已有笔记'});
        },
      ),
    );
    await old.close();
    final e = PlanEntry.fresh(true, 0, friday);
    e.data['title'] = '阅读';
    e.logs[dateKey(friday)] = {'count': 1, 'note': '读完一章'};
    await PlanStore.save(e);
    expect(
      (await PlanStore.load()).single.logs[dateKey(friday)]['note'],
      '读完一章',
    );
    final db = await LocalDatabase.instance.database;
    expect((await db.query('notes')).single['title'], '已有笔记');
    final updated = e.copy();
    updated.data['title'] = '读书';
    await PlanStore.save(updated);
    expect((await PlanStore.load()).single.title, '读书');
    await PlanStore.remove(e.id!);
    expect(await PlanStore.load(), isEmpty);
    await db.close();
    await dir.delete(recursive: true);
  });
  testWidgets('habit form validates name and saves a copy with custom goal', (
    t,
  ) async {
    final original = PlanEntry.fresh(true, 0, friday);
    PlanEntry? result;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog(
                  context: c,
                  builder: (_) => PlanForm(original.copy()),
                );
              },
              child: const Text('新建'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('新建'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('请输入名称'), findsOneWidget);
    await t.enterText(find.byType(TextFormField).at(0), '喝水');
    await t.enterText(find.byType(TextFormField).at(1), '3');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(result?.title, '喝水');
    expect(result?.data['goal'], 3);
    expect(original.title, isEmpty);
  });
}
