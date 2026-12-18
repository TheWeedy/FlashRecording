import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:recordmytime/features/planner/entry_views.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_screen.dart';

void main() {
  for (final action in ['board', 'task:17', 'quad:2', 'add', 'task:99']) {
    testWidgets('桌面小部件入口 $action', (t) async {
      SharedPreferences.setMockInitialValues({});
      final task = PlanEntry.fresh(false, 2, DateTime(2026, 12, 5))..id = 17;
      task.data['title'] = '桌面入口任务';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlannerScreen(
              widgetAction: action,
              loadEntries: () async => [task],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('习惯打卡'), findsNothing);
      if (action == 'task:17') {
        expect(find.byType(TaskReadingPage), findsOneWidget);
      }
      if (action == 'add') expect(find.byType(QuickTask), findsOneWidget);
      if (action == 'quad:2') {
        expect(find.widgetWithText(AppBar, '不重要但紧急'), findsOneWidget);
      }
      if (action == 'board') expect(find.text('桌面入口任务'), findsOneWidget);
      if (action == 'task:99') expect(find.text('此任务已删除'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
