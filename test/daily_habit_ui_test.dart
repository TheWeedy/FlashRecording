import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/entry_views.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/models/time_event.dart';
import 'package:recordmytime/utils/record_day.dart';
import 'package:recordmytime/widgets/schedule_timeline.dart';

void main() {
  testWidgets('同一时段的不同标签在日视图中依次向下排列', (t) async {
    final date = DateTime(2026, 12, 20, 10);
    TimeEvent event(int i) => TimeEvent(
      id: '$i',
      hours: 0,
      minutes: i == 2 ? 0 : 30,
      recordMode: i == 2 ? EventRecordMode.count : EventRecordMode.duration,
      description: 'entry $i',
      addedAt: date.add(Duration(minutes: i)),
      type: EventType.study,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScheduleTimeline(
            date: date,
            events: [event(2), event(1), event(0)],
            week: false,
            tag: (e) => 'tag ${e.id}',
            color: (_) => Colors.blue,
            duration: (m) => '$m min',
          ),
        ),
      ),
    );
    final boxes = [
      for (var i = 0; i < 3; i++) t.getRect(find.text('entry $i')),
    ];
    for (var i = 1; i < 3; i++) {
      expect(boxes[i].top, greaterThan(boxes[i - 1].bottom));
      expect(boxes[i].left, boxes.first.left);
    }
    expect(find.text('09:30'), findsOneWidget);
    expect(find.text('10:02'), findsOneWidget);
  });

  testWidgets('完成后滑块停在右侧，上拉和点击均可打开记录', (t) async {
    final today = RecordDay.today;
    final e = PlanEntry.fresh(true, 0, today);
    var visits = 0;
    Widget page() => MaterialApp(
      home: HabitLanding(
        e,
        tick: () {},
        records: () => visits++,
        menu: const SizedBox(),
      ),
    );
    await t.pumpWidget(page());
    final knob = find.byType(CircleAvatar);
    final x = t.getCenter(find.byType(Scaffold)).dx;
    expect(t.getCenter(knob).dx, lessThan(x));
    e.logs[dateKey(today)] = {'count': 1};
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(t.getCenter(knob).dx, greaterThan(x));
    final history = find.byKey(const ValueKey('habit-history'));
    await t.drag(history, const Offset(0, -100));
    await t.pumpAndSettle();
    expect(visits, 1);
    await t.tap(history);
    expect(visits, 2);
    await t.drag(history, const Offset(0, 70));
    expect(visits, 2);
  });
}
