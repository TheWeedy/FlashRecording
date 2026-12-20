import '../../theme/app_theme.dart';
import 'matrix_view.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'planner_motion.dart';
import '../../utils/app_localizations.dart';
import '../../utils/record_day.dart';
import 'package:flutter/material.dart';
import 'habit_symbol.dart';
import 'planner_entry.dart';
import 'planner_form.dart';

class TaskReadingPage extends StatefulWidget {
  const TaskReadingPage(
    this.e, {
    super.key,
    required this.save,
    required this.edit,
    required this.menu,
    required this.tint,
    this.names = const [],
  });
  final PlanEntry e;
  final Future<bool> Function(PlanEntry) save;
  final ValueChanged<PlanEntry> edit;
  final Widget menu;
  final Color tint;
  final List<String> names;
  @override
  State<TaskReadingPage> createState() => _TaskReadingState();
}

class _TaskReadingState extends State<TaskReadingPage> {
  PlanEntry get e => widget.e;
  late final title = TextEditingController(text: e.title);
  late final memo = TextEditingController(text: e.data['memo']);
  bool dirty = false, saving = false;
  bool? _mark;
  Future<void> _complete(bool checked, DateTime today) async {
    if (saving || _mark != null || dirty && title.text.trim().isEmpty) {
      if (!saving && _mark == null) await save(e.copy());
      return;
    }
    final next = e.copy()..markTask(checked, today);
    setState(() => _mark = checked);
    final stroke = Future<void>.delayed(planMotion(context, strikeMs + 50));
    try {
      await save(next);
      await stroke;
    } finally {
      if (mounted) setState(() => _mark = null);
    }
  }

