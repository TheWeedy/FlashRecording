import 'matrix_view.dart';
import '../../utils/app_localizations.dart';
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

enum _BoardLayout {
  grid(Icons.grid_view_rounded),
  vertical(Icons.view_agenda_outlined),
  horizontal(Icons.view_column_outlined);

  const _BoardLayout(this.icon);
  final IconData icon;
  String label(AppLocalizations l) => switch (this) {
    grid => l.ui('四宫格 2×2', 'Grid 2×2', 'グリッド 2×2'),
    vertical => l.ui('竖排', 'Vertical', '縦並び'),
    horizontal => l.ui('横排', 'Horizontal', '横並び'),
  };
}

enum _PlanAction { edit, delete, history, duplicate, style, archive }

// Owned by the navigation shell: survives PageView disposal, not persisted to user settings.
class HabitDisclosure {
  DateTime? _day;
  bool? _manual;
  bool collapsed(DateTime day, int due, int done) =>
      (_day == day ? _manual : null) ?? (due > 0 && done == due);
  void toggle(DateTime day, int due, int done) {
    _manual = !collapsed(day, due, done);
    _day = day;
  }
}

class PlannerScreen extends StatefulWidget {
  const PlannerScreen({
    super.key,
    this.widgetAction,
    this.disclosure,
    this.loadEntries = PlanStore.load,
  });
  final String? widgetAction;
  final HabitDisclosure? disclosure;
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
  final _localDisclosure = HabitDisclosure();
  bool showCompleted = false;
  final views = List.generate(4, (_) => MatrixView());
  String viewKey(int q) => 'planner.matrix.view.$q';
  String quadrantName(int q, {bool compact = false}) => views[q].name.isEmpty
      ? context.l10n.planQuadrant(q, compact: compact)
      : views[q].name;
  List<String> get names => List.generate(4, (i) => quadrantName(i));
  List<String> get lists =>
      (entries ?? const <PlanEntry>[])
          .where((e) => !e.habit && e.taskList.isNotEmpty)
          .map((e) => e.taskList)
          .toSet()
          .toList()
        ..sort();
  static const _layoutKey = 'planner.matrix.layout';
  _BoardLayout _layout = _BoardLayout.grid;

