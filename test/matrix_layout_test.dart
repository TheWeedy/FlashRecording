import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_screen.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/utils/cloud_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final out = Platform.environment['MATRIX_PREVIEWS'];
  setUpAll(() async {
    if (out == null) return;
    final font = rootBundle.load('assets/fonts/NotoSerifCJKsc-Regular.otf');
    for (final family in ['Roboto', 'NotoSerifSC', 'sans-serif', 'Ahem']) {
      await (FontLoader(family)..addFont(font)).load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final (name, size, scale, dark) in [
    ('phone', const Size(390, 844), 1.0, false),
    ('compact', const Size(555, 385), 1.0, true),
    ('large-type', const Size(320, 700), 1.4, true),
  ]) {
    testWidgets('Three layouts, paging, task details and sync refresh: $name', (
      t,
    ) async {
      SharedPreferences.setMockInitialValues({
        'interface_language_mode': name == 'compact' ? 'english' : 'chinese',
      });
      await AppPreferencesService.instance.load();
      final now = DateTime.now();
      final longTitle =
          '整理用户访谈与调研记录，给下一轮的原型评审准备中英文问题清单。 Prepare interview notes for the next design review.';
      final titles = [
        [
          '确认会议时间',
          longTitle,
          '整理发票',
          '发送周报',
          '预约体检',
          '校对合同',
          '确认交付',
          '回复客户',
          '提交申请',
        ],
        ['阅读与笔记', '规划下一周', 'Review the sprint backlog'],
        ['转发会议纪要', '确认快递'],
        ['整理书架', '清理下载目录'],
      ];
      final items = [
        for (final (q, group) in titles.indexed)
          for (final (i, title) in group.indexed)
            PlanEntry.fresh(false, q, now)
              ..id = q * 100 + i + 1
              ..data['title'] = title,
      ];
      final before = jsonEncode(items.map((e) => e.data).toList());
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      int loads = 0;
      final key = GlobalKey();
      Future<void> show() async {
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.light(dark: dark, still: true),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: PageView(
                  children: [
                    PlannerScreen(
                      widgetAction: 'board',
                      loadEntries: () async {
                        loads++;
                        return items;
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Future<void> capture(String label) async {
        expect(t.takeException(), isNull);
        if (out == null) return;
        await t.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$out/$name-$label.png',
          ).writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      Finder by(String k) => find.byKey(ValueKey(k));
      Future<void> choose(String mode) async {
        final button = by('matrix-layout');
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
        await t.tap(by('layout-$mode'));
        await t.pumpAndSettle();
        expect(
          (await SharedPreferences.getInstance()).getString(
            'planner.matrix.layout',
          ),
          mode,
        );
      }

      await show();
      expect(t.getSize(by('quadrant-0')).height, greaterThanOrEqualTo(300));
      expect(
        t.getTopLeft(by('quadrant-1')).dy,
        t.getTopLeft(by('quadrant-0')).dy,
      );
      expect(
        t.getTopLeft(by('quadrant-2')).dy,
        greaterThan(t.getBottomLeft(by('quadrant-0')).dy),
      );
      await capture('grid');
      await choose('vertical');
      for (int i = 1; i < 4; i++) {
        expect(
          t.getTopLeft(by('quadrant-$i')).dy,
          greaterThan(t.getBottomLeft(by('quadrant-${i - 1}')).dy),
        );
      }
      await capture('vertical');
      await t.pumpAndSettle();
      await t.tap(find.text(longTitle));
      await t.pumpAndSettle();
      expect(
        t
            .widgetList<TextField>(find.byType(TextField))
            .any((e) => e.controller?.text == longTitle),
        isTrue,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      await choose('horizontal');
      await capture('horizontal');
      expect(t.getSize(by('quadrant-0')).width, greaterThan(size.width - 50));
      await t.drag(by('matrix-strip'), Offset(-size.width * .83, 0));
      await t.pumpAndSettle();
      expect(by('options-1').hitTestable(), findsOneWidget);
      for (int i = 2; i <= 3; i++) {
        await t.tap(by('next-quadrant'));
        await t.pumpAndSettle();
        expect(by('options-$i').hitTestable(), findsOneWidget);
      }
      await capture('last');
      await t.tap(by('previous-quadrant'));
      await t.pumpAndSettle();
      expect(by('options-2').hitTestable(), findsOneWidget);
      expect(jsonEncode(items.map((e) => e.data).toList()), before);
      expect(loads, 1);
      await t.pumpWidget(const SizedBox());
      await show();
      expect(by('matrix-strip'), findsOneWidget);
      expect(loads, 2);
      items.first.data['title'] = 'Remote update';
      CloudSyncService.instance.plannerRevision.value++;
      await t.pumpAndSettle();
      expect(loads, 3);
      expect(find.text('Remote update'), findsOneWidget);
      if (name == 'compact') {
        t.view.physicalSize = const Size(900, 640);
        await t.pumpAndSettle();
        expect(by('options-1').hitTestable(), findsOneWidget);
        await t.tap(by('next-quadrant'));
        await t.pumpAndSettle();
        expect(by('options-2').hitTestable(), findsOneWidget);
        t.view.physicalSize = const Size(1480, 800);
        await t.pumpAndSettle();
        for (int i = 0; i < 4; i++) {
          expect(
            t.getTopLeft(by('quadrant-$i')).dy,
            t.getTopLeft(by('quadrant-0')).dy,
          );
          expect(by('options-$i').hitTestable(), findsOneWidget);
        }
        await capture('wide');
        t.view.physicalSize = size;
        await t.pumpAndSettle();
      }
      await choose('grid');
      expect(by('matrix-strip'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