  @override
  void didUpdateWidget(TaskReadingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!dirty && !saving) {
      if (title.text != e.title) title.text = e.title;
      if (memo.text != e.data['memo']) memo.text = e.data['memo'];
    }
  }

  @override
  void dispose() {
    title.dispose();
    memo.dispose();
    super.dispose();
  }

  void changed(String _) {
    final next = title.text != e.title || memo.text != e.data['memo'];
    if (next != dirty) setState(() => dirty = next);
  }

  Future<void> save(PlanEntry next, {bool leave = false}) async {
    if (saving) return;
    if (dirty) {
      if (title.text.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui('请输入任务标题', 'Enter a task title', 'タスク名を入力してください'),
            ),
          ),
        );
        return;
      }
      if (title.text != e.title) next.data['title'] = title.text.trim();
      if (memo.text != e.data['memo']) next.data['memo'] = memo.text;
    }
    setState(() => saving = true);
    final ok = await widget.save(next);
    if (!mounted) return;
    setState(() {
      saving = false;
      if (ok) {
        dirty = false;
        if (title.text != next.title) title.text = next.title;
      }
    });
    if (ok && leave) Navigator.of(context).pop();
  }

  InputDecoration _inline(String hint) => InputDecoration(
    hintText: hint,
    isCollapsed: true,
    filled: false,
    contentPadding: EdgeInsets.zero,
    border: InputBorder.none,
    enabledBorder: InputBorder.none,
    focusedBorder: InputBorder.none,
    disabledBorder: InputBorder.none,
  );

  @override
  Widget build(BuildContext c) {
    RecordDay.watch(c);
    final d = e.data,
        done = _mark ?? d['done'] as bool,
        due = DateTime.tryParse(d['due']),
        now = RecordDay.today;
    final lateDays = due == null
        ? 0
        : DateTime.utc(
            now.year,
            now.month,
            now.day,
          ).difference(DateTime.utc(due.year, due.month, due.day)).inDays;
    return PopScope<void>(
      canPop: !dirty && !saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !saving) save(e.copy(), leave: true);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.names.isEmpty
                ? c.l10n.planQuadrant(d['q'])
                : widget.names[d['q']],
          ),
          actions: [
            if (dirty) ...[
              IconButton(
                tooltip: c.l10n.ui('撤销修改', 'Discard changes', '変更を破棄'),
                onPressed: saving
                    ? null
                    : () => setState(() {
                        title.text = e.title;
                        memo.text = e.data['memo'];
                        dirty = false;
                      }),
                icon: const Icon(Icons.undo),
              ),
              IconButton(
                tooltip: c.l10n.ui(
                  c.l10n.ui('保存任务', 'Save task', 'タスクを保存'),
                  'Save task',
                  'タスクを保存',
                ),
                onPressed: saving ? null : () => save(e.copy()),
                icon: const Icon(Icons.check),
              ),
            ] else ...[
              IconButton(
                tooltip: c.l10n.ui('任务设置', 'Task settings', 'タスク設定'),
                onPressed: () => widget.edit(e),
                icon: const Icon(Icons.tune),
              ),

              PopupMenuButton<int>(
                tooltip: c.l10n.ui('移动到象限', 'Move to quadrant', '象限を移動'),
                icon: Icon(Icons.flag, color: widget.tint),
                itemBuilder: (_) => [
                  for (var i = 0; i < 4; i++)
                    CheckedPopupMenuItem(
                      value: i,
                      checked: i == d['q'],
                      child: Text(
                        widget.names.isEmpty
                            ? c.l10n.planQuadrant(i)
                            : widget.names[i],
                      ),
                    ),
                ],
                onSelected: (q) => save(e.copy()..data['q'] = q),
              ),
              widget.menu,
            ],
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            Row(
              children: [
                Checkbox(
                  semanticLabel: c.l10n.ui('任务完成状态', 'Task status', '完了状態'),
                  value: done,
                  onChanged: (v) => _complete(v!, now),
                ),
                Expanded(
                  child: Text(
                    due == null
                        ? c.l10n.ui('无截止日期', 'No due date', '期限なし')
                        : '${MaterialLocalizations.of(c).formatShortDate(due)}${!done && lateDays > 0 ? c.l10n.ui(" · 延期 $lateDays 天", " · $lateDays d overdue", " · $lateDays日超過") : ""}',
                    style: TextStyle(
                      color: !done && lateDays > 0
                          ? Theme.of(c).colorScheme.error
                          : null,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: title,
              builder: (c, value, field) => TaskInk(
                value.text,
                done: done,
                style: Theme.of(c).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                child: field,
              ),
              child: TextField(
                controller: title,
                readOnly: saving,
                onChanged: changed,
                maxLines: null,
                textInputAction: TextInputAction.next,
                decoration: _inline(c.l10n.ui('任务标题', 'Task title', 'タスク名')),
                style: Theme.of(c).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: memo,
              readOnly: saving,
              onChanged: changed,
              minLines: 3,
              maxLines: null,
              decoration: _inline(
                c.l10n.ui('添加任务描述…', 'Add a description…', '説明を追加…'),
              ),
              style: Theme.of(c).textTheme.bodyLarge?.copyWith(height: 1.55),
            ),
            if (e.taskList.isNotEmpty || e.priority > 0)
              Wrap(
                spacing: 12,
                children: [
                  if (e.taskList.isNotEmpty)
                    Chip(
                      label: Text(e.taskList),
                      avatar: const Icon(Icons.list, size: 16),
                    ),
                  if (e.priority > 0)
                    Chip(
                      label: Text(priorityName(c.l10n, e.priority)),
                      avatar: const Icon(Icons.flag_outlined, size: 16),
                    ),
                ],
              ),
            if (d['tag'] != '')
              Padding(
                padding: const EdgeInsets.only(top: 20),
                child: Text('# ${d["tag"]}'),
              ),
            if (d['steps'].isNotEmpty) const Divider(height: 32),
            for (int i = 0; i < d['steps'].length; i++)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: TaskInk(
                  d['steps'][i]['text'],
                  done: d['steps'][i]['done'],
                ),
                value: d['steps'][i]['done'],
                onChanged: (v) {
                  final n = e.copy();
                  n.data['steps'][i]['done'] = v;
                  save(n);
                },
              ),
          ],
        ),
      ),
    );
  }
}

class QuickTask extends StatefulWidget {
  const QuickTask(
    this.entry, {
    super.key,
    this.names = const [],
    this.lists = const [],
  });
  final List<String> names, lists;
  final PlanEntry entry;
  @override
  State<QuickTask> createState() => _QuickTaskState();
}

