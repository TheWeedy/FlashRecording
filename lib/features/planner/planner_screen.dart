import 'planner_motion.dart';
import '../../utils/record_day.dart';
import '../../widgets/app_components.dart';
import '../../widgets/responsive_scaffold.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'planner_reminders.dart';
import 'entry_views.dart';
import 'widget_bridge.dart';
import 'habit_symbol.dart';
import '../../utils/cloud_sync_service.dart';
import 'dart:io';
import 'package:flutter/material.dart';

import 'planner_entry.dart';
import 'planner_form.dart';
import '../../utils/notification_service.dart';
import '../../theme/app_theme.dart';

class PlannerScreen extends StatefulWidget {
  const PlannerScreen({
    super.key,
    this.widgetAction,
    this.loadEntries = PlanStore.load,
  });
  final String? widgetAction;
  final Future<List<PlanEntry>> Function() loadEntries;
  @override
  State<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends State<PlannerScreen> {
  List<PlanEntry>? entries;
  Object? error;
  OverlayEntry? _feedback;
  void _clearFeedback() {
    _feedback?.remove();
    _feedback?.dispose();
    _feedback = null;
  }

  bool busy = false;
  bool launched = false;
  int weekOffset = 0;
  bool showCompleted = false;
  static const visibilityKey = 'planner_matrix_show_completed';
  Future<void> restoreVisibility() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => showCompleted = prefs.getBool(visibilityKey) ?? false);
    }
  }

  Future<void> toggleVisibility() async {
    final value = !showCompleted;
    setState(() => showCompleted = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(visibilityKey, value);
  }

  final collapsed = <String>{};
  @override
  void initState() {
    super.initState();
    restoreVisibility();
    CloudSyncService.instance.plannerRevision.addListener(load);
    load();
  }

  @override
  void dispose() {
    CloudSyncService.instance.plannerRevision.removeListener(load);
    _clearFeedback();
    matrixRevision.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    try {
      await CloudSyncService.instance.syncNow(force: true, throwOnError: true);
      await load();
    } catch (e) {
      message('同步失败：$e');
    }
  }

  int _loadRequest = 0;
  Future<void> load() async {
    final request = ++_loadRequest;
    try {
      final list = await widget.loadEntries();
      if (mounted && request == _loadRequest) {
        setState(() {
          entries = list;
          error = null;
        });
        matrixRevision.value++;
        if (widget.widgetAction != null && !launched) {
          launched = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
            final action = widget.widgetAction!;
            final id = int.tryParse(action.split(':').last);
            if (action == 'add') {
              quickAdd(0);
            } else if (action.startsWith('quad:') &&
                id != null &&
                id >= 0 &&
                id < 4) {
              openQuadrant(id);
            } else if (action.startsWith('task:')) {
              final task = entries
                  ?.where((e) => !e.habit && e.id == id)
                  .firstOrNull;
              if (task != null) {
                openEntry(task);
              } else {
                message('此任务已删除');
              }
            }
          });
        }
      }
    } catch (e) {
      if (mounted && request == _loadRequest) setState(() => error = e);
    }
  }

  void message(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
    }
  }

  Future<bool> persist(PlanEntry e, {bool remove = false}) async {
    if (busy) return false;
    busy = true;
    try {
      if (remove) {
        await PlanStore.remove(e.id!);
      } else {
        await PlanStore.save(e);
      }
      CloudSyncService.instance.scheduleSync();
      CloudSyncService.instance.plannerRevision.value++;
      if (!e.habit) await MatrixWidgetBridge.refresh();

      if (Platform.isAndroid) {
        try {
          final exact = await PlanReminders.update(e.id!, remove ? null : e);
          if (exact == false) message('提醒已设置；系统未允许精确闹钟，送达时间可能延后。');
        } catch (err) {
          message('记录已保存，但系统提醒未更新：$err');
        }
      }
      return true;
    } catch (err) {
      message('保存失败：$err');
      return false;
    } finally {
      busy = false;
    }
  }

  Future<void> edit(PlanEntry e) async {
    final next = e.id != null || !e.habit
        ? await Navigator.push<PlanEntry>(
            context,
            MaterialPageRoute(
              builder: (_) => PlanForm(e.copy(), fullscreen: true),
            ),
          )
        : await showDialog<PlanEntry>(
            context: context,
            builder: (_) => PlanForm(e.copy()),
          );
    if (next != null && mounted) await persist(next);
  }

  Future<void> quickAdd(int q) async {
    final n = await showModalBottomSheet<PlanEntry>(
      context: context,
      isScrollControlled: true,
      builder: (_) => QuickTask(PlanEntry.fresh(false, q, RecordDay.today)),
    );
    if (n != null && mounted) await persist(n);
  }

  Future<void> openEntry(PlanEntry source) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (ctx) => ListenableBuilder(
          listenable: matrixRevision,
          builder: (_, _) {
            final e = entries
                ?.where((item) => item.id == source.id)
                .firstOrNull;
            if (e == null) {
              return Scaffold(
                appBar: AppBar(),
                body: const Center(child: Text('此计划已删除')),
              );
            }
            if (e.habit) {
              return HabitLanding(
                e,
                tick: () => tick(e, RecordDay.today),
                records: () => details(e),
                menu: menu(e),
              );
            }
            return TaskReadingPage(
              e,
              save: persist,
              edit: edit,
              menu: menu(e),
              tint: accent(e.data['q']),
            );
          },
        ),
      ),
    );
  }

  Future<void> remove(PlanEntry e) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => MiuixPrompt(
        title: Text('删除「${e.title}」？'),
        content: Text(e.habit ? '打卡记录也会一起删除。' : '任务和子任务将一起删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text(
              '取消',
              style: TextStyle(
                fontFamily: 'Roboto',
                fontFamilyFallback: ['NotoSerifSC'],
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text(
              '删除',
              style: TextStyle(
                fontFamily: 'Roboto',
                fontFamilyFallback: ['NotoSerifSC'],
              ),
            ),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await persist(e, remove: true);
  }

  static const faces = ['😢', '🙁', '😐', '🙂', '😄'];
  Future<(String, int?)?> journal(
    PlanEntry e,
    DateTime day,
    String initial,
    int? mood,
  ) async {
    var value = initial;
    return showDialog<(String, int?)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(e.title, textAlign: TextAlign.center),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(dateKey(day)),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 3,
                  children: [
                    for (var i = 0; i < faces.length; i++)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(faces[i]),
                        selected: mood == i,
                        onSelected: (on) => update(() => mood = on ? i : null),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: initial,
                  maxLines: 3,
                  decoration: const InputDecoration(hintText: '记录一下心得吧'),
                  onChanged: (v) => value = v,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, (value, mood)),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> tick(PlanEntry e, DateTime d) async {
    if (busy ||
        !e.scheduled(d) ||
        dateKey(d).compareTo(dateKey(RecordDay.today)) > 0) {
      return;
    }
    final n = e.copy(), key = dateKey(d), goal = e.data['goal'] as int;
    final count = e.count(d) >= goal ? 0 : e.count(d) + 1;
    var note = e.logs[key]?['note'] ?? '';
    int? mood = e.logs[key]?['mood'];
    if (count == goal && e.data['askLog']) {
      final result = await journal(e, d, note, mood);
      if (result == null || !mounted) return;
      note = result.$1;
      mood = result.$2;
    }
    if (count == 0) {
      n.logs.remove(key);
    } else {
      n.logs[key] = {'count': count, 'note': note, 'mood': ?mood};
    }
    if (await persist(n) && mounted && count > 0) {
      final overlay = Overlay.of(context, rootOverlay: true);
      final feedback = OverlayEntry(
        builder: (c) => Positioned(
          bottom: MediaQuery.paddingOf(c).bottom + 22,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1150),
              builder: (c, value, child) {
                final opacity = (value < .75 ? value * 5 : (1 - value) * 4)
                    .clamp(0.0, 1.0);
                return Opacity(
                  opacity: opacity,
                  child: Transform.translate(
                    offset: Offset(0, 32 * (1 - opacity)),
                    child: child,
                  ),
                );
              },
              child: Center(
                child: Material(
                  color: const Color(0xff242424),
                  borderRadius: BorderRadius.circular(22),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: ListTile(
                      leading: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: const Duration(milliseconds: 400),
                        curve: Curves.easeOutBack,
                        builder: (_, v, child) =>
                            Transform.scale(scale: v, child: child),
                        child: const Icon(
                          Icons.check_circle_rounded,
                          color: Color(0xff87e1ae),
                          size: 34,
                        ),
                      ),
                      title: Text(
                        e.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        count == goal ? '已完成打卡' : '已打卡 · $count / $goal',
                        style: const TextStyle(color: Color(0xff97b4ff)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      _clearFeedback();
      _feedback = feedback;
      overlay.insert(feedback);
      Future<void>.delayed(const Duration(milliseconds: 1160), () {
        if (_feedback == feedback) _clearFeedback();
      });
    }
  }

  Future<void> details(PlanEntry source) async {
    DateTime month = DateTime(RecordDay.today.year, RecordDay.today.month);
    await showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, rebuild) {
          RecordDay.watch(c);
          final e = entries!.where((x) => x.id == source.id).firstOrNull;
          if (e == null) {
            return MiuixPrompt(
              title: const Text('此习惯已删除'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text(
                    '关闭',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontFamilyFallback: ['NotoSerifSC'],
                    ),
                  ),
                ),
              ],
            );
          }
          final now = RecordDay.today,
              days = DateTime(month.year, month.month + 1, 0).day;
          final dates = [
            for (var i = 1; i <= days; i++)
              DateTime(month.year, month.month, i),
          ];
          final planned = dates
              .where((d) => e.scheduled(d) && !d.isAfter(now))
              .length;
          final done = dates
              .where((d) => e.scheduled(d) && e.complete(d))
              .length;
          final logs =
              e.logs.entries
                  .where(
                    (r) =>
                        r.key.toString().startsWith(
                          dateKey(month).substring(0, 7),
                        ) &&
                        ((r.value['note'] as String).isNotEmpty ||
                            r.value['mood'] != null),
                  )
                  .toList()
                ..sort((a, b) => b.key.compareTo(a.key));
          return MiuixPrompt(
            title: Row(
              children: [
                HabitSymbol(e.data['icon'], badge: true),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    e.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 430,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '本月 $done 天   ·   完成率 ${planned == 0 ? 0 : (done * 100 / planned).round()}%\n累计 ${e.logs.values.where((r) => r["count"] >= e.data["goal"]).length} 天   ·   连续 ${e.streak(now)} 天',
                      textAlign: TextAlign.center,
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          tooltip: '上月',
                          icon: const Icon(Icons.chevron_left),
                          onPressed: () => rebuild(
                            () => month = DateTime(month.year, month.month - 1),
                          ),
                        ),
                        Text('${month.year} 年 ${month.month} 月'),
                        IconButton(
                          tooltip: '下月',
                          icon: const Icon(Icons.chevron_right),
                          onPressed: () => rebuild(
                            () => month = DateTime(month.year, month.month + 1),
                          ),
                        ),
                      ],
                    ),
                    GridView.count(
                      crossAxisCount: 7,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        for (final s in '一二三四五六日'.split(''))
                          Center(child: Text(s)),
                        for (var i = 1; i < month.weekday; i++)
                          const SizedBox(),
                        for (final d in dates)
                          dayButton(e, d, () async {
                            await tick(e, d);
                            if (c.mounted) rebuild(() {});
                          }),
                      ],
                    ),
                    for (final r in logs)
                      ListTile(
                        title: Text(
                          [
                            if (r.value['mood'] != null) faces[r.value['mood']],
                            r.value['note'],
                          ].join(' ').trim(),
                        ),
                        subtitle: Text(r.key),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text(
                  '关闭',
                  style: TextStyle(
                    fontFamily: 'Roboto',
                    fontFamilyFallback: ['NotoSerifSC'],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget dayButton(PlanEntry e, DateTime d, VoidCallback tap) {
    final enabled = e.scheduled(d) && !d.isAfter(RecordDay.today),
        done = e.complete(d);
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: '${dateKey(d)}  ${e.count(d)}/${e.data["goal"]}',
      child: InkWell(
        onTap: enabled ? tap : null,
        borderRadius: BorderRadius.circular(40),
        child: Center(
          child: CircleAvatar(
            radius: 15,
            backgroundColor: done
                ? colors.primary
                : enabled
                ? colors.secondaryContainer
                : Colors.transparent,
            foregroundColor: done
                ? colors.onPrimary
                : enabled
                ? colors.onSecondaryContainer
                : Theme.of(context).disabledColor,
            child: AnimatedSwitcher(
              duration: planMotion(context, 220),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: done
                  ? const Icon(Icons.check, size: 17)
                  : Text(
                      '${d.day}',
                      key: ValueKey(d),
                      style: const TextStyle(fontSize: 12),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget menu(PlanEntry e) => PopupMenuButton<String>(
    tooltip: '更多操作',
    onSelected: (v) {
      if (v == '编辑') {
        edit(e);
      } else if (v == '删除') {
        remove(e);
      } else if (v == '查看记录') {
        details(e);
      } else {
        final n = e.copy()..id = null;
        n.data['title'] = '${e.title}（副本）';
        n.data['reminder'] = -1;
        edit(n);
      }
    },
    itemBuilder: (_) => [
      for (final s in ['编辑', if (e.habit) '查看记录', if (!e.habit) '创建副本', '删除'])
        PopupMenuItem(value: s, child: Text(s)),
    ],
  );
  Widget habitCard(PlanEntry e, List<DateTime> week) => card(
    Column(
      children: [
        ListTile(
          leading: HabitSymbol(e.data['icon'], badge: true),
          contentPadding: EdgeInsets.zero,
          title: Text(e.title),
          subtitle: Text(
            '今日 ${e.count(RecordDay.today)}/${e.data["goal"]}   ·   连续 ${e.streak(RecordDay.today)} 天',
          ),
          onTap: () => openEntry(e),
          trailing: menu(e),
        ),
        Row(
          children: [
            for (final d in week)
              Expanded(
                child: SizedBox(
                  child: Column(
                    children: [
                      Text(
                        '周${"一二三四五六日"[d.weekday - 1]}',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      SizedBox(
                        height: 40,
                        child: dayButton(e, d, () => tick(e, d)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );
  Widget card(Widget child) => AppPanel(
    child: Material(type: MaterialType.transparency, child: child),
  );
  Color accent(int q) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return (dark
        ? const [
            Color(0xffffa49a),
            Color(0xffefbf74),
            Color(0xffaabaff),
            Color(0xff80cbbb),
          ]
        : const [
            Color(0xffa43d36),
            Color(0xff855606),
            Color(0xff415cbc),
            Color(0xff247366),
          ])[q];
  }

  Widget marker(int q) => Container(
    width: 27,
    height: 27,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: accent(q).withValues(alpha: .12),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      ['I', 'II', 'III', 'IV'][q],
      style: TextStyle(
        color: accent(q),
        fontSize: 13,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
  // Retain the old sort position during the stroke, even if the DB reloads
  // immediately. Persistence is never delayed by the animation.
  final _pending = <int, PlanEntry>{};
  final _exiting = <int>{};
  bool _checked(PlanEntry e) =>
      _pending.containsKey(e.id) ? !e.data['done'] : e.data['done'];

  void _updateRows(VoidCallback change) {
    setState(change);
    matrixRevision.value++;
  }

  Future<void> _toggleTask(PlanEntry e) async {
    final id = e.id!;
    if (busy || _pending.containsKey(id)) return;
    final next = e.copy()..markTask(!e.data['done'], RecordDay.today);
    final stroke = planMotion(context, strikeMs + 50);
    final exit = planMotion(context, exitMs + 20);
    _updateRows(() => _pending[id] = e);
    try {
      final minimum = Future<void>.delayed(stroke);
      if (!await persist(next)) return;
      await minimum;
      if (!mounted) return;
      if (next.data['done'] == true &&
          !showCompleted &&
          exit != Duration.zero) {
        _updateRows(() => _exiting.add(id));
        await Future<void>.delayed(exit);
      }
    } finally {
      if (mounted) {
        _updateRows(() {
          _pending.remove(id);
          _exiting.remove(id);
        });
      }
    }
  }

  Widget _row(PlanEntry e, Widget child) => TaskExit(
    key: ValueKey(e.id),
    pending: _pending.containsKey(e.id),
    exiting: _exiting.contains(e.id),
    child: child,
  );

  List<PlanEntry> visibleTasks(int q) {
    final list =
        entries!
            .map((e) => _pending[e.id] ?? e)
            .where(
              (e) =>
                  !e.habit &&
                  e.data['q'] == q &&
                  (showCompleted || e.data['done'] != true),
            )
            .toList()
          ..sort(compareMatrixTasks);
    return list;
  }

  Widget compactQuadrant(int q) {
    final tasks = visibleTasks(q);
    return SizedBox(
      key: ValueKey('quadrant-$q'),
      height: (MediaQuery.sizeOf(context).height * .32)
          .clamp(216, 330)
          .toDouble(),
      child: AppPanel(
        padding: const EdgeInsets.all(8),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => openQuadrant(q),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            children: [
                              marker(q),
                              const SizedBox(width: 6),
                              Text(
                                quadrants[q],
                                style: TextStyle(
                                  color: accent(q),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(width: 6),
                              PlanMetric(
                                '${tasks.length}',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '添加${quadrants[q]}任务',
                    onPressed: () => quickAdd(q),
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 40,
                    ),
                    padding: EdgeInsets.zero,
                    color: accent(q),
                    iconSize: 18,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              Divider(height: 8, color: accent(q).withValues(alpha: .18)),
              Expanded(
                child: tasks.isEmpty
                    ? Center(
                        child: Text(
                          '暂无任务',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      )
                    : ListView.builder(
                        primary: false,
                        padding: EdgeInsets.zero,
                        itemCount: tasks.length,
                        itemBuilder: (c, i) {
                          final e = tasks[i],
                              done = _checked(e),
                              due = e.data['due'] as String;
                          return _row(
                            e,
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 30,
                                  height: 42,
                                  child: Checkbox(
                                    semanticLabel: e.title,
                                    value: done,
                                    side: BorderSide(color: accent(q)),
                                    onChanged: (_) => _toggleTask(e),
                                  ),
                                ),
                                Expanded(
                                  child: InkWell(
                                    onTap: () => openEntry(e),
                                    onLongPress: () => openQuadrant(q),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          TaskInk(
                                            e.title,
                                            done: done,
                                            maxLines: 2,
                                            style: Theme.of(c)
                                                .textTheme
                                                .bodyMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                          if (due.isNotEmpty)
                                            Text(
                                              due,
                                              style: Theme.of(c)
                                                  .textTheme
                                                  .labelSmall
                                                  ?.copyWith(
                                                    color:
                                                        due.compareTo(
                                                              dateKey(
                                                                RecordDay.today,
                                                              ),
                                                            ) <
                                                            0
                                                        ? accent(0)
                                                        : AppTheme.resolve(
                                                            c,
                                                            AppTheme.primary,
                                                          ),
                                                  ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> openQuadrant(int q) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: Text(quadrants[q])),
          body: ListenableBuilder(
            listenable: matrixRevision,
            builder: (context, _) {
              RecordDay.watch(context);
              return ListView(
                padding: const EdgeInsets.all(12),
                children: [quadrant(q)],
              );
            },
          ),
        ),
      ),
    );
  }

  final matrixRevision = ValueNotifier<int>(0);
  Widget quadrant(int q) {
    final list = visibleTasks(q);
    return card(
      ConstrainedBox(
        key: ValueKey('quadrant-$q'),
        constraints: const BoxConstraints(minHeight: 164),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                marker(q),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    quadrants[q],
                    style: TextStyle(
                      color: accent(q),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                PlanMetric(
                  '${list.length}',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                QuietIconButton(
                  tooltip: '添加${quadrants[q]}任务',
                  onPressed: () => quickAdd(q),
                  icon: Icons.add,
                ),
              ],
            ),
            if (list.isEmpty)
              SizedBox(
                height: 116,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.inbox_outlined,
                        color: AppTheme.resolve(context, AppTheme.faint),
                        size: 25,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '暂无任务',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            for (int p = 0; p < periods.length; p++)
              if (list.any((e) => e.period(RecordDay.today) == p))
                Builder(
                  key: ValueKey('$q:$p'),
                  builder: (_) {
                    final key = '$q:$p',
                        items = list.where(
                          (e) => e.period(RecordDay.today) == p,
                        );
                    return AnimatedSize(
                      key: ValueKey(key),
                      alignment: Alignment.topCenter,
                      duration: planMotion(context, 220),
                      curve: Curves.easeOutCubic,
                      child: Column(
                        children: [
                          InkWell(
                            onTap: () {
                              setState(
                                () => collapsed.contains(key)
                                    ? collapsed.remove(key)
                                    : collapsed.add(key),
                              );
                              matrixRevision.value++;
                            },
                            child: Row(
                              children: [
                                AnimatedRotation(
                                  turns: collapsed.contains(key) ? -.25 : 0,
                                  duration: planMotion(context, 210),
                                  child: const Icon(Icons.arrow_drop_down),
                                ),
                                PlanMetric('${periods[p]}  ${items.length}'),
                              ],
                            ),
                          ),
                          if (!collapsed.contains(key))
                            for (final e in items)
                              _row(
                                e,
                                Column(
                                  children: [
                                    Row(
                                      children: [
                                        Checkbox(
                                          value: _checked(e),
                                          onChanged: (_) => _toggleTask(e),
                                        ),
                                        Expanded(
                                          child: InkWell(
                                            onTap: () => openEntry(e),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                TaskInk(
                                                  '${e.data["pin"] ? "↑ " : ""}${e.title}',
                                                  done: _checked(e),
                                                ),
                                                if (e.data['tag'] != '' ||
                                                    e.data['due'] != '')
                                                  Text(
                                                    [
                                                      if (e.data['tag'] != '')
                                                        '#${e.data["tag"]}',
                                                      if (e.data['due'] != '')
                                                        e.data['due'],
                                                    ].join('  '),
                                                    style: Theme.of(
                                                      context,
                                                    ).textTheme.labelSmall,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        menu(e),
                                      ],
                                    ),
                                    for (
                                      int i = 0;
                                      i < e.data['steps'].length;
                                      i++
                                    )
                                      CheckboxListTile(
                                        dense: true,
                                        contentPadding: const EdgeInsets.only(
                                          left: 32,
                                        ),
                                        value: e.data['steps'][i]['done'],
                                        title: TaskInk(
                                          e.data['steps'][i]['text'],
                                          done: e.data['steps'][i]['done'],
                                        ),
                                        onChanged: (v) {
                                          final n = e.copy();
                                          n.data['steps'][i]['done'] = v;
                                          persist(n);
                                        },
                                      ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                    );
                  },
                ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    RecordDay.watch(context);
    if (error != null) {
      return Center(
        child: TextButton(onPressed: load, child: Text('读取失败，重试：$error')),
      );
    }
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final today = RecordDay.today,
        week = [
          for (var i = -6; i <= 0; i++) shiftDay(today, i + weekOffset * 7),
        ];
    final habits = entries!.where((e) => e.habit),
        groups = habits.map((e) => e.data['group'] as String).toSet();
    final scheduled = habits.where((h) => h.scheduled(today)).toList();
    final finished = scheduled.where((h) => h.complete(today)).length;
    return SafeArea(
      child: LayoutBuilder(
        builder: (c, box) => ListView(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 108),
          children: [
            if (widget.widgetAction == null) ...[
              SectionHeader(
                eyebrow: '',
                title: '习惯打卡',
                description: '',
                showContext: false,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    QuietIconButton(
                      tooltip: '同步计划',
                      icon: Icons.sync,
                      onPressed: refresh,
                    ),
                    const SizedBox(width: 8),
                    QuietIconButton(
                      tooltip: '添加习惯',
                      icon: Icons.add,
                      onPressed: () => edit(PlanEntry.fresh(true, 0, today)),
                    ),
                  ],
                ),
              ),
              if (scheduled.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Row(
                    children: [
                      PlanMetric(
                        '今日完成  $finished / ${scheduled.length}',
                        style: Theme.of(c).textTheme.labelLarge,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(
                            begin: 0,
                            end: finished / scheduled.length,
                          ),
                          duration: planMotion(c, 360),
                          curve: Curves.easeOutCubic,
                          builder: (_, progress, _) => LinearProgressIndicator(
                            value: progress,
                            minHeight: 7,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: '上一周',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () => setState(() => weekOffset--),
                  ),
                  Flexible(
                    child: PlanMetric(
                      '${dateKey(week.first)} — ${week.last.month}/${week.last.day}',
                      style: Theme.of(c).textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '下一周',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: weekOffset < 0
                        ? () => setState(() => weekOffset++)
                        : null,
                  ),
                ],
              ),
              if (habits.isEmpty)
                card(
                  const ListTile(
                    leading: Icon(Icons.spa_outlined),
                    title: Text('从一个小习惯开始'),
                    subtitle: Text('添加后，点日期即可打卡。'),
                  ),
                ),
              for (final group in groups) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(group, style: Theme.of(c).textTheme.labelLarge),
                ),
                for (final e in habits.where((e) => e.data['group'] == group))
                  Padding(
                    key: ValueKey(e.id),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: habitCard(e, week),
                  ),
              ],
              const SizedBox(height: 18),
            ],
            SectionHeader(
              trailing: PopupMenuButton<bool>(
                tooltip: '四象限显示选项',
                icon: const Icon(Icons.more_vert),
                onSelected: (_) => toggleVisibility(),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(
                    value: true,
                    checked: showCompleted,
                    child: const Text('显示已完成'),
                  ),
                ],
              ),
              eyebrow: '',
              title: '四象限',
              description: '',
              showContext: false,
            ),
            const SizedBox(height: 12),
            if (box.maxWidth >= 640)
              for (var r = 0; r < 2; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: quadrant(2 * r)),
                      const SizedBox(width: 12),
                      Expanded(child: quadrant(2 * r + 1)),
                    ],
                  ),
                )
            else ...[
              for (var r = 0; r < 2; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      Expanded(child: compactQuadrant(2 * r)),
                      const SizedBox(width: 10),
                      Expanded(child: compactQuadrant(2 * r + 1)),
                    ],
                  ),
                ),

              const SizedBox(height: 12),
            ],
            if (Platform.isAndroid)
              ExpansionTile(
                title: const Text('澎湃 OS / MIUI 提醒设置'),
                children: [
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('请允许「计划提醒」通知。若锁屏后经常延迟，可在系统应用设置检查后台自启动和省电限制。'),
                  ),
                  TextButton(
                    onPressed:
                        NotificationService.instance.openNotificationSettings,
                    child: const Text('打开系统通知设置'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
