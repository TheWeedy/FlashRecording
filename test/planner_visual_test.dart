import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_screen.dart';
import 'package:recordmytime/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Platform.environment['PLAN_VISUAL_DIR'];
  setUpAll(() async {
    if (dir == null) return;
    final font = rootBundle.load('assets/fonts/NotoSerifCJKsc-Regular.otf');
    for (final family in [
      'Roboto',
      'NotoSerif',
      'NotoSerifSC',
      'sans-serif',
      'Ahem',
    ]) {
      await (FontLoader(family)..addFont(font)).load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  Future<void> capture(WidgetTester t, GlobalKey key, String name) async {
    if (dir == null) return;
    final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    await t.runAsync(() async {
      final im = await b.toImage(pixelRatio: 1.5);
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      await File('$dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
      im.dispose();
    });
  }

  for (final spec in [
    (390.0, 844.0, false, 1.0, 'phone'),
    (390.0, 844.0, true, 1.0, 'phone-dark'),
    (1152.0, 900.0, true, 1.0, 'desktop'),
    (320.0, 680.0, false, 1.4, 'large-type'),
  ]) {
    testWidgets(
      'planner layout ${spec.$5}: gaps, minimum height, interactions',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final completed = PlanEntry.fresh(false, 0, DateTime.now())..id = 3;
        completed.data.addAll({"title": "测试已完成", "done": true});
        final key = GlobalKey(),
            today = DateTime.now(),
            h = PlanEntry.fresh(true, 0, shiftDay(today, -10))..id = 1;
        h.data['askLog'] = true;
        h.data.addAll({'title': '睡前读十页书', 'group': '晚上', 'icon': '📖'});
        for (final i in [-4, -3, -1]) {
          h.logs[dateKey(shiftDay(today, i))] = {'count': 1, 'note': ''};
        }
        final task = PlanEntry.fresh(false, 1, today)..id = 2;
        task.data.addAll({
          'title': '整理本周的阅读笔记，并选出下周最值得继续研究的问题',
          'tag': '每周回顾',
          'memo': '回看这周的摘录，挑出一个值得深入追踪的问题。',
          'due': dateKey(shiftDay(today, -3)),
        });
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(spec.$1, spec.$2);
        addTearDown(t.view.reset);
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.light(dark: spec.$3, still: true),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(spec.$4),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: PlannerScreen(
                  loadEntries: () async => [
                    h,
                    task,
                    completed,
                    if (spec.$5 == 'phone-dark')
                      for (final pair in [
                        (0, '准备周一的汇报'),
                        (0, '核对项目的截止日期'),
                        (2, '回复会议邀请'),
                        (3, '整理收藏的书单'),
                      ])
                        PlanEntry.fresh(false, pair.$1, today)
                          ..id = pair.$2.hashCode
                          ..data['title'] = pair.$2,
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final first = find.byKey(const ValueKey('quadrant-0'));
        expect(t.getSize(first).height, greaterThanOrEqualTo(164));
        if (spec.$1 >= 640) {
          final other = find.byKey(const ValueKey('quadrant-1'));
          expect(t.getBottomLeft(first).dy, t.getBottomLeft(other).dy);
          expect(
            t.getTopLeft(other).dx - t.getTopRight(first).dx,
            greaterThanOrEqualTo(12),
          );
        }
        expect(t.takeException(), isNull);
        await capture(t, key, spec.$5);
        if (spec.$1 < 640) {
          expect(find.text('测试已完成'), findsNothing);
          final menu = find.byTooltip('四象限显示选项');
          await t.ensureVisible(menu);
          if (spec.$5 == 'phone-dark') {
            await capture(t, key, 'matrix-dark');
          }
          await t.tap(menu);
          await t.pumpAndSettle();
          await t.tap(find.byType(CheckedPopupMenuItem<bool>));
          await t.pumpAndSettle();
          expect(find.text('测试已完成'), findsOneWidget);
          expect(
            (await SharedPreferences.getInstance()).getBool(
              'planner_matrix_show_completed',
            ),
            true,
          );
          await t.tap(menu);
          await t.pumpAndSettle();
          await t.tap(find.byType(CheckedPopupMenuItem<bool>));
          await t.pumpAndSettle();
          expect(find.text('测试已完成'), findsNothing);
          expect(find.text(task.title), findsOneWidget);
          expect(t.takeException(), isNull);
          if (spec.$5 == 'phone-dark') {
            await t.ensureVisible(find.text(task.title));
            await t.tap(find.text(task.title));
            await t.pumpAndSettle();
            expect(find.byTooltip('任务设置'), findsOneWidget);
            expect(find.byType(TextField), findsNWidgets(2));
            await capture(t, key, 'task-tap-dark');
            await t.pageBack();
            await t.pumpAndSettle();
          }
          await t.drag(find.byType(ListView).first, const Offset(0, 900));
          await t.pumpAndSettle();
          await t.ensureVisible(find.byTooltip('添加习惯'));
          await t.tap(find.byTooltip('添加习惯'));
          await t.pumpAndSettle();
          final v = t.getRect(find.text('保存'));
          expect(v.bottom, lessThanOrEqualTo(spec.$2));
          expect(t.takeException(), isNull);
          if (spec.$5 == 'phone' || spec.$5 == 'phone-dark') {
            await capture(t, key, 'habit-form');
            t.view.viewInsets = const FakeViewPadding(bottom: 290);
            await t.pumpAndSettle();
            expect(
              t.getRect(find.text('保存')).bottom,
              lessThanOrEqualTo(spec.$2 - 290),
            );
            t.view.resetViewInsets();
            await t.pumpAndSettle();
            await t.tap(find.text('取消'));
            await t.pumpAndSettle();
            await t.tap(find.text('睡前读十页书'));
            await t.pumpAndSettle();
            await capture(
              t,
              key,
              spec.$5 == 'phone-dark' ? 'habit-tap-dark' : 'habit-tap-light',
            );
            await t.tap(find.text('滑动打卡  0/1'));
            await t.pumpAndSettle();
            expect(find.text('记录一下心得吧'), findsOneWidget);
            await t.tap(find.text('🙂'));
            await t.pumpAndSettle();
            await t.tap(find.text('取消'));
            await t.pumpAndSettle();
            await t.tap(find.text('查看打卡记录'));
            await t.pumpAndSettle();
            expect(find.byTooltip('上月'), findsOneWidget);
            expect(t.takeException(), isNull);
            await capture(
              t,
              key,
              spec.$5 == 'phone-dark' ? 'calendar-dark' : 'calendar',
            );
          }
        }
      },
    );
  }
}
