import 'dart:convert';
import 'package:flutter/material.dart';
import '../../utils/app_localizations.dart';
import 'planner_entry.dart';

enum MatrixField { none, due, created, list, tag, priority, title }

enum DueFilter { any, today, week, overdue, undated }

String priorityName(AppLocalizations l, int value) => [
  l.ui('无优先级', 'No priority', '優先度なし'),
  l.ui('低', 'Low', '低'),
  l.ui('中', 'Medium', '中'),
  l.ui('高', 'High', '高'),
][value];

String fieldName(AppLocalizations l, MatrixField field) => switch (field) {
  MatrixField.none => l.ui('不分组', 'No grouping', 'グループなし'),
  MatrixField.due => l.ui('截止时间', 'Due date', '期限'),
  MatrixField.created => l.ui('创建时间', 'Created', '作成日時'),
  MatrixField.list => l.ui('清单', 'List', 'リスト'),
  MatrixField.tag => l.ui('标签', 'Tag', 'タグ'),
  MatrixField.priority => l.ui('优先级', 'Priority', '優先度'),
  MatrixField.title => l.ui('任务名称', 'Task name', 'タスク名'),
};

// View preferences never rewrite task ownership or the widget snapshot.
class MatrixView {
  String name = '', list = '';
  int priority = -1;
  DueFilter date = DueFilter.any;
  MatrixField group = MatrixField.due, sort = MatrixField.due;
  bool reverse = false;
  bool get filtered =>
      list.isNotEmpty || priority >= 0 || date != DueFilter.any;

  MatrixView();
  String encode() => jsonEncode({
    'name': name,
    'list': list,
    'priority': priority,
    'date': date.name,
    'group': group.name,
    'sort': sort.name,
    'reverse': reverse,
  });
  factory MatrixView.decode(String? text) {
    if (text == null) return MatrixView();
    try {
      final d = jsonDecode(text) as Map;
      return MatrixView()
        ..name = d['name']
        ..list = d['list']
        ..priority = (d['priority'] as int).clamp(-1, 3)
        ..date = DueFilter.values.byName(d['date'])
        ..group = MatrixField.values.byName(d['group'])
        ..sort = MatrixField.values.byName(d['sort'])
        ..reverse = d['reverse'];
    } on Object {
      return MatrixView();
    }
  }

  String defaultDue(DateTime today) => switch (date) {
    DueFilter.today || DueFilter.week => dateKey(today),
    DueFilter.overdue => dateKey(shiftDay(today, -1)),
    _ => '',
  };

  bool matches(PlanEntry e, DateTime today) {
    if (list.isNotEmpty && e.taskList != list ||
        priority >= 0 && e.priority != priority) {
      return false;
    }
    final due = e.data['due'] as String, now = dateKey(today);
    return switch (date) {
      DueFilter.any => true,
      DueFilter.undated => due.isEmpty,
      DueFilter.today => due == now,
      DueFilter.overdue => due.isNotEmpty && due.compareTo(now) < 0,
      DueFilter.week =>
        due.compareTo(now) >= 0 &&
            due.compareTo(dateKey(shiftDay(today, 6))) <= 0,
    };
  }

  String _value(PlanEntry e, MatrixField field) => switch (field) {
    MatrixField.due => e.data['due'],
    MatrixField.list => e.taskList,
    MatrixField.created => e.data['createdAt'] ?? '',
    MatrixField.tag => e.data['tag'] ?? '',
    MatrixField.priority => '${e.priority}',
    MatrixField.title => e.title.toLowerCase(),
    MatrixField.none => '',
  };

  int compare(PlanEntry a, PlanEntry b) {
    if (a.data['done'] != b.data['done']) return a.data['done'] ? 1 : -1;
    if (a.data['pin'] != b.data['pin']) return a.data['pin'] ? -1 : 1;
    final x = _value(a, sort), y = _value(b, sort);
    if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1;
    var n = x.compareTo(y);
    if (n == 0) n = (a.id ?? 0).compareTo(b.id ?? 0);
    return reverse ? -n : n;
  }

  String groupKey(PlanEntry e, DateTime today) {
    if (group == MatrixField.due) return '${e.period(today)}';
    if (group == MatrixField.created) {
      final time = DateTime.tryParse(_value(e, group));
      return time == null ? '' : dateKey(time.toLocal());
    }
    return _value(e, group);
  }

  String label(AppLocalizations l, String key) {
    if (group == MatrixField.due) return l.planPeriod(int.parse(key));
    if (group == MatrixField.priority) return priorityName(l, int.parse(key));
    if (key.isNotEmpty) return key;
    return group == MatrixField.created
        ? l.ui('创建时间未知', 'Unknown creation date', '作成日不明')
        : l.ui('未设置', 'Not set', '未設定');
  }
}

class TaskFields extends StatelessWidget {
  const TaskFields(this.entry, this.lists, {super.key});
  final PlanEntry entry;
  final List<String> lists;
  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 3,
          child: ListField(
            initial: entry.taskList,
            lists: lists,
            onChanged: (v) => entry.data['list'] = v,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: priorityPicker(
            context,
            entry.priority,
            (v) => entry.data['priority'] = v,
          ),
        ),
      ],
    );
  }
}

