import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_reminders.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/notification_preferences.dart';
import 'package:recordmytime/utils/notification_service.dart';
import 'package:recordmytime/widgets/miuix_controls.dart';
import 'package:recordmytime/widgets/notification_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = NotificationService.instance;
  final calls = <MethodCall>[];
  final changes = <String>[];
  late SharedPreferences prefs;
  var allowed = true;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'late_rollover': true});
    prefs = await SharedPreferences.getInstance();
    await AppPreferencesService.instance.load();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    allowed = true;
    calls.clear();
    changes.clear();
    messenger.setMockMethodCallHandler(plugin, (call) async {
      calls.add(call);
      return call.method == 'show' ? null : allowed;
    });
    messenger.setMockMethodCallHandler(PlanReminders.channel, (call) async {
      if (call.method == 'plannerAlarm') {
        calls.add(call);
        return true;
      }
      expect(call.method, 'refreshNotifications');
      final key = call.arguments as String;
      changes.add('$key:${prefs.getBool(key)}');
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(plugin, null);
    messenger.setMockMethodCallHandler(PlanReminders.channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> show(WidgetTester t, {bool compact = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = compact ? const Size(320, 490) : const Size(555, 385);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(dark: compact),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(compact ? 1.4 : 1)),
          child: child!,
        ),
        home: const Scaffold(
          body: SingleChildScrollView(child: NotificationSettings()),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder row(ReminderCategory c) => find.byKey(ValueKey(c));
  bool on(WidgetTester t, ReminderCategory c) =>
      t.widget<MiuixSwitchTile>(row(c)).value;
  Future<void> toggle(WidgetTester t, ReminderCategory c) async {
    await t.ensureVisible(row(c));
    await t.pumpAndSettle();
    await t.tap(row(c));
    await t.pumpAndSettle();
  }

  testWidgets('three independent opt-outs survive reopening and text scaling', (
    t,
  ) async {
    await show(t, compact: true);
    expect(find.text('任务提醒'), findsOneWidget);
    expect(find.text('计划提醒'), findsOneWidget);
    expect(find.text('睡前通知'), findsOneWidget);
    const categories = ReminderCategory.values;
    final off = <ReminderCategory>{};
    for (final c in categories) {
      expect(on(t, c), isTrue);
      await toggle(t, c);
      off.add(c);
      for (final other in categories) {
        expect(on(t, other), !off.contains(other));
      }
    }
    expect(calls, isEmpty, reason: 'Muting must not request OS permission');
    await t.pumpWidget(const SizedBox());
    await prefs.reload();
    await show(t);
    for (final c in categories) {
      expect(on(t, c), isFalse);
      await toggle(t, c);
      expect(on(t, c), isTrue);
    }
    expect(changes, [
      'notifications_task:false',
      'notifications_planner:false',
      'notifications_bedtime:false',
      'notifications_task:true',
      'notifications_planner:true',
      'notifications_bedtime:true',
    ]);
    expect(prefs.getBool('late_rollover'), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('failed scheduling rolls back only the affected preference', (
    t,
  ) async {
    await show(t);
    await toggle(t, ReminderCategory.task);
    final values = <bool>[];
    messenger.setMockMethodCallHandler(PlanReminders.channel, (call) async {
      values.add(ReminderCategory.planner.enabled(prefs));
      if (values.length == 1) throw PlatformException(code: 'alarm');
      return null;
    });
    await toggle(t, ReminderCategory.planner);
    expect(values, [false, true]);
    expect(on(t, ReminderCategory.planner), isTrue);
    expect(on(t, ReminderCategory.task), isFalse);
    expect(find.textContaining('通知设置更新失败'), findsOneWidget);
  });

  testWidgets('denied system permission is separate from the app preference', (
    t,
  ) async {
    await show(t);
    await toggle(t, ReminderCategory.bedtime);
    allowed = false;
    await toggle(t, ReminderCategory.bedtime);
    expect(on(t, ReminderCategory.bedtime), isTrue);
    expect(find.text('请在系统设置中允许通知。'), findsOneWidget);
    expect(calls.map((c) => c.method), [
      'areNotificationsEnabled',
      'requestNotificationsPermission',
    ]);
  });

  test(
    'muted manual tasks neither request permission nor report a send',
    () async {
      Future<TaskReminderResult> send() =>
          service.showTodoReminder(id: 13, title: 'Read', body: '提醒');
      await service.setEnabled(ReminderCategory.task, false);
      expect(await send(), TaskReminderResult.muted);
      expect(calls, isEmpty);
      await service.setEnabled(ReminderCategory.task, true);
      allowed = false;
      expect(await send(), TaskReminderResult.permissionDenied);
      allowed = true;
      await service.setEnabled(ReminderCategory.planner, false);
      await service.setEnabled(ReminderCategory.bedtime, false);
      expect(await send(), TaskReminderResult.sent);
      final sent = calls.singleWhere((c) => c.method == 'show');
      expect(sent.arguments['payload'], 'task:13');
      expect(sent.arguments['platformSpecifics']['tag'], 'task');
    },
  );

  test(
    'Android continues sending edited planner rules and removals while muted',
    () async {
      await service.setEnabled(ReminderCategory.planner, false);
      final habit = PlanEntry.fresh(true, 0, DateTime(2026, 1, 1))
        ..data.addAll({'title': '水', 'reminder': 600});
      await PlanReminders.update(4, habit);
      habit.data['reminder'] = 750;
      await PlanReminders.update(4, habit);
      await PlanReminders.update(4, null);
      expect(calls, hasLength(3));
      expect(jsonDecode(calls.first.arguments['rule'])['reminder'], 600);
      expect(jsonDecode(calls[1].arguments['rule'])['reminder'], 750);
      expect(calls.last.arguments['rule'], isNull);
      expect(ReminderCategory.planner.enabled(prefs), isFalse);
    },
  );

  test(
    'macOS cancels only planner notices, then rebuilds future reminders from local plans',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      final dir = await Directory.systemTemp.createTemp(
        'test-notification-prefs',
      );
      await databaseFactory.setDatabasesPath(dir.path);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (_) async => dir.path);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null);
        await (await LocalDatabase.instance.database).close();
        await dir.delete(recursive: true);
      });
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final entry = PlanEntry.fresh(false, 0, tomorrow)
        ..data.addAll({
          'title': 'Tomorrow',
          'due': dateKey(tomorrow),
          'reminder': 650,
        });
      await PlanStore.save(entry);
      final cancelled = <int>[], scheduled = <String>[];
      messenger.setMockMethodCallHandler(plugin, (call) async {
        switch (call.method) {
          case 'pendingNotificationRequests':
            return [
              if (!cancelled.contains(-61000))
                {'id': -61000, 'payload': 'planner:1:old'},
              {'id': 22, 'payload': 'task:22'},
            ];
          case 'getActiveNotifications':
            return [
              {'id': -61001, 'payload': 'planner:2:old'},
              {'id': 23, 'payload': 'task:23'},
            ];
          case 'cancel':
            cancelled.add(call.arguments as int);
          case 'zonedSchedule':
            scheduled.add(call.arguments['payload'] as String);
          default:
            fail('Unexpected ${call.method}');
        }
        return null;
      });
      await service.setEnabled(ReminderCategory.planner, false);
      await PlanReminders.refreshMac(report: true);
      expect(cancelled, [-61000, -61001]);
      expect(scheduled, isEmpty);
      await service.setEnabled(ReminderCategory.planner, true);
      expect(scheduled.single, startsWith('planner:${entry.id}:'));
      expect((await PlanStore.load()).single.data['reminder'], 650);
    },
  );
}
