import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/entry_views.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_motion.dart';

void main() {
  testWidgets('strike advances, exit closes the row, undo clears the stroke', (
    t,
  ) async {
    Widget row(bool done, bool exit) => MaterialApp(
      home: Scaffold(
        body: TaskExit(
          pending: exit,
          exiting: exit,
          child: TaskInk('first line\nsecond line', done: done),
        ),
      ),
    );
    double fade() => t
        .widget<Opacity>(
          find.descendant(
            of: find.byType(TaskInk),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    await t.pumpWidget(row(false, false));
    final height = t.getSize(find.byType(TaskExit)).height;
    expect(fade(), 1);
    await t.pumpWidget(row(true, false));
    await t.pump(const Duration(milliseconds: 135));
    expect(fade(), inExclusiveRange(.58, 1));
    expect(
      t
          .widget<CustomPaint>(
            find
                .descendant(
                  of: find.byType(TaskInk),
                  matching: find.byType(CustomPaint),
                )
                .first,
          )
          .foregroundPainter,
      isNotNull,
    );
    await t.pumpAndSettle();
    expect(fade(), closeTo(.58, .001));
    await t.pumpWidget(row(true, true));
    await t.pump(const Duration(milliseconds: 85));
    expect(
      t.getSize(find.byType(TaskExit)).height,
      inExclusiveRange(0, height),
    );
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(TaskExit)).height, 0);
    await t.pumpWidget(row(false, false));
    await t.pumpAndSettle();
    expect(fade(), 1);
  });
  testWidgets(
    'task detail completes once, preserves a draft and animates subtasks',
    (t) async {
      var task = PlanEntry.fresh(false, 1, DateTime.now())
        ..data['title'] = 'Draft'
        ..data['steps'] = [
          {'text': 'Step', 'done': false},
        ];
      var writes = 0;
      await t.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (c, set) => TaskReadingPage(
              task,
              save: (n) async {
                writes++;
                set(() => task = n);
                return true;
              },
              edit: (_) {},
              menu: const SizedBox(),
              tint: Colors.red,
            ),
          ),
        ),
      );
      await t.enterText(find.byType(TextField).first, 'Updated');
      await t.pump();
      await t.tap(find.byType(Checkbox).first);
      await t.pump();
      await t.tap(find.byType(Checkbox).first);
      await t.pump(const Duration(milliseconds: 150));
      expect(writes, 1);
      expect(task.title, 'Updated');
      expect(task.data['done'], true);
      await t.pump(const Duration(milliseconds: 250));
      await t.tap(find.byType(Checkbox).last);
      await t.pumpAndSettle();
      expect(task.data['steps'][0]['done'], true);
      expect(
        t.widgetList<TaskInk>(find.byType(TaskInk)).every((w) => w.done),
        true,
      );
    },
  );
}
