import 'package:recordmytime/utils/local_database.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/entry_views.dart';
import 'package:recordmytime/features/planner/matrix_view.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_form.dart';
import 'package:recordmytime/features/planner/planner_reminders.dart';
import 'package:recordmytime/features/planner/planner_screen.dart';
import 'package:recordmytime/utils/record_day.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final start = DateTime(2026, 12, 30);
  PlanEntry task(int id) => PlanEntry.fresh(false, 0, start)
    ..id = id
    ..data['title'] = 'task $id';
  test('视图规则可还原，筛选不改任务；旧任务没有虚构创建日期', () {
    final old = task(1);
    final item = task(2)
      ..data.addAll({
        'list': '阅读',
        'due': '2027-01-05',
        'tag': '书',
        'priority': 3,
        'createdAt': '2026-12-30T08:00:00.000Z',
      });
    final rule = MatrixView()
      ..name = 'Focus'
      ..list = '阅读'
      ..priority = 3
      ..date = DueFilter.week
      ..group = MatrixField.list
      ..sort = MatrixField.priority
      ..reverse = true;
    final v = MatrixView.decode(rule.encode());
    expect(v.name, 'Focus');
    expect(v.matches(item, start), isTrue);
    expect(v.matches(old, start), isFalse);
    expect(old.data['q'], 0);
    expect(v.groupKey(item, start), '阅读');
    expect(v.compare(item, old), isNegative);
    v.reverse = false;
    expect(v.compare(item, old), isPositive);
    v.group = MatrixField.created;
    expect(v.groupKey(old, start), '');
    expect(v.groupKey(item, start), isNotEmpty);
    v.group = MatrixField.tag;
    expect(v.groupKey(item, start), '书');
    v.group = MatrixField.none;
    expect(v.groupKey(item, start), '');
    item.data['due'] = '2027-01-06';
    expect(v.matches(item, start), isFalse);
    expect(MatrixView.decode('{').group, MatrixField.due);
  });
  test('间隔跨年，忽略休息日，定量封顶，完成日保留历史单位和目标', () {
    final e = PlanEntry.fresh(true, 0, start)
      ..data.addAll({
        'intervalDays': 3,
        'goal': 500,
        'amount': 300,
        'unit': 'ml',
        'end': '2027-01-05',
      });
    final day = DateTime(2027, 1, 2);
    expect(e.scheduled(day), isTrue);
    expect(e.scheduled(shiftDay(day, -1)), isFalse);
    expect(e.scheduled(shiftDay(day, 6)), isFalse);
    expect(e.nextCount(day), 300);
    e.logs[dateKey(day)] = {'count': 300};
    expect(e.nextCount(day), 500);
    e.logs[dateKey(day)] = {'count': 500, 'unit': 'ml', 'target': 500};
    e.logs[dateKey(start)] = {'count': 500, 'target': 500};
    e.data['goal'] = 1000;
    expect(e.progress(day), '500/500 ml');
    expect(e.streak(day), 2);
    expect(e.summary(day, DateTime(2027, 1, 5)), (
      month: 1,
      total: 2,
      rate: 50,
    ));
  });
  test('更换目标后旧日志保留达标口径，新日期使用新目标', () {
    final e = PlanEntry.fresh(true, 0, start)
      ..data.addAll({
        'legacyGoal': 1,
        'legacyUnit': '',
        'goal': 30,
        'unit': '页',
        'amount': 10,
      });
    e.logs[dateKey(start)] = {'count': 1, 'note': '旧记录'};
    expect(e.complete(start), isTrue);
    expect(e.progress(start), '1/1');
    expect(e.progress(shiftDay(start, 1)), '0/30 页');
  });
  test('提醒按业务日换日，跳过已达标、已归档、已结束和已完成任务', () {
    final now = DateTime(2026, 12, 31, 0, 30);
    final h = PlanEntry.fresh(true, 0, start)
      ..id = 42
      ..data.addAll({'intervalDays': 12, 'reminder': 60, 'end': '2027-01-11'});
    final t = task(1)..data.addAll({'due': '2026-12-31', 'reminder': 40});
    List<DateTime> times() => PlanReminders.occurrences(
      [h, t],
      now,
      boundary: 4,
    ).map((v) => v.at).toList();
    expect(times(), [
      DateTime(2026, 12, 31, 0, 40),
      DateTime(2026, 12, 31, 1),
      DateTime(2027, 1, 12, 1),
    ]);
    h.logs[dateKey(start)] = {'count': 1};
    t.data['done'] = true;
    expect(times(), [DateTime(2027, 1, 12, 1)]);
    h.data['archived'] = true;
    expect(times(), isEmpty);
    h.data.addAll({
      'archived': false,
      'end': '',
      'intervalDays': 0,
      'week': [1],
    });
    expect(times(), hasLength(60));
    expect(times().first, DateTime(2027, 1, 5, 1));
  });
  test('临时 SQLite 中旧日志跨归档恢复，任务元数据往返', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(
      'CREATE TABLE plan_definitions(id TEXT PRIMARY KEY,body TEXT,updated_at TEXT)',
    );
    await db.execute(
      'CREATE TABLE plan_keys(id INTEGER PRIMARY KEY,plan_id TEXT)',
    );
    await db.execute(
      'CREATE TABLE plan_checkins(id TEXT PRIMARY KEY,plan_id TEXT,day TEXT,body TEXT,updated_at TEXT)',
    );
    await db.execute(
      'CREATE TABLE deleted_records(record_key TEXT PRIMARY KEY)',
    );
    final e = PlanEntry.fresh(true, 0, start)..data['title'] = '习惯';
    e.logs[dateKey(start)] = {'count': 1, 'note': '旧日志', 'mood': 2};
    await PlanStore.write(db, e);
    final logs = await db.query('plan_checkins');
    final habit = (await PlanStore.read(db)).single;
    habit.data.addAll({
      'archived': true,
      'checkStyle': 'tap',
      'intervalDays': 3,
    });
    await PlanStore.write(db, habit);
    final archived = (await PlanStore.read(db)).single;
    expect(archived.archived, isTrue);
    archived.data['archived'] = false;
    await PlanStore.write(db, archived);
    expect(await db.query('plan_checkins'), logs);
    await PlanStore.write(
      db,
      PlanEntry.fresh(false, 1, start)
        ..data.addAll({'priority': 2, 'list': 'Work'}),
    );
    final result = await PlanStore.read(db);
    expect(result.first.archived, isFalse);
    expect(result.first.logs[dateKey(start)]['note'], '旧日志');
    expect(result.last.taskList, 'Work');
    expect(result.last.priority, 2);
    expect(result.last.data['createdAt'], isNotEmpty);
  });
  testWidgets('四格等大，规则持久化，锚点新增带入清单并可编辑日期与优先级', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1030, 910);
    addTearDown(t.view.reset);
    final items = [
      for (int i = 1; i < 7; i++)
        task(i)..data['list'] = i == 2 ? 'Work' : 'Home',
    ];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlannerScreen(
            widgetAction: 'board',
            loadEntries: () async => items,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final sizes = {
      for (int i = 0; i < 4; i++)
        t.getSize(find.byKey(ValueKey('quadrant-$i'))),
    };
    expect(sizes, hasLength(1));
    await t.tap(find.byKey(const ValueKey('options-0')));
    await t.pumpAndSettle();
    await t.tap(find.text('编辑象限规则'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).first, '重点');
    await t.enterText(find.byType(TextFormField).last, 'Work');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('task 1'), findsNothing);
    expect(find.text('task 2'), findsOneWidget);
    expect(
      MatrixView.decode(
        (await SharedPreferences.getInstance()).getString(
          'planner.matrix.view.0',
        ),
      ).list,
      'Work',
    );
    await t.tap(find.byKey(const ValueKey('options-0')));
    await t.pumpAndSettle();
    await t.tap(find.text('分组与排序'));
    await t.pumpAndSettle();
    await t.tap(find.text('截止时间').first);
    await t.pumpAndSettle();
    await t.tap(find.text('不分组').last);
    await t.pumpAndSettle();
    await t.tap(find.text('升序'));
    await t.pumpAndSettle();
    await t.tap(find.text('降序').last);
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    final saved = MatrixView.decode(
      (await SharedPreferences.getInstance()).getString(
        'planner.matrix.view.0',
      ),
    );
    expect(saved.group, MatrixField.none);
    expect(saved.reverse, isTrue);
    await t.tap(find.byTooltip('添加重点任务'));
    await t.pumpAndSettle();
    expect(find.byType(QuickTask), findsOneWidget);
    expect(find.text('Work'), findsWidgets);
    expect(t.widget<QuickTask>(find.byType(QuickTask)).entry.taskList, 'Work');
    expect(find.text('截止时间'), findsOneWidget);
    expect(find.text('优先级'), findsOneWidget);
    expect(t.getRect(find.byType(QuickTask)).bottom, lessThan(900));
    await t.tap(find.text('无优先级').last);
    await t.pumpAndSettle();
    await t.tap(find.text('高').last);
    await t.pumpAndSettle();
    expect(t.widget<QuickTask>(find.byType(QuickTask)).entry.priority, 3);
    await t.tap(find.text('截止时间'));
    await t.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('定量习惯表单可保存间隔、单位和单次增量', (t) async {
    PlanEntry? saved;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async {
                saved = await showDialog<PlanEntry>(
                  context: c,
                  builder: (_) => PlanForm(PlanEntry.fresh(true, 0, start)),
                );
              },
              child: const Text('Add'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Add'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).first, '阅读');
    await t.ensureVisible(find.text('每天'));
    await t.tap(find.text('每天'));
    await t.pumpAndSettle();
    await t.tap(find.text('间隔天数').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('intervalDays')), '3');
    await t.enterText(find.byType(TextFormField).at(2), '25');
    await t.enterText(find.byType(TextFormField).at(3), '10');
    await t.enterText(find.byType(TextFormField).at(4), '页');
    if (Platform.isMacOS || Platform.isAndroid) {
      expect(find.text('通知提醒'), findsOneWidget);
    }
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(saved?.step, 10);
    expect(saved?.interval, 3);
    expect(saved?.unit, '页');
    expect(saved?.progress(start), '0/25 页');
  });
  testWidgets('详情点击样式、达标统计和月历日志', (t) async {
    final day = RecordDay.today;
    final h = PlanEntry.fresh(true, 0, day)
      ..id = 1
      ..data.addAll({'title': '跑步', 'checkStyle': 'tap', 'icon': '🎯'});
    h.logs[dateKey(day)] = {'count': 1, 'note': '完成了'};
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PlannerScreen(loadEntries: () async => [h])),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('跑步'), findsNothing);
    await t.tap(find.byKey(const ValueKey('habit-disclosure')));
    await t.pumpAndSettle();
    await t.tap(find.text('跑步'));
    await t.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('今日已完成'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('habit-history')));
    await t.tap(find.byKey(const ValueKey('habit-history')));
    await t.pumpAndSettle();
    expect(find.textContaining('完成了'), findsOneWidget);
    await t.tap(find.byTooltip('上月'));
    await t.pumpAndSettle();
    expect(find.textContaining('完成了'), findsNothing);
    await t.tap(find.byTooltip('下月'));
    await t.pumpAndSettle();
    expect(find.textContaining('完成了'), findsOneWidget);
  });
  testWidgets('临时数据库：点击今日圆点、详情达标、日历刷新、归档与恢复', (t) async {
    SharedPreferences.setMockInitialValues({});
    final day = RecordDay.today;
    final h = PlanEntry.fresh(
      true,
      0,
      day,
    )..data.addAll({'title': '每日用水', 'unit': 'ml', 'goal': 500, 'amount': 300});
    await t.runAsync(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      final folder = await Directory.systemTemp.createTemp('planner_isolated');
      await databaseFactory.setDatabasesPath(folder.path);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (_) async => folder.path);
      await PlanStore.save(h);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null);
        await (await LocalDatabase.instance.database).close();
        await folder.delete(recursive: true);
      });
    });
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: PlannerScreen())),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('${dateKey(day)}  0/500 ml'));
    await t.pumpAndSettle();
    expect(find.textContaining('300/500 ml'), findsOneWidget);
    await t.tap(find.text('每日用水'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('滑动打卡'));
    await t.pumpAndSettle();
    expect(find.text('今日已完成'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('habit-history')));
    await t.pumpAndSettle();
    expect(find.textContaining('500/500 ml'), findsOneWidget);
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('更多操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('归档'));
    await t.pumpAndSettle();
    expect(find.text('已归档'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.text('已归档（1）'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('更多操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('恢复习惯'));
    await t.pumpAndSettle();
    expect(find.textContaining('500/500 ml'), findsNothing);
    await t.tap(find.byKey(const ValueKey('habit-disclosure')));
    await t.pumpAndSettle();
    expect(find.textContaining('500/500 ml'), findsOneWidget);
    expect((await PlanStore.load()).single.logs[dateKey(day)]['count'], 500);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
  });
}