class ListField extends StatefulWidget {
  const ListField({
    required this.initial,
    required this.lists,
    required this.onChanged,
    super.key,
  });
  final String initial;
  final List<String> lists;
  final ValueChanged<String> onChanged;
  @override
  State<ListField> createState() => _ListFieldState();
}

class _ListFieldState extends State<ListField> {
  late final controller = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => TextFormField(
    controller: controller,
    onChanged: (v) => widget.onChanged(v.trim()),
    decoration: InputDecoration(
      isDense: true,
      labelText: fieldName(c.l10n, MatrixField.list),
      suffixIcon: widget.lists.isEmpty
          ? null
          : PopupMenuButton<String>(
              tooltip: c.l10n.ui('选择清单', 'Select list', 'リストを選択'),
              icon: const Icon(Icons.expand_more),
              onSelected: (v) {
                controller.text = v;
                widget.onChanged(v);
              },
              itemBuilder: (_) => [
                for (final name in widget.lists)
                  PopupMenuItem(value: name, child: Text(name)),
              ],
            ),
    ),
  );
}

Widget picker<T extends Object>(
  String label,
  T current,
  Map<T, String> options,
  ValueChanged<T> onChange,
) => DropdownButtonFormField<T>(
  isExpanded: true,
  initialValue: current,
  decoration: InputDecoration(labelText: label, isDense: true),
  items: [
    for (final item in options.entries)
      DropdownMenuItem(
        value: item.key,
        child: Text(item.value, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (v) {
    if (v != null) onChange(v);
  },
);

Widget priorityPicker(
  BuildContext c,
  int value,
  ValueChanged<int> change, {
  bool any = false,
}) => picker(fieldName(c.l10n, MatrixField.priority), value, {
  if (any) -1: c.l10n.ui('全部', 'All', 'すべて'),
  for (int i = 3; i >= 0; i--) i: priorityName(c.l10n, i),
}, change);

Future<MatrixView?> editMatrixView(
  BuildContext context,
  MatrixView original,
  String title,
  List<String> lists,
  bool grouping,
) {
  final v = MatrixView.decode(original.encode());
  final l = context.l10n;
  return showDialog<MatrixView>(
    context: context,
    builder: (c) => AlertDialog(
      alignment: Alignment.center,
      title: Text(
        grouping
            ? l.ui('分组与排序', 'Group & sort', 'グループと並べ替え')
            : l.ui('编辑象限规则', 'Edit quadrant rules', '象限のルール'),
      ),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            if (grouping) ...[
              picker(l.ui('分组方式', 'Group by', 'グループ'), v.group, {
                for (final f in MatrixField.values)
                  if (f != MatrixField.title) f: fieldName(l, f),
              }, (x) => v.group = x),
              picker(l.ui('排序方式', 'Sort by', '並べ替え'), v.sort, {
                for (final f in MatrixField.values)
                  if (f != MatrixField.none) f: fieldName(l, f),
              }, (x) => v.sort = x),
              picker(
                l.ui('组内顺序', 'Order within groups', 'グループ内の順序'),
                v.reverse,
                {
                  false: l.ui('升序', 'Ascending', '昇順'),
                  true: l.ui('降序', 'Descending', '降順'),
                },
                (x) => v.reverse = x,
              ),
              Text(
                l.ui(
                  '置顶任务优先，已完成在后。',
                  'Pinned first, completed last.',
                  '固定を先頭、完了を末尾に表示。',
                ),
              ),
            ] else ...[
              TextFormField(
                initialValue: v.name,
                decoration: InputDecoration(
                  labelText: l.ui('象限名称', 'Quadrant name', '象限名'),
                  hintText: title,
                ),
                onChanged: (s) => v.name = s.trim(),
              ),
              ListField(
                initial: v.list,
                lists: lists,
                onChanged: (s) => v.list = s,
              ),
              picker(l.ui('日期', 'Date', '日付'), v.date, {
                DueFilter.any: l.ui('全部', 'All', 'すべて'),
                DueFilter.today: l.ui('今天', 'Today', '今日'),
                DueFilter.week: l.planPeriod(1),
                DueFilter.overdue: l.planPeriod(0),
                DueFilter.undated: l.planPeriod(3),
              }, (x) => v.date = x),
              priorityPicker(c, v.priority, (x) => v.priority = x, any: true),
              Text(
                l.ui(
                  '只筛选本机此象限，不移动任务。清单留空表示全部。',
                  'Filters this quadrant on this device only. Leave list blank for all.',
                  'この端末の象限内のみ絞り込みます。リストは空欄ですべて。',
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (grouping) {
              v.group = v.sort = MatrixField.due;
              v.reverse = false;
            } else {
              v.name = v.list = '';
              v.priority = -1;
              v.date = DueFilter.any;
            }
            Navigator.pop(c, v);
          },
          child: Text(l.ui('重置', 'Reset', 'リセット')),
        ),
        TextButton(onPressed: () => Navigator.pop(c), child: Text(l.cancel)),
        FilledButton(onPressed: () => Navigator.pop(c, v), child: Text(l.save)),
      ],
    ),
  );
}
