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
  });
  final PlanEntry e;
  final Future<bool> Function(PlanEntry) save;
  final ValueChanged<PlanEntry> edit;
  final Widget menu;
  final Color tint;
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
          title: Text(quadrants[d['q']]),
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
                tooltip: c.l10n.ui('保存任务', 'Save task', 'タスクを保存'),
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
                tooltip: '移动到象限',
                icon: Icon(Icons.flag, color: widget.tint),
                itemBuilder: (_) => [
                  for (var i = 0; i < 4; i++)
                    CheckedPopupMenuItem(
                      value: i,
                      checked: i == d['q'],
                      child: Text(quadrants[i]),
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
                  semanticLabel: '任务完成状态',
                  value: done,
                  onChanged: (v) => _complete(v!, now),
                ),
                Expanded(
                  child: Text(
                    due == null
                        ? '无截止日期'
                        : '${due.month}月${due.day}日${!done && lateDays > 0 ? " · 延期 $lateDays 天" : ""}',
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
  const QuickTask(this.entry, {super.key});
  final PlanEntry entry;
  @override
  State<QuickTask> createState() => _QuickTaskState();
}

class _QuickTaskState extends State<QuickTask> {
  final title = TextEditingController();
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
              decoration: const InputDecoration(
                hintText: '准备做什么？',
                border: InputBorder.none,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: PopupMenuButton<int>(
                    tooltip: '选择象限',
                    onSelected: (q) =>
                        setState(() => widget.entry.data['q'] = q),
                    itemBuilder: (_) => [
                      for (var q = 0; q < 4; q++)
                        PopupMenuItem(value: q, child: Text(quadrants[q])),
                    ],
                    child: Text('⚑  ${quadrants[widget.entry.data["q"]]}'),
                  ),
                ),
                IconButton(
                  tooltip: '更多任务选项',
                  icon: const Icon(Icons.more_horiz),
                  onPressed: () async {
                    widget.entry.data['title'] = title.text.trim();
                    final full = await Navigator.push<PlanEntry>(
                      c,
                      MaterialPageRoute(
                        builder: (_) =>
                            PlanForm(widget.entry.copy(), fullscreen: true),
                      ),
                    );
                    if (c.mounted && full != null) Navigator.pop(c, full);
                  },
                ),
                IconButton(
                  tooltip: '保存任务',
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
        enabled = e.scheduled(now) && !done;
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
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SizedBox(
                      height: (b.maxHeight * .38).clamp(120, 360),
                      width: double.infinity,
                      child: FittedBox(
                        child: CustomPaint(
                          size: const Size(270, 185),
                          painter: _DeskArt(),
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
                          ? '今天也为自己留一点时间。'
                          : e.data['encouragement'],
                      textAlign: TextAlign.center,
                      style: TextStyle(color: fg),
                    ),
                    const SizedBox(height: 24),
                    _SwipeCheck(
                      action: enabled ? tick : null,
                      label: done
                          ? '今日已完成'
                          : !enabled
                          ? '今天不在计划内'
                          : '滑动打卡  ${e.count(now)}/${e.data['goal']}',
                    ),
                    TextButton(
                      onPressed: records,
                      child: Text(
                        '查看打卡记录  ⌃',
                        style: TextStyle(
                          color: fg,
                          fontFamily: 'Roboto',
                          fontFamilyFallback: const ['NotoSerifSC'],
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

class _SwipeCheck extends StatefulWidget {
  const _SwipeCheck({required this.action, required this.label});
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
                color: const Color(0xff343e61),
                borderRadius: BorderRadius.circular(32),
              ),
              child: Stack(
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 38),
                      child: Text(
                        widget.label,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                  AnimatedPositioned(
                    duration: pos == 0 ? planMotion(c, 230) : Duration.zero,
                    curve: Curves.easeOutCubic,
                    left: 2 + travel * pos,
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

class _DeskArt extends CustomPainter {
  @override
  void paint(Canvas c, Size size) {
    final p = Paint()..isAntiAlias = true;
    void box(Rect r, double radius, int color) {
      p.color = Color(color);
      c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(radius)), p);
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
  bool shouldRepaint(_DeskArt oldDelegate) => false;
}