  Future<void> _selectLayout(_BoardLayout layout) async {
    if (_layout == layout) return;
    setState(() => _layout = layout);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_layoutKey, layout.name);
  }

  static const visibilityKey = 'planner_matrix_show_completed';
  Future<void> restoreVisibility() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      _updateRows(() {
        final saved = prefs.getString(_layoutKey);
        _layout = _BoardLayout.values.firstWhere(
          (v) => v.name == saved,
          orElse: () => _BoardLayout.grid,
        );
        showCompleted = prefs.getBool(visibilityKey) ?? false;
        for (int i = 0; i < 4; i++) {
          views[i] = MatrixView.decode(prefs.getString(viewKey(i)));
        }
      });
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
                message(
                  context.l10n.ui('此任务已删除', 'Task deleted', '削除されたタスクです'),
                );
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
    final l10n = context.l10n;
    busy = true;
    final hadReminder = (e.baseline["reminder"] ?? -1) >= 0;
    try {
      if (remove) {
        await PlanStore.remove(e.id!);
      } else {
        await PlanStore.save(e);
      }
      CloudSyncService.instance.scheduleSync();
      CloudSyncService.instance.plannerRevision.value++;
      if (!e.habit) await MatrixWidgetBridge.refresh();

      if (Platform.isAndroid ||
          (Platform.isMacOS && (e.data['reminder'] >= 0 || hadReminder))) {
        try {
          final exact = await PlanReminders.update(e.id!, remove ? null : e);
          if (exact == false) {
            message(
              l10n.ui(
                '提醒已设置；系统未允许精确闹钟，送达时间可能延后。',
                'Reminder set. Exact alarms are disabled, so it may arrive late.',
                '設定しました。正確なアラームが無効のため通知が遅れる場合があります。',
              ),
            );
          }
        } catch (err) {
          message(
            l10n.ui(
              '记录已保存，但系统提醒未更新：$err',
              'Saved, but reminder update failed: $err',
              '保存しましたが通知の更新に失敗しました：$err',
            ),
          );
        }
      }
      return true;
    } catch (err) {
      message(l10n.ui('保存失败：$err', 'Save failed: $err', '保存に失敗しました：$err'));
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
              builder: (_) => PlanForm(
                e.copy(),
                fullscreen: true,
                names: names,
                lists: lists,
              ),
            ),
          )
        : await showDialog<PlanEntry>(
            context: context,
            builder: (_) => PlanForm(e.copy()),
          );
    if (next != null && mounted) await persist(next);
  }

  Future<void> quickAdd(int q, [BuildContext? anchor]) async {
    final rule = views[q], day = RecordDay.today;
    final entry = PlanEntry.fresh(false, q, day);
    entry.data.addAll({
      'list': rule.list,
      'priority': rule.priority < 0 ? 0 : rule.priority,
      'due': rule.defaultDue(day),
    });
    final content = QuickTask(entry, names: names, lists: lists);
    final box = anchor?.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero);
    final PlanEntry? n;
    if (origin == null || MediaQuery.sizeOf(context).width < 640) {
      n = await showModalBottomSheet<PlanEntry>(
        context: context,
        isScrollControlled: true,
        builder: (_) => content,
      );
    } else {
      n = await showDialog<PlanEntry>(
        context: context,
        barrierColor: Colors.black12,
        builder: (c) => SafeArea(
          child: LayoutBuilder(
            builder: (c, b) {
              const w = 390.0;
              final x = (origin.dx - w + 40).clamp(
                8.0,
                (b.maxWidth - w - 8).clamp(8.0, double.infinity),
              );
              final y = (origin.dy + 40).clamp(
                8.0,
                (b.maxHeight - 320).clamp(8.0, double.infinity),
              );
              return Stack(
                children: [
                  Positioned(
                    left: x,
                    top: y,
                    child: Material(
                      elevation: 10,
                      borderRadius: BorderRadius.circular(18),
                      clipBehavior: Clip.antiAlias,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: (b.maxWidth - 16).clamp(0, w),
                          maxHeight: (b.maxHeight - y - 8).clamp(
                            0,
                            double.infinity,
                          ),
                        ),
                        child: content,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    }
    if (n != null && mounted) {
      if (await persist(n) &&
          mounted &&
          !views[n.data['q']].matches(n, RecordDay.today)) {
        message(
          context.l10n.ui(
            '已保存，任务不符合当前筛选',
            'Saved outside current filter',
            '保存しました。現在の絞り込みの対象外です',
          ),
        );
      }
    }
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
                body: Center(
                  child: Text(
                    context.l10n.ui('此计划已删除', 'Entry deleted', '削除された項目です'),
                  ),
                ),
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
              names: names,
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
        title: Text(
          context.l10n.ui(
            '删除「${e.title}」？',
            'Delete “${e.title}”?',
            '「${e.title}」を削除しますか？',
          ),
        ),
        content: Text(
          e.habit
              ? context.l10n.ui(
                  '打卡记录也会一起删除。',
                  'Check-in history will also be deleted.',
                  '記録も削除されます。',
                )
              : context.l10n.ui(
                  '任务和子任务将一起删除。',
                  'Subtasks will also be deleted.',
                  'サブタスクも削除されます。',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(
              context.l10n.cancel,
              style: TextStyle(
                fontFamily: 'Roboto',
                fontFamilyFallback: ['NotoSerifSC'],
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              context.l10n.delete,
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
                  decoration: InputDecoration(
                    hintText: context.l10n.ui(
                      '记录一下心得吧',
                      'Add a reflection…',
                      '感想を記録…',
                    ),
                  ),
                  onChanged: (v) => value = v,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, (value, mood)),
              child: Text(context.l10n.save),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> tick(PlanEntry e, DateTime d) async {
    if (busy ||
        e.archived ||
        !e.scheduled(d) ||
        dateKey(d).compareTo(dateKey(RecordDay.today)) > 0) {
      return;
    }
    final n = e.copy(), key = dateKey(d), goal = e.target(d);
    final count = e.complete(d) ? 0 : e.nextCount(d);
    if (count == 0) {
      final undo = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          alignment: Alignment.center,
          title: Text(
            c.l10n.ui(
              '撤销这天的打卡？',
              'Undo this day’s check-in?',
              'この日の記録を取り消しますか？',
            ),
          ),
          content: Text(
            c.l10n.ui(
              '$key 的进度和日志也将删除。',
              'Progress and journal for $key will be deleted.',
              '$key の進捗と日記も削除されます。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(c.l10n.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(c.l10n.delete),
            ),
          ],
        ),
      );
      if (!mounted || undo != true) return;
    }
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
      n.logs[key] = {
        ...?e.logs[key] as Map?,
        'count': count,
        'note': note,
        'mood': ?mood,
        if (count == goal) 'target': goal,
        'unit': e.unit,
      };
      if (mood == null) n.logs[key].remove('mood');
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
                        count == goal
                            ? context.l10n.ui('已完成打卡', 'Goal reached', '目標達成')
                            : context.l10n.ui(
                                '已打卡 · $count / $goal',
                                'Logged · $count / $goal',
                                '記録済み · $count / $goal',
                              ),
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
      builder: (c) => ListenableBuilder(
        listenable: matrixRevision,
        builder: (c, _) => StatefulBuilder(
          builder: (c, rebuild) {
            RecordDay.watch(c);
            final e = entries!.where((x) => x.id == source.id).firstOrNull;
            if (e == null) {
              return MiuixPrompt(
                title: Text(
                  context.l10n.ui('此习惯已删除', 'Habit deleted', '削除された習慣です'),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(
                      context.l10n.close,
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
            final stats = e.summary(month, now);
            final done = stats.month, total = stats.total, rate = stats.rate;
            final logs =
                e.logs.entries
                    .where(
                      (r) =>
                          r.key.toString().startsWith(
                            dateKey(month).substring(0, 7),
                          ) &&
                          r.value['count'] > 0,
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
                        '${context.l10n.ui('本月 $done 天 · 完成率 $rate%', 'This month: $done days · $rate%', '今月 $done日 · 達成率 $rate%')}\n${context.l10n.ui('累计 $total 天', 'Total: $total days', '累計 $total日')} · ${context.l10n.planStreak(e.streak(now))}',
                        textAlign: TextAlign.center,
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            tooltip: context.l10n.ui(
                              '上月',
                              'Previous month',
                              '前月',
                            ),
                            icon: const Icon(Icons.chevron_left),
                            onPressed: () => rebuild(
                              () =>
                                  month = DateTime(month.year, month.month - 1),
                            ),
                          ),
                          Flexible(
                            child: Text(
                              MaterialLocalizations.of(
                                c,
                              ).formatMonthYear(month),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          IconButton(
                            tooltip: context.l10n.ui('下月', 'Next month', '翌月'),
                            icon: const Icon(Icons.chevron_right),
                            onPressed: () => rebuild(
                              () =>
                                  month = DateTime(month.year, month.month + 1),
                            ),
                          ),
                        ],
                      ),
                      GridView.count(
                        crossAxisCount: 7,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        children: [
                          for (var day = 1; day <= 7; day++)
                            Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(context.l10n.planWeekday(day)),
                              ),
                            ),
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
                              if (r.value['mood'] != null)
                                faces[r.value['mood']],
                              e.progress(DateTime.parse(r.key)),
                              r.value['note'] ?? '',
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
                  child: Text(
                    context.l10n.close,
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
      ),
    );
  }

  Widget dayButton(PlanEntry e, DateTime d, VoidCallback tap) {
    final enabled =
            !e.archived && e.scheduled(d) && !d.isAfter(RecordDay.today),
        done = e.complete(d);
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: '${dateKey(d)}  ${e.progress(d)}',
      child: InkWell(
        onTap: enabled ? tap : null,
        borderRadius: BorderRadius.circular(40),
        child: Center(
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircleAvatar(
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
              if (!done && e.count(d) > 0)
                SizedBox.square(
                  dimension: 29,
                  child: CircularProgressIndicator(
                    value: e.count(d) / e.target(d),
                    strokeWidth: 2,
                    color: colors.primary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> chooseStyle(PlanEntry e) async {
    final result = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        alignment: Alignment.center,
        title: Text(c.l10n.ui('打卡样式', 'Check-in style', '記録スタイル')),
        children: [
          for (final style in ['slide', 'tap'])
            ListTile(
              leading: Icon(
                style == 'slide' ? Icons.swipe_right : Icons.touch_app,
              ),
              title: Text(
                style == 'slide'
                    ? c.l10n.ui('滑动打卡', 'Slide to log', 'スライドで記録')
                    : c.l10n.ui('点击打卡', 'Tap to log', 'タップで記録'),
              ),
              selected: (e.data['checkStyle'] ?? 'slide') == style,
              onTap: () => Navigator.pop(c, style),
            ),
        ],
      ),
    );
    if (result != null && mounted) {
      await persist(e.copy()..data['checkStyle'] = result);
    }
  }

  Widget menu(PlanEntry e) => PopupMenuButton<_PlanAction>(
    padding: EdgeInsets.zero,
    tooltip: context.l10n.ui('更多操作', 'More actions', 'その他の操作'),
    onSelected: (v) {
      if (v == _PlanAction.edit) {
        edit(e);
      } else if (v == _PlanAction.delete) {
        remove(e);
      } else if (v == _PlanAction.archive) {
        persist(e.copy()..data['archived'] = !e.archived);
      } else if (v == _PlanAction.style) {
        chooseStyle(e);
      } else if (v == _PlanAction.history) {
        details(e);
      } else {
        final n = e.copy()..id = null;
        n.data['title'] = context.l10n.ui(
          '${e.title}（副本）',
          '${e.title} (copy)',
          '${e.title}（コピー）',
        );
        n.data['reminder'] = -1;
        edit(n);
      }
    },
    itemBuilder: (_) => [
      PopupMenuItem(
        value: _PlanAction.edit,
        child: Text(context.l10n.ui('编辑', 'Edit', '編集')),
      ),
      if (e.habit) ...[
        PopupMenuItem(
          value: _PlanAction.style,
          child: Text(context.l10n.ui('打卡样式', 'Check-in style', '記録スタイル')),
        ),
        PopupMenuItem(
          value: _PlanAction.archive,
          child: Text(
            e.archived
                ? context.l10n.ui('恢复习惯', 'Restore habit', '復元')
                : context.l10n.ui('归档', 'Archive', 'アーカイブ'),
          ),
        ),
      ],
      if (e.habit)
        PopupMenuItem(
          value: _PlanAction.history,
          child: Text(context.l10n.ui('查看记录', 'History', '記録を見る')),
        )
      else
        PopupMenuItem(
          value: _PlanAction.duplicate,
          child: Text(context.l10n.ui('创建副本', 'Duplicate', '複製')),
        ),
      PopupMenuItem(
        value: _PlanAction.delete,
        child: Text(context.l10n.delete),
      ),
    ],
  );
  Widget habitCard(PlanEntry e, List<DateTime> week) {
    final info = ListTile(
      minVerticalPadding: 6,
      minLeadingWidth: 30,
      horizontalTitleGap: 8,
      leading: SizedBox.square(
        dimension: 32,
        child: HabitSymbol(e.data['icon'], badge: true),
      ),
      contentPadding: EdgeInsets.zero,
      title: Text(
        e.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      subtitle: Text(
        '${context.l10n.ui("今日", "Today", "今日")} ${e.progress(RecordDay.today)} · ${context.l10n.planStreak(e.streak(RecordDay.today))}',
      ),
      onTap: () => openEntry(e),
      trailing: menu(e),
    );
    final dates = Row(
      children: [
        for (final d in week)
          Expanded(
            child: SizedBox(
              child: Column(
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.l10n.planWeekday(d.weekday),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                  SizedBox(
                    height: 46,
                    child: dayButton(e, d, () => tick(e, d)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    return card(
      LayoutBuilder(
        builder: (c, b) {
          if (b.maxWidth >= 690 && MediaQuery.textScalerOf(c).scale(14) <= 18) {
            return Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: 12),
                Expanded(child: dates),
              ],
            );
          }
          return Column(children: [info, const SizedBox(height: 8), dates]);
        },
      ),
      compact: true,
    );
  }

  Widget card(Widget child, {bool compact = false}) => AppPanel(
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 14 : 10,
      vertical: compact ? 10 : 6,
    ),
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

  Future<void> configure(int q, bool grouping) async {
    final result = await editMatrixView(
      context,
      views[q],
      context.l10n.planQuadrant(q),
      lists,
      grouping,
    );
    if (!mounted || result == null) return;
    _updateRows(() {
      views[q] = result;
      collapsed.removeWhere((s) => s.startsWith('$q:'));
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(viewKey(q), result.encode());
  }

  final matrixRevision = ValueNotifier<int>(0);
  Future<void> openQuadrant(int q) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (ctx) => ListenableBuilder(
        listenable: matrixRevision,
        builder: (c, _) {
          RecordDay.watch(c);
          return Scaffold(
            appBar: AppBar(title: Text(quadrantName(q))),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: quadrant(q, expanded: true),
              ),
            ),
          );
        },
      ),
    ),
  );

  Widget _layoutMenu() {
    final l = context.l10n;
    return PopupMenuButton<_BoardLayout>(
      key: const ValueKey('matrix-layout'),
      tooltip: l.ui('象限布局', 'Matrix layout', 'レイアウト'),
      icon: Icon(_layout.icon, color: Theme.of(context).colorScheme.primary),
      initialValue: _layout,
      onSelected: _selectLayout,
      itemBuilder: (_) => [
        for (final mode in _BoardLayout.values)
          PopupMenuItem(
            value: mode,
            key: ValueKey('layout-${mode.name}'),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(mode.icon, size: 21),
                const SizedBox(width: 12),
                Flexible(child: Text(mode.label(l))),
                const SizedBox(width: 12),
                if (_layout == mode) const Icon(Icons.check, size: 20),
              ],
            ),
          ),
      ],
    );
  }

  Widget board(BoxConstraints box) {
    final gap = box.maxWidth >= 640 ? 14.0 : 8.0;
    final counts = List.filled(4, 0);
    for (final e in entries!) {
      if (!e.habit && (showCompleted || !e.data['done'])) counts[e.data['q']]++;
    }
    final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
    final stacked = _layout == _BoardLayout.vertical;
    final strip = _layout == _BoardLayout.horizontal;
    final limit = strip
        ? (box.maxHeight - 124).clamp(268.0, 700.0)
        : (box.maxHeight * (stacked ? .67 : .52)).clamp(308.0, 510.0);
    double extent(int count) {
      final min = stacked ? 184.0 : 244.0;
      return (148 + count * 56 * scale).clamp(min, limit) +
          ((scale - 1).clamp(0.0, 1.0) * 84);
    }

    final height = extent(counts.reduce((a, b) => a > b ? a : b));
    if (strip) {
      return _MatrixStrip(
        height: height,
        gap: gap,
        children: [for (int i = 0; i < 4; i++) quadrant(i)],
      );
    }
    return Column(
      children: [
        if (stacked)
          for (int i = 0; i < 4; i++)
            Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: SizedBox(height: extent(counts[i]), child: quadrant(i)),
            )
        else
          for (final first in [0, 2])
            Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: SizedBox(
                height: height,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: quadrant(first)),
                    SizedBox(width: gap),
                    Expanded(child: quadrant(first + 1)),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget quadrant(int q, {bool expanded = false}) {
    final rule = views[q], today = RecordDay.today, l = context.l10n;
    final source = entries!
        .map((e) => _pending[e.id] ?? e)
        .where(
          (e) =>
              !e.habit &&
              e.data['q'] == q &&
              (showCompleted || !e.data['done']),
        )
        .toList();
    final matches = source.where((e) => rule.matches(e, today)).toList()
      ..sort(rule.compare);
    final groups = <String, List<PlanEntry>>{};
    for (final e in matches) {
      (groups[rule.groupKey(e, today)] ??= []).add(e);
    }
    final keys = groups.keys.toList()..sort();
    final rows = <Object>[];
    for (final key in keys) {
      if (rule.group != MatrixField.none) rows.add(key);
      if (!collapsed.contains('$q:$key')) rows.addAll(groups[key]!);
    }
    final name = quadrantName(q), tone = accent(q);
    var hover = false;
    return LayoutBuilder(
      key: ValueKey('quadrant-$q'),
      builder: (c, b) {
        final slim = b.maxWidth < 305;
        final wrapTitle =
            b.maxWidth < 196 &&
            b.maxWidth < MediaQuery.textScalerOf(c).scale(150);
        final dense =
            b.maxWidth < 196 ||
            (slim &&
                (rule.filtered || MediaQuery.textScalerOf(c).scale(13) > 14));
        return StatefulBuilder(
          builder: (c, refresh) {
            final controls = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Builder(
                  builder: (button) => IconButton(
                    tooltip: l.ui(
                      '添加$name任务',
                      'Add task: $name',
                      '$name にタスクを追加',
                    ),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    constraints: BoxConstraints.tightFor(width: 44, height: 44),
                    iconSize: 20,
                    color: tone,
                    onPressed: () => quickAdd(q, button),
                    icon: const Icon(Icons.add),
                  ),
                ),
                PopupMenuButton<bool>(
                  key: ValueKey('options-$q'),
                  padding: EdgeInsets.zero,
                  tooltip: l.ui(
                    '$name · 象限选项',
                    '$name · Options',
                    '$name · 設定',
                  ),
                  icon: Icon(
                    rule.filtered ? Icons.filter_alt : Icons.more_horiz,
                    size: 19,
                    color: tone,
                  ),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: EdgeInsets.zero,
                  ),
                  onSelected: (grouping) => configure(q, grouping),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: false,
                      child: Text(
                        l.ui('编辑象限规则', 'Edit quadrant rules', '象限のルール'),
                      ),
                    ),
                    PopupMenuItem(
                      value: true,
                      child: Text(l.ui('分组与排序', 'Group & sort', 'グループと並べ替え')),
                    ),
                  ],
                ),
              ],
            );
            final title = InkWell(
              onTap: expanded ? null : () => openQuadrant(q),
              child: Row(
                children: [
                  if (!slim)
                    marker(q)
                  else
                    Container(
                      width: 4,
                      height: 18,
                      decoration: BoxDecoration(
                        color: tone,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      quadrantName(q, compact: slim),
                      maxLines: wrapTitle ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tone,
                        fontWeight: FontWeight.w800,
                        fontSize: slim ? 15 : 16,
                      ),
                    ),
                  ),
                ],
              ),
            );
            final count = Text(
              rule.filtered
                  ? '${matches.length}/${source.length}'
                  : '${matches.length}',
              style: TextStyle(
                color: tone,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            );
            final header = Container(
              decoration: BoxDecoration(
                color: AppTheme.tint(c, tone, hover ? .17 : .09),
              ),
              padding: EdgeInsets.only(
                left: slim ? 7 : 10,
                right: dense ? 8 : 3,
              ),
              child: dense
                  ? Column(
                      children: [
                        SizedBox(
                          height: MediaQuery.textScalerOf(
                            c,
                          ).scale(wrapTitle ? 48 : 30).clamp(34.0, 100.0),
                          child: Row(
                            children: [
                              Expanded(child: title),
                              const SizedBox(width: 3),
                              count,
                            ],
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: controls,
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: title),
                        count,
                        SizedBox(width: slim ? 5 : 10),
                        AnimatedOpacity(
                          opacity: hover || slim || rule.filtered ? 1 : .65,
                          duration: planMotion(c, 120),
                          child: controls,
                        ),
                      ],
                    ),
            );
            return MouseRegion(
              onEnter: (_) => refresh(() => hover = true),
              onExit: (_) => refresh(() => hover = false),
              child: AppPanel(
                padding: EdgeInsets.zero,
                child: Material(
                  type: MaterialType.transparency,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppTheme.cardRadius(c)),
                    child: Column(
                      children: [
                        header,
                        Expanded(
                          child: rows.isEmpty
                              ? Center(
                                  child: Text(
                                    rule.filtered
                                        ? l.ui('无匹配任务', 'No matches', '該当なし')
                                        : l.ui('暂无任务', 'No tasks', 'タスクなし'),
                                    style: Theme.of(c).textTheme.bodySmall,
                                  ),
                                )
                              : _MatrixList(
                                  open: expanded ? null : () => openQuadrant(q),
                                  builder: (controller) => ListView.builder(
                                    controller: controller,
                                    primary: false,
                                    padding: EdgeInsets.fromLTRB(
                                      slim ? 4 : 8,
                                      4,
                                      12,
                                      18,
                                    ),
                                    itemCount: rows.length,
                                    itemBuilder: (c, i) {
                                      final row = rows[i];
                                      if (row is PlanEntry) {
                                        return _row(
                                          row,
                                          slim && !expanded
                                              ? smallTask(row, q)
                                              : wideTask(
                                                  row,
                                                  expanded: expanded,
                                                ),
                                        );
                                      }
                                      final key = '$q:$row',
                                          hidden = collapsed.contains(key);
                                      return InkWell(
                                        onTap: () => _updateRows(() {
                                          if (!collapsed.remove(key)) {
                                            collapsed.add(key);
                                          }
                                        }),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 4,
                                          ),
                                          child: Row(
                                            children: [
                                              AnimatedRotation(
                                                turns: hidden ? -.25 : 0,
                                                duration: planMotion(
                                                  context,
                                                  210,
                                                ),
                                                child: const Icon(
                                                  Icons.arrow_drop_down,
                                                  size: 18,
                                                ),
                                              ),
                                              Expanded(
                                                child: Text(
                                                  '${rule.label(l, row as String)}  ${groups[row]!.length}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(c)
                                                      .textTheme
                                                      .labelMedium
                                                      ?.copyWith(
                                                        color: AppTheme.resolve(
                                                          c,
                                                          AppTheme.muted,
                                                        ),
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget smallTask(PlanEntry e, int q) {
    final done = _checked(e), due = e.data['due'] as String;
    final info = [
      if (e.priority > 0) '⚑ ${priorityName(context.l10n, e.priority)}',
      if (due != '') due,
      if (e.taskList != '') e.taskList,
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 42,
          height: 44,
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
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TaskInk(
                    e.title,
                    done: done,
                    maxLines: 2,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyLarge?.copyWith(height: 1.4),
                  ),
                  if (info.isNotEmpty)
                    Text(
                      info,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontSize: 13,
                        height: 1.4,
                        color:
                            due.isNotEmpty &&
                                due.compareTo(dateKey(RecordDay.today)) < 0
                            ? accent(0)
                            : accent(q),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget wideTask(PlanEntry e, {required bool expanded}) => Column(
    children: [
      Row(
        children: [
          Checkbox(value: _checked(e), onChanged: (_) => _toggleTask(e)),
          Expanded(
            child: InkWell(
              onTap: () => openEntry(e),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TaskInk(
                    '${e.data["pin"] ? "↑ " : ""}${e.title}',
                    done: _checked(e),
                    maxLines: expanded ? null : 3,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyLarge?.copyWith(height: 1.4),
                  ),
                  if (e.taskList.isNotEmpty ||
                      e.priority > 0 ||
                      e.data['tag'] != '' ||
                      e.data['due'] != '')
                    Text(
                      [
                        if (e.priority > 0)
                          '⚑ ${priorityName(context.l10n, e.priority)}',
                        if (e.taskList.isNotEmpty) e.taskList,
                        if (e.data['tag'] != '') '#${e.data["tag"]}',
                        if (e.data['due'] != '') e.data['due'],
                      ].join('  '),
                      maxLines: expanded ? null : 2,
                      overflow: expanded ? null : TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                ],
              ),
            ),
          ),
          menu(e),
        ],
      ),
      for (int i = 0; i < e.data['steps'].length; i++)
        CheckboxListTile(
          dense: true,
          contentPadding: const EdgeInsets.only(left: 32),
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
  );

  @override
  Widget build(BuildContext context) {
    // This tab is kept alive even when the app language changes.
    Localizations.localeOf(context);
    RecordDay.watch(context);
    if (error != null) {
      return Center(
        child: TextButton(
          onPressed: load,
          child: Text(
            context.l10n.ui(
              '读取失败，重试：$error',
              'Load failed. Retry: $error',
              '読み込み失敗。再試行：$error',
            ),
          ),
        ),
      );
    }
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final today = RecordDay.today,
        week = [
          for (var i = -6; i <= 0; i++) shiftDay(today, i + weekOffset * 7),
        ];
    final habits = entries!.where((e) => e.habit && !e.archived).toList();
    final archive = entries!.where((e) => e.habit && e.archived).toList();
    final groups = <String, List<PlanEntry>>{};
    for (final habit in habits) {
      (groups[habit.data['group'] as String] ??= <PlanEntry>[]).add(habit);
    }
    final scheduled = habits.where((h) => h.scheduled(today)).toList();
    final finished = scheduled.where((h) => h.complete(today)).length;
    final disclosure = widget.disclosure ?? _localDisclosure;
    final habitsCollapsed = disclosure.collapsed(
      today,
      scheduled.length,
      finished,
    );
    return SafeArea(
      child: LayoutBuilder(
        builder: (c, box) => ListView(
          padding: EdgeInsets.fromLTRB(
            box.maxWidth >= 640 ? 24 : 16,
            16,
            box.maxWidth >= 640 ? 24 : 16,
            48,
          ),
          children: [
            if (widget.widgetAction == null) ...[
              SectionHeader(
                compact: true,
                eyebrow: '',
                title: context.l10n.ui('习惯打卡', 'Habits', '習慣'),
                description: '',
                showContext: false,
                trailing: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: QuietIconButton(
                    tooltip: context.l10n.ui('添加习惯', 'Add habit', '習慣を追加'),
                    icon: Icons.add,
                    onPressed: () => edit(PlanEntry.fresh(true, 0, today)),
                  ),
                ),
              ),
              if (habits.isNotEmpty || archive.isNotEmpty)
                InkWell(
                  key: const ValueKey("habit-disclosure"),
                  onTap: () => setState(
                    () => disclosure.toggle(today, scheduled.length, finished),
                  ),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: AppTheme.resolve(c, AppTheme.primarySoft),
                      borderRadius: BorderRadius.circular(
                        AppTheme.cardRadius(c),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.ui(
                              '今日完成  $finished / ${scheduled.length}',
                              'Today  $finished / ${scheduled.length}',
                              '今日の達成  $finished / ${scheduled.length}',
                            ),
                            style: Theme.of(c).textTheme.labelLarge,
                          ),
                        ),
                        if (scheduled.isNotEmpty)
                          Expanded(
                            child: LinearProgressIndicator(
                              value: finished / scheduled.length,
                              minHeight: 8,
                              color: AppTheme.resolve(c, AppTheme.primary),
                              backgroundColor: AppTheme.resolve(
                                c,
                                AppTheme.surface,
                              ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        Icon(
                          habitsCollapsed
                              ? Icons.expand_more
                              : Icons.expand_less,
                        ),
                      ],
                    ),
                  ),
                ),
              if (!habitsCollapsed) ...[
                if (habits.isNotEmpty)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        tooltip: context.l10n.ui('上一周', 'Previous week', '前週'),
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
                        tooltip: context.l10n.ui('下一周', 'Next week', '翌週'),
                        icon: const Icon(Icons.chevron_right),
                        onPressed: weekOffset < 0
                            ? () => setState(() => weekOffset++)
                            : null,
                      ),
                    ],
                  ),
                if (habits.isEmpty && archive.isEmpty)
                  card(
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.spa_outlined),
                      title: Text(
                        context.l10n.ui(
                          '从一个小习惯开始',
                          'Start with a small habit',
                          '小さな習慣から始めよう',
                        ),
                      ),
                      subtitle: Text(
                        context.l10n.ui(
                          '添加后，点日期即可打卡。',
                          'Add a habit, then tap a date to check in.',
                          '追加後、日付をタップして記録します。',
                        ),
                      ),
                    ),
                  ),
                for (final group in groups.keys) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      group == '其他' ? c.l10n.planOther : group,
                      style: Theme.of(c).textTheme.labelLarge,
                    ),
                  ),
                  LayoutBuilder(
                    builder: (context, bounds) {
                      final columns =
                          (bounds.maxWidth /
                                  (MediaQuery.textScalerOf(context).scale(14) <=
                                          18
                                      ? 390
                                      : 490))
                              .floor()
                              .clamp(1, groups[group]!.length.clamp(1, 3));
                      final width =
                          (bounds.maxWidth - 12 * (columns - 1)) / columns;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 14,
                          children: [
                            for (final e in groups[group]!)
                              SizedBox(
                                key: ValueKey(e.id),
                                width: width,
                                child: habitCard(e, week),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
                if (archive.isNotEmpty)
                  ExpansionTile(
                    title: Text(
                      c.l10n.ui(
                        '已归档（${archive.length}）',
                        'Archive (${archive.length})',
                        'アーカイブ（${archive.length}）',
                      ),
                    ),
                    children: [
                      for (final e in archive)
                        ListTile(
                          title: Text(e.title),
                          onTap: () => openEntry(e),
                          trailing: menu(e),
                        ),
                    ],
                  ),
              ],
              const SizedBox(height: 2),
            ],
            SectionHeader(
              compact: true,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _layoutMenu(),
                  PopupMenuButton<bool>(
                    padding: EdgeInsets.zero,
                    tooltip: context.l10n.ui(
                      '四象限显示选项',
                      'Matrix options',
                      '表示オプション',
                    ),
                    icon: const Icon(Icons.more_vert),
                    onSelected: (_) => toggleVisibility(),
                    itemBuilder: (_) => [
                      CheckedPopupMenuItem(
                        value: true,
                        checked: showCompleted,
                        child: Text(
                          context.l10n.ui('显示已完成', 'Show completed', '完了済みも表示'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              eyebrow: '',
              title: context.l10n.planMatrix,
              description: '',
              showContext: false,
            ),
            const SizedBox(height: 6),
            board(box),
            if (Platform.isAndroid)
              ExpansionTile(
                title: Text(
                  context.l10n.ui(
                    '澎湃 OS / MIUI 提醒设置',
                    'HyperOS / MIUI reminders',
                    'HyperOS / MIUI 通知設定',
                  ),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      context.l10n.ui(
                        '请允许「计划提醒」通知。若锁屏后经常延迟，可在系统应用设置检查后台自启动和省电限制。',
                        'Allow planner notifications. If reminders arrive late, check background startup and battery settings.',
                        'プランの通知を許可してください。通知が遅れる場合は自動起動と省電力設定をご確認ください。',
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed:
                        NotificationService.instance.openNotificationSettings,
                    child: Text(
                      context.l10n.ui(
                        '打开系统通知设置',
                        'Notification settings',
                        '通知設定を開く',
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

// Reserve a separate footer only when the scroll extent exceeds the viewport.
class _MatrixList extends StatefulWidget {
  const _MatrixList({required this.open, required this.builder});
  final VoidCallback? open;
  final Widget Function(ScrollController) builder;
  @override
  State<_MatrixList> createState() => _MatrixListState();
}

class _MatrixListState extends State<_MatrixList> {
  final controller = ScrollController();
  bool overflow = false;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final more = context.l10n.ui('查看全部', 'Show all', 'すべて表示');
    return Column(
      children: [
        Expanded(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (n) {
              if (n.depth == 0 && widget.open != null) {
                final next = n.metrics.maxScrollExtent > (overflow ? 40 : 0);
                if (next != overflow) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) setState(() => overflow = next);
                  });
                }
              }
              return false;
            },
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: Scrollbar(
                controller: controller,
                thumbVisibility: true,
                interactive: true,
                child: widget.builder(controller),
              ),
            ),
          ),
        ),
        if (overflow && widget.open != null)
          SizedBox(
            height: 40,
            width: double.infinity,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              onPressed: widget.open,
              icon: const Icon(Icons.open_in_full, size: 16),
              label: Text(more, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
      ],
    );
  }
}

// Keep each lane wide enough for its own task menu and checkbox. On a phone
// one viewport is one quadrant; paging and vertical list scrolling are separate.
class _MatrixStrip extends StatelessWidget {
  const _MatrixStrip({
    required this.children,
    required this.gap,
    required this.height,
  });
  final List<Widget> children;
  final double gap, height;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final minWidth = MediaQuery.textScalerOf(
        context,
      ).scale(320).clamp(320.0, 480.0);
      final visible = (box.maxWidth / (minWidth + gap)).floor().clamp(1, 4);
      if (visible == 4) {
        return SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, card) in children.indexed) ...[
                if (i > 0) SizedBox(width: gap),
                Expanded(child: card),
              ],
            ],
          ),
        );
      }
      return _PagedQuadrants(
        key: ValueKey(visible),
        visible: visible,
        height: height,
        gap: gap,
        children: children,
      );
    },
  );
}

class _PagedQuadrants extends StatefulWidget {
  const _PagedQuadrants({
    super.key,
    required this.visible,
    required this.height,
    required this.gap,
    required this.children,
  });
  final int visible;
  final double height, gap;
  final List<Widget> children;
  @override
  State<_PagedQuadrants> createState() => _PagedQuadrantsState();
}

class _PagedQuadrantsState extends State<_PagedQuadrants> {
  late final controller = PageController(
    viewportFraction: 1 / widget.visible,
    keepPage: false,
  );
  int first = 0;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void move(int index) {
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpToPage(index);
    } else {
      controller.animateToPage(
        index,
        duration: AppTheme.medium,
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final range = widget.visible == 1
        ? '${first + 1}'
        : '${first + 1}–${first + widget.visible}';
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('previous-quadrant'),
              tooltip: l.ui('上一象限', 'Previous quadrant', '前の象限'),
              onPressed: first == 0 ? null : () => move(first - 1),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  '${l.ui("左右滑动", "Swipe sideways", "左右にスワイプ")}  ·  $range / 4',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('next-quadrant'),
              tooltip: l.ui('下一象限', 'Next quadrant', '次の象限'),
              onPressed: first + widget.visible >= 4
                  ? null
                  : () => move(first + 1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        SizedBox(
          height: widget.height,
          child: PageView(
            key: const ValueKey('matrix-strip'),
            controller: controller,
            padEnds: false,
            onPageChanged: (value) => setState(() => first = value),
            children: [
              for (final child in widget.children)
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.visible == 1 ? 0 : widget.gap / 2,
                  ),
                  child: child,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
