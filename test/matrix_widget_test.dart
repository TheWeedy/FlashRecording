import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/widget_bridge.dart';

void main() {
  test('桌面四象限只共享未完成任务摘要，按置顶和到期日排序', () {
    PlanEntry entry(
      int id, {
      int q = 1,
      bool pin = false,
      bool done = false,
      bool habit = false,
      String due = '',
    }) => PlanEntry({
      'title': '任务$id',
      'q': q,
      'pin': pin,
      'done': done,
      'habit': habit,
      'due': due,
      'memo': 'private',
    }, id: id);
    final groups = matrixSnapshot([
      entry(1),
      entry(2, due: '2026-12-20'),
      entry(3, pin: true),
      entry(4, done: true),
      entry(5, habit: true),
      entry(6, q: 3),
      entry(7, due: '2026-12-18'),
      entry(8, q: -1),
    ]);
    expect(groups.map((g) => g['count']), [0, 4, 0, 1]);
    expect((groups[1]['tasks'] as List).map((t) => t['id']), [3, 7, 2, 1]);
    expect(jsonEncode(groups), isNot(contains('private')));
  });
  test('任务较多时保留总数并限制快照体积', () {
    final groups = matrixSnapshot(
      List.generate(
        12,
        (i) => PlanEntry({
          'title': '📖' * 100,
          'q': 0,
          'habit': false,
          'pin': false,
          'due': '',
          'done': false,
        }, id: i + 1),
      ),
    );
    final tasks = groups.first['tasks'] as List;
    expect(tasks.length, 6);
    expect(groups.first['count'], 12);
    expect(tasks.first['title'], '📖' * 80);
  });
}