class _QuickTaskState extends State<QuickTask> {
  final title = TextEditingController();
  String name(BuildContext c, int q) =>
      widget.names.isEmpty ? c.l10n.planQuadrant(q) : widget.names[q];
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  void save() {
    if (title.text.trim().isEmpty) return;
    widget.entry.data['title'] = title.text.trim();
    Navigator.pop(context, widget.entry);
  }

  @override
  Widget build(BuildContext c) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        16,
        18,
        MediaQuery.viewInsetsOf(c).bottom + 8,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              autofocus: true,
              controller: title,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => save(),
              decoration: InputDecoration(
                hintText: c.l10n.ui('准备做什么？', 'What needs doing?', '何をしますか？'),
                border: InputBorder.none,
              ),
            ),
            const SizedBox(height: 12),
            TaskFields(widget.entry, widget.lists),
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.event_outlined),
              title: Text(
                widget.entry.data['due'] == ''
                    ? fieldName(c.l10n, MatrixField.due)
                    : widget.entry.data['due'],
              ),
              trailing: widget.entry.data['due'] == ''
                  ? null
                  : IconButton(
                      tooltip: c.l10n.ui('清除日期', 'Clear date', '日付をクリア'),
                      onPressed: () =>
                          setState(() => widget.entry.data['due'] = ''),
                      icon: const Icon(Icons.clear),
                    ),
              onTap: () async {
                final picked = await showDatePicker(
                  context: c,
                  initialDate:
                      DateTime.tryParse(widget.entry.data['due']) ??
                      RecordDay.today,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100, 12, 31),
                );
                if (mounted && picked != null) {
                  setState(() => widget.entry.data['due'] = dateKey(picked));
                }
              },
            ),
            Row(
              children: [
                Expanded(
                  child: PopupMenuButton<int>(
                    tooltip: c.l10n.ui('选择象限', 'Choose quadrant', '象限を選択'),
                    onSelected: (q) =>
                        setState(() => widget.entry.data['q'] = q),
                    itemBuilder: (_) => [
                      for (var q = 0; q < 4; q++)
                        PopupMenuItem(value: q, child: Text(name(c, q))),
                    ],
                    child: Text('⚑  ${name(c, widget.entry.data["q"])}'),
                  ),
                ),
                IconButton(
                  tooltip: c.l10n.ui('更多任务选项', 'More options', 'その他の設定'),
                  icon: const Icon(Icons.more_horiz),
                  onPressed: () async {
                    widget.entry.data['title'] = title.text.trim();
                    final full = await Navigator.push<PlanEntry>(
                      c,
                      MaterialPageRoute(
                        builder: (_) => PlanForm(
                          widget.entry.copy(),
                          fullscreen: true,
                          names: widget.names,
                          lists: widget.lists,
                        ),
                      ),
                    );
                    if (c.mounted && full != null) Navigator.pop(c, full);
                  },
                ),
                IconButton(
                  tooltip: c.l10n.ui('保存任务', 'Save task', 'タスクを保存'),
                  icon: const Icon(Icons.check),
                  onPressed: save,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class HabitLanding extends StatelessWidget {
  const HabitLanding(
    this.e, {
    required this.tick,
    required this.records,
    required this.menu,
    super.key,
  });
  final PlanEntry e;
  final VoidCallback tick, records;
  final Widget menu;
  @override
  Widget build(BuildContext c) {
    RecordDay.watch(c);
    final now = RecordDay.today,
        done = e.complete(now),
        enabled = !e.archived && e.scheduled(now) && !done;
    final stats = e.summary(now, now);
    final dark = Theme.of(c).brightness == Brightness.dark;
    final fg = dark ? Colors.white : const Color(0xff253459),
        bg = dark ? const Color(0xff40486b) : const Color(0xffe6edff);
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(backgroundColor: bg, foregroundColor: fg, actions: [menu]),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (c, b) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: b.maxHeight),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 18,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      height: (b.maxHeight * .30).clamp(86, 256),
                      width: double.infinity,
                      child: FittedBox(
                        child: CustomPaint(
                          size: const Size(270, 185),
                          painter: _HabitArt(switch (e.data['icon']) {
                            '🌙' => _Scene.night,
                            '🌱' => _Scene.plant,
                            '🏃' => _Scene.summit,
                            '🎯' => _Scene.target,
                            '✍️' => _Scene.pencil,
                            '💧' => _Scene.lake,
                            _ => _Scene.desk,
                          }),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    HabitSymbol(e.data['icon'], badge: true),
                    const SizedBox(height: 10),
                    Text(
                      e.title,
                      textAlign: TextAlign.center,
                      style: Theme.of(c).textTheme.headlineMedium?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      (e.data['encouragement'] ?? '').toString().trim().isEmpty
                          ? c.l10n.ui(
                              '今天也为自己留一点时间。',
                              'Make some time for yourself today.',
                              '今日も自分の時間を大切に。',
                            )
                          : e.data['encouragement'],
                      textAlign: TextAlign.center,
                      style: TextStyle(color: fg),
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 18,
                      runSpacing: 10,
                      children: [
                        for (final pair in [
                          (
                            c.l10n.ui('本月达标', 'This month', '今月'),
                            '${stats.month}',
                          ),
                          (
                            c.l10n.ui('累计达标', 'All time', '累計'),
                            '${stats.total}',
                          ),
                          (
                            c.l10n.ui('月完成率', 'Monthly rate', '月達成率'),
                            '${stats.rate}%',
                          ),
                          (
                            c.l10n.ui('连续天数', 'Streak', '連続日数'),
                            '${e.streak(now)}',
                          ),
                        ])
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                pair.$2,
                                style: Theme.of(c).textTheme.titleLarge
                                    ?.copyWith(
                                      color: fg,
                                      fontWeight: FontWeight.bold,
                                    ),
                              ),
                              Text(
                                pair.$1,
                                style: Theme.of(
                                  c,
                                ).textTheme.labelMedium?.copyWith(color: fg),
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (e.archived)
                      Text(
                        c.l10n.ui('已归档', 'Archived', 'アーカイブ済み'),
                        style: TextStyle(color: fg),
                      )
                    else if (e.data['checkStyle'] == 'tap')
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          textStyle: AppTheme.operationText(
                            Theme.of(c).textTheme.labelLarge,
                          ),
                        ),
                        onPressed: enabled ? tick : null,
                        icon: Icon(done ? Icons.check_circle : Icons.add_task),
                        label: Text(
                          done
                              ? c.l10n.ui('今日已完成', 'Done today', '本日達成')
                              : enabled
                              ? '${c.l10n.ui("打卡", "Log", "記録")}  ${e.progress(now)}'
                              : c.l10n.ui(
                                  '今天不在计划内',
                                  'Not scheduled today',
                                  '今日は予定なし',
                                ),
                        ),
                      )
                    else
                      _SwipeCheck(
                        done: done,
                        action: enabled ? tick : null,
                        label: done
                            ? c.l10n.ui('今日已完成', 'Done today', '本日達成')
                            : !enabled
                            ? c.l10n.ui(
                                '今天不在计划内',
                                'Not scheduled today',
                                '今日は予定なし',
                              )
                            : '${c.l10n.ui('滑动打卡', 'Slide to log', 'スライドで記録')}  ${e.progress(now)}',
                      ),
                    if (e.step > 1 && enabled)
                      Text(
                        '+ ${e.nextCount(now) - e.count(now)} ${e.unit}',
                        style: TextStyle(color: fg),
                      ),
                    _HistoryPull(
                      open: records,
                      child: TextButton.icon(
                        key: const ValueKey('habit-history'),
                        style: TextButton.styleFrom(foregroundColor: fg),
                        onPressed: records,
                        icon: const Icon(
                          Icons.calendar_month_outlined,
                          size: 18,
                        ),
                        label: Text(
                          c.l10n.ui('查看打卡记录', 'Check-in history', '記録を見る'),
                          style: AppTheme.operationText(const TextStyle()),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Only claim drags starting in the history strip, not page scrolling.
class _HistoryPull extends StatefulWidget {
  const _HistoryPull({required this.open, required this.child});
  final VoidCallback open;
  final Widget child;

  @override
  State<_HistoryPull> createState() => _HistoryPullState();
}

class _HistoryPullState extends State<_HistoryPull> {
  double distance = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: (_) => distance = 0,
    onVerticalDragUpdate: (d) => distance -= d.delta.dy,
    onVerticalDragEnd: (_) {
      if (distance >= 44) widget.open();
    },
    child: SizedBox(width: double.infinity, child: widget.child),
  );
}

class _SwipeCheck extends StatefulWidget {
  const _SwipeCheck({
    required this.done,
    required this.action,
    required this.label,
  });
  final bool done;
  final VoidCallback? action;
  final String label;
  @override
  State<_SwipeCheck> createState() => _SwipeCheckState();
}

class _SwipeCheckState extends State<_SwipeCheck> {
  double pos = 0;
  @override
  Widget build(BuildContext c) => Semantics(
    button: true,
    label: widget.label,
    onTap: widget.action,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 246),
      child: LayoutBuilder(
        builder: (c, b) {
          final travel = b.maxWidth - 54;
          return GestureDetector(
            onTap: widget.action,
            onHorizontalDragUpdate: widget.action == null
                ? null
                : (d) => setState(
                    () => pos = (pos + d.delta.dx / travel).clamp(0, 1),
                  ),
            onHorizontalDragEnd: widget.action == null
                ? null
                : (_) {
                    final ok = pos >= .78;
                    setState(() => pos = 0);
                    if (ok) widget.action!();
                  },
            onHorizontalDragCancel: () => setState(() => pos = 0),
            child: Container(
              height: 54,
              decoration: BoxDecoration(
                color: widget.done
                    ? const Color(0xff236657)
                    : const Color(0xff343e61),
                borderRadius: BorderRadius.circular(32),
              ),
              child: Stack(
                children: [
                  Center(
                    child: Padding(
                      padding: widget.done
                          ? const EdgeInsets.only(right: 50)
                          : const EdgeInsets.only(left: 50),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          widget.label,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                  AnimatedPositioned(
                    duration: pos == 0 ? planMotion(c, 230) : Duration.zero,
                    curve: Curves.easeOutCubic,
                    left: 2 + travel * (widget.done ? 1 : pos),
                    top: 2,
                    child: const CircleAvatar(
                      radius: 25,
                      backgroundColor: Colors.white,
                      child: Icon(Icons.check, color: Color(0xff41496b)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

enum _Scene { desk, night, plant, summit, lake, target, pencil }

class _HabitArt extends CustomPainter {
  _HabitArt(this.scene);
  final _Scene scene;

  @override
  void paint(Canvas c, Size size) {
    final p = Paint()..isAntiAlias = true;
    void box(Rect r, double radius, int color) {
      p.color = Color(color);
      c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(radius)), p);
    }

    void disc(double x, double y, double radius, int color) =>
        c.drawCircle(Offset(x, y), radius, p..color = Color(color));
    void hill(double x, double y, double width, int color) {
      final path = Path()
        ..moveTo(x - width, 157)
        ..lineTo(x, y)
        ..lineTo(x + width, 157)
        ..close();
      c.drawPath(path, p..color = Color(color));
    }

    if (scene == _Scene.target) {
      for (var i = 0; i < 5; i++) {
        disc(126, 98, 76 - i * 15, i.isEven ? 0xffd35a53 : 0xffffefd8);
      }
      c.save();
      c.translate(126, 98);
      c.rotate(-.72);
      box(const Rect.fromLTWH(0, -3, 122, 6), 3, 0xff273956);
      for (final sign in [-1, 1]) {
        c.save();
        c.translate(88, 0);
        c.rotate(sign * .44);
        box(const Rect.fromLTWH(0, -3, 31, 7), 3, 0xff3b8b87);
        c.restore();
      }
      c.restore();
      return;
    }
    if (scene == _Scene.pencil) {
      box(const Rect.fromLTWH(61, 12, 125, 162), 12, 0xfffbf1d8);
      for (var i = 0; i < 6; i++) {
        box(Rect.fromLTWH(79, 38.0 + 20 * i, 84, 4), 2, 0xff85a2c0);
      }
      c.save();
      c.translate(133, 153);
      c.rotate(-.99);
      c.drawPath(
        Path()
          ..moveTo(0, 0)
          ..lineTo(28, -11)
          ..lineTo(28, 11)
          ..close(),
        p..color = const Color(0xff996e51),
      );
      box(const Rect.fromLTWH(26, -11, 119, 22), 3, 0xffedac42);
      box(const Rect.fromLTWH(135, -11, 18, 22), 5, 0xffcc6565);
      c.restore();
      return;
    }
    if (scene == _Scene.plant) {
      disc(135, 89, 78, 0xffcde8e1);
      box(const Rect.fromLTWH(132, 54, 6, 75), 3, 0xff287965);
      for (final side in [-1, 1]) {
        c.save();
        c.translate(135, side < 0 ? 105 : 80);
        c.rotate(side * .83);
        c.drawOval(
          const Rect.fromLTWH(-16, -63, 32, 66),
          p..color = Color(side < 0 ? 0xff31877c : 0xff71ad79),
        );
        c.restore();
      }
      box(const Rect.fromLTWH(103, 116, 64, 53), 13, 0xffca7054);
      box(const Rect.fromLTWH(94, 112, 82, 15), 7, 0xfff1a379);
      return;
    }
    if (scene == _Scene.night) {
      disc(135, 90, 82, 0xff26365f);
      disc(133, 72, 38, 0xffffdc95);
      disc(150, 58, 35, 0xff26365f);
      for (final star in const [
        Offset(81, 78),
        Offset(105, 35),
        Offset(184, 65),
        Offset(168, 103),
        Offset(144, 132),
      ]) {
        disc(star.dx, star.dy, 2.5, 0xffffedc3);
      }
      box(const Rect.fromLTWH(35, 114, 87, 13), 7, 0xffb7cbee);
      box(const Rect.fromLTWH(150, 136, 92, 12), 6, 0xff93afe1);
      return;
    }
    if (scene != _Scene.desk) {
      disc(169, 65, 43, 0xffffbc72);
      hill(165, 70, 83, 0xff759fcb);
      hill(99, 39, 79, 0xff35688a);
      c.drawPath(
        Path()
          ..moveTo(99, 39)
          ..lineTo(78, 71)
          ..lineTo(120, 71)
          ..close(),
        p..color = const Color(0xffe8f5ff),
      );
      if (scene == _Scene.lake) {
        box(const Rect.fromLTWH(18, 110, 234, 54), 12, 0xff4ab4c8);
        for (var i = 0; i < 3; i++) {
          box(
            Rect.fromLTWH(141 + i * 6, 118 + i * 14, 54 - i * 12, 4),
            2,
            0xffffe3ac,
          );
        }
      } else {
        hill(191, 99, 62, 0xff439789);
        box(const Rect.fromLTWH(97, 12, 4, 28), 2, 0xff385274);
        box(const Rect.fromLTWH(100, 12, 26, 14), 3, 0xffea725d);
      }
      return;
    }
    c.save();
    c.translate(123, 29);
    c.rotate(-.12);
    box(const Rect.fromLTWH(0, 0, 112, 143), 8, 0xff4674a4);
    box(const Rect.fromLTWH(7, 5, 105, 136), 7, 0xff6b96c4);
    box(const Rect.fromLTWH(17, 18, 83, 104), 3, 0xffc1d6e8);
    for (var i = 0; i < 7; i++) {
      box(Rect.fromLTWH(26, 33 + i * 11, i == 0 ? 47 : 62, 3), 2, 0xff749bbd);
    }
    c.restore();
    box(const Rect.fromLTWH(36, 112, 47, 49), 12, 0xffdce4ed);
    p
      ..color = const Color(0xffdce4ed)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5;
    c.drawOval(const Rect.fromLTWH(74, 119, 21, 25), p);
    p.style = PaintingStyle.fill;
    p.color = const Color(0xffa8967c);
    c.drawOval(const Rect.fromLTWH(39, 111, 41, 12), p);
  }

  @override
  bool shouldRepaint(_HabitArt oldDelegate) => scene != oldDelegate.scene;
}
