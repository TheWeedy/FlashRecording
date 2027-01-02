import 'matrix_view.dart';
import '../../utils/app_localizations.dart';
import 'planner_motion.dart';
import '../../utils/record_day.dart';
import 'dart:io';
import '../../widgets/app_components.dart';
import '../../widgets/miuix_controls.dart';
import 'package:flutter/material.dart';
import 'planner_entry.dart';
import 'habit_symbol.dart';
import '../../utils/notification_preferences.dart';
import '../../utils/notification_service.dart';

class PlanForm extends StatefulWidget {
  const PlanForm(
    this.entry, {
    super.key,
    this.fullscreen = false,
    this.lists = const [],
    this.names = const [],
  });
  final PlanEntry entry;
  final bool fullscreen;
  final List<String> lists, names;
  @override
  State<PlanForm> createState() => _PlanFormState();
}

class _PlanFormState extends State<PlanForm> {
  late final d = widget.entry.data;
  late String frequency = widget.entry.interval >= 2
      ? 'interval'
      : (d['week'] as List).length == 7
      ? 'daily'
      : 'week';
  late int interval = widget.entry.interval >= 2 ? widget.entry.interval : 2;
  final key = GlobalKey<FormState>();
  late final title = TextEditingController(text: d['title']);
  late final items = [
    for (final step in d['steps'] as List)
      Map<String, dynamic>.from(step as Map),
  ];
  final addStep = TextEditingController();
  void appendStep() {
    final text = addStep.text.trim();
    if (text.isEmpty) return;
    setState(() {
      items.add({'text': text, 'done': false});
      addStep.clear();
    });
  }

  @override
  void dispose() {
    title.dispose();
    addStep.dispose();
    super.dispose();
  }

  Future<void> date(String field) async {
    final value = DateTime.tryParse(d[field]) ?? RecordDay.today;
    final picked = await showDatePicker(
      context: context,
      initialDate: value,
      firstDate: DateTime(2000),
      lastDate: DateTime(field == 'end' ? 2101 : 2100, 12, 31),
    );
    if (picked != null && mounted) setState(() => d[field] = dateKey(picked));
  }

  Widget dateRow(String label, String field, {bool clear = true}) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: Text(
      d[field] == '' ? context.l10n.ui('未设置', 'Not set', '未設定') : d[field],
    ),
    onTap: () => date(field),
    trailing: clear && d[field] != ''
        ? IconButton(
            tooltip: context.l10n.ui('清除日期', 'Clear date', '日付をクリア'),
            icon: const Icon(Icons.clear),
            onPressed: () => setState(() => d[field] = ''),
          )
        : const Icon(Icons.calendar_month_outlined),
  );
  void warn(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  Future<void> submit() async {
    if (!key.currentState!.validate()) return;
    if (widget.entry.habit &&
        ((frequency == 'week' && (d['week'] as List).isEmpty) ||
            d['end'] != '' && (d['end'] as String).compareTo(d['start']) < 0)) {
      warn(
        context.l10n.ui(
          '请选择打卡日，并检查结束日期',
          'Select check-in days and check the end date.',
          '記録する曜日と終了日を確認してください',
        ),
      );
      return;
    }
    if (widget.entry.habit) {
      d['intervalDays'] = frequency == 'interval' ? interval : 0;
      if (frequency != 'week') d['week'] = [1, 2, 3, 4, 5, 6, 7];
    }
    if (!widget.entry.habit && (d['repeatDays'] ?? 0) > 0 && d['due'] == '') {
      warn(
        context.l10n.ui(
          '请为重复任务设置首次截止日期',
          'Set a first due date for repeating tasks.',
          '繰り返しの初回期限を設定してください',
        ),
      );
      return;
    }
    if (!widget.entry.habit && d['reminder'] >= 0 && !d['done']) {
      final day = DateTime.tryParse(d['due']);
      final m = d['reminder'] as int;
      if (day == null ||
          !day.add(Duration(minutes: m)).isAfter(DateTime.now())) {
        warn(
          context.l10n.ui(
            '请选择未来的任务提醒日期和时间',
            'Choose a future reminder time.',
            '今後の日時を指定してください',
          ),
        );
        return;
      }
    }
    if (d['reminder'] >= 0 &&
        (Platform.isAndroid || Platform.isMacOS) &&
        await ReminderCategory.planner.isEnabled() &&
        !await NotificationService.instance.ensurePermissionGranted()) {
      if (mounted) {
        warn(
          context.l10n.ui(
            '通知未开启，可在系统设置中允许通知，或清除提醒后保存',
            'Enable notifications in Settings or remove the reminder before saving.',
            '通知を許可するか、リマインダーを解除して保存してください',
          ),
        );
      }
      return;
    }
    // Old records did not snapshot the goal. Keep the first historical
    // baseline on the definition instead of rewriting synced check-ins.
    if (widget.entry.habit && widget.entry.logs.isNotEmpty) {
      final original = widget.entry.baseline;
      if (d['goal'] != original['goal'] || d['unit'] != original['unit']) {
        d['legacyGoal'] ??= original['goal'];
        d['legacyUnit'] ??= original['unit'] ?? '';
      }
    }
    d['title'] = title.text.trim();
    if (!widget.entry.habit) {
      appendStep();
      d['steps'] = [
        for (final item in items)
          if ((item['text'] as String).trim().isNotEmpty) item,
      ];
    }
    if (mounted) Navigator.pop(context, widget.entry);
  }

  @override
  Widget build(BuildContext context) {
    final habit = widget.entry.habit;
    final templates = {
      context.l10n.ui('每日回顾', 'Daily review', '今日の振り返り'): context.l10n.ui(
        '今天完成了什么？\n明天的第一件事',
        'What did I finish today?\nFirst task tomorrow',
        '今日できたこと\n明日最初にすること',
      ),
      context.l10n.ui('出行准备', 'Trip checklist', '旅行の準備'): context.l10n.ui(
        '证件\n充电器\n行李',
        'ID\nCharger\nLuggage',
        '身分証\n充電器\n荷物',
      ),
      context.l10n.ui('工作准备', 'Work prep', '仕事の準備'): context.l10n.ui(
        '查看日程\n确定今日重点',
        'Check calendar\nSet priorities',
        '予定を確認\n今日の優先事項を決める',
      ),
    };
    List<Widget> group(String label, List<Widget> children) => widget.fullscreen
        ? [
            AppPanel(
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(label, style: Theme.of(context).textTheme.titleMedium),
                    ...children,
                  ],
                ),
              ),
            ),
          ]
        : children;
    final content = Material(
      type: MaterialType.transparency,
      child: SizedBox(
        width: 450,
        child: Form(
          key: key,
          child: Column(
            spacing: 12,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ...group(
                habit
                    ? context.l10n.ui('名称与图标', 'Name and icon', '名前とアイコン')
                    : context.l10n.ui('任务内容', 'Task details', 'タスク内容'),
                [
                  TextFormField(
                    controller: title,
                    maxLines: habit ? 1 : null,
                    autofocus: !widget.fullscreen,
                    decoration: InputDecoration(
                      labelText: habit
                          ? context.l10n.ui('习惯名称', 'Habit name', '習慣名')
                          : context.l10n.ui(
                              '准备做什么？',
                              'What needs doing?',
                              '何をしますか？',
                            ),
                    ),
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? context.l10n.ui(
                            '请输入名称',
                            'Enter a name',
                            '名前を入力してください',
                          )
                        : null,
                  ),
                  if (!habit)
                    TextFormField(
                      initialValue: d['memo'],
                      decoration: InputDecoration(
                        labelText: context.l10n.ui('备注', 'Notes', 'メモ'),
                      ),
                      minLines: 3,
                      maxLines: null,
                      onChanged: (v) => d['memo'] = v,
                    ),
                  if (habit)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final e in habitSymbols.keys)
                          ChoiceChip(
                            tooltip: habitLabel(context, e),
                            showCheckmark: false,
                            label: HabitSymbol(e),
                            selected: d['icon'] == e,
                            onSelected: (_) => setState(() => d['icon'] = e),
                          ),
                      ],
                    ),
                ],
              ),
              if (habit) ...[
                ...group(context.l10n.ui('频率', 'Frequency', '頻度'), [
                  picker(
                    context.l10n.ui('重复方式', 'Repeat', '繰り返し'),
                    frequency,
                    {
                      'daily': context.l10n.ui('每天', 'Daily', '毎日'),
                      'week': context.l10n.ui(
                        '每周指定日',
                        'Selected weekdays',
                        '曜日指定',
                      ),
                      'interval': context.l10n.ui(
                        '间隔天数',
                        'Every N days',
                        '指定日数ごと',
                      ),
                    },
                    (value) => setState(() => frequency = value),
                  ),
                  if (frequency == 'interval')
                    TextFormField(
                      key: const ValueKey('intervalDays'),
                      initialValue: '$interval',
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: context.l10n.ui(
                          '从开始日起每隔 N 天重复（2–365）',
                          'Repeat every N days from start (2–365)',
                          '開始日から N 日ごと（2–365）',
                        ),
                      ),
                      onChanged: (v) => interval = int.tryParse(v) ?? 0,
                      validator: (_) => interval < 2 || interval > 365
                          ? context.l10n.ui(
                              '输入 2 至 365',
                              'Enter 2–365',
                              '2〜365を入力',
                            )
                          : null,
                    ),
                  if (frequency == 'week')
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (var i = 1; i <= 7; i++)
                          FilterChip(
                            label: Text(context.l10n.planWeekday(i)),
                            selected: d['week'].contains(i),
                            onSelected: (on) => setState(
                              () => on ? d['week'].add(i) : d['week'].remove(i),
                            ),
                          ),
                      ],
                    ),
                ]),
                ...group(
                  context.l10n.ui('打卡设置', 'Check-in settings', '記録の設定'),
                  [
                    TextFormField(
                      initialValue: d['goal'].toString(),
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: context.l10n.ui(
                          '每日目标（1 为直接打卡）',
                          'Daily target (1 for one tap)',
                          '1日の目標（1で即達成）',
                        ),
                      ),
                      validator: (v) {
                        final n = int.tryParse(v ?? '');
                        return n == null || n < 1 || n > 999999
                            ? context.l10n.ui(
                                '输入 1 至 999999',
                                'Enter 1–999999',
                                '1〜999999を入力',
                              )
                            : null;
                      },
                      onChanged: (v) => d['goal'] = int.tryParse(v) ?? 1,
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: '${d['amount'] ?? 1}',
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: context.l10n.ui(
                                '每次增加',
                                'Per check-in',
                                '1回の量',
                              ),
                            ),
                            validator: (v) {
                              final n = int.tryParse(v ?? '');
                              return n == null || n < 1 || n > d['goal']
                                  ? context.l10n.ui(
                                      '须为 1 至目标值',
                                      '1 to target',
                                      '1〜目標値',
                                    )
                                  : null;
                            },
                            onChanged: (v) =>
                                d['amount'] = int.tryParse(v) ?? 1,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            initialValue: widget.entry.unit,
                            decoration: InputDecoration(
                              labelText: context.l10n.ui(
                                '单位（如页、ml）',
                                'Unit (pages, ml)',
                                '単位（頁、ml）',
                              ),
                            ),
                            onChanged: (v) => d['unit'] = v.trim(),
                          ),
                        ),
                      ],
                    ),
                    TextFormField(
                      initialValue: d['group'] == '其他' ? '' : d['group'],
                      decoration: InputDecoration(
                        hintText: context.l10n.planOther,
                        labelText: context.l10n.ui(
                          '习惯分组',
                          'Habit group',
                          '習慣グループ',
                        ),
                      ),
                      onChanged: (v) =>
                          d['group'] = v.trim().isEmpty ? '其他' : v.trim(),
                    ),
                    TextFormField(
                      initialValue: d['encouragement'] ?? '',
                      decoration: InputDecoration(
                        labelText: context.l10n.ui(
                          '鼓励语',
                          'Motivation',
                          '励ましの言葉',
                        ),
                      ),
                      onChanged: (v) => d['encouragement'] = v.trim(),
                    ),
                    dateRow(
                      context.l10n.ui('开始日期', 'Start date', '開始日'),
                      'start',
                      clear: false,
                    ),
                    dateRow(
                      context.l10n.ui(
                        '结束日期 · 留空表示长期',
                        'End date (optional)',
                        '終了日（任意）',
                      ),
                      'end',
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final days in [7, 21, 30, 100])
                          ChoiceChip(
                            label: Text(
                              context.l10n.ui(
                                '$days 天',
                                '$days days',
                                '$days 日',
                              ),
                            ),
                            selected:
                                d['end'] ==
                                dateKey(
                                  shiftDay(
                                    DateTime.parse(d['start']),
                                    days - 1,
                                  ),
                                ),
                            onSelected: (on) => setState(
                              () => d['end'] = on
                                  ? dateKey(
                                      shiftDay(
                                        DateTime.parse(d['start']),
                                        days - 1,
                                      ),
                                    )
                                  : '',
                            ),
                          ),
                      ],
                    ),
                    MiuixSwitchTile(
                      secondary: const Icon(Icons.edit_note),
                      title: Text(
                        context.l10n.ui(
                          '达标时写打卡日志',
                          'Log a note when the goal is met',
                          '達成時に日記を書く',
                        ),
                      ),
                      value: d['askLog'],
                      onChanged: (v) => setState(() => d['askLog'] = v),
                    ),
                  ],
                ),
              ] else ...[
                ...group(
                  context.l10n.ui('象限与日期', 'Quadrant and date', '象限と日付'),
                  [
                    DropdownButtonFormField<int>(
                      isExpanded: true,
                      initialValue: d['q'],
                      decoration: InputDecoration(
                        labelText: context.l10n.ui('象限', 'Quadrant', '象限'),
                      ),
                      items: [
                        for (int i = 0; i < 4; i++)
                          DropdownMenuItem(
                            value: i,
                            child: Text(
                              widget.names.isEmpty
                                  ? context.l10n.planQuadrant(i)
                                  : widget.names[i],
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => d['q'] = v,
                    ),
                    TaskFields(widget.entry, widget.lists),
                    dateRow(context.l10n.ui('截止日期', 'Due date', '期限'), 'due'),
                    DropdownButtonFormField<int>(
                      isExpanded: true,
                      initialValue: d['repeatDays'] ?? 0,
                      decoration: InputDecoration(
                        labelText: context.l10n.ui(
                          '完成后重复',
                          'Repeat after completion',
                          '完了後に繰り返す',
                        ),
                      ),
                      items: [
                        for (final r in [
                          (0, context.l10n.ui('不重复', 'Never', 'なし')),
                          (1, context.l10n.ui('每天', 'Daily', '毎日')),
                          (7, context.l10n.ui('每周', 'Weekly', '毎週')),
                          (14, context.l10n.ui('每两周', 'Every two weeks', '隔週')),
                        ])
                          DropdownMenuItem(value: r.$1, child: Text(r.$2)),
                      ],
                      onChanged: (v) => d['repeatDays'] = v,
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final p in [
                          (0, context.l10n.ui('今天', 'Today', '今日')),
                          (1, context.l10n.ui('明天', 'Tomorrow', '明日')),
                          (7, context.l10n.ui('一周后', 'In a week', '1週間後')),
                        ])
                          ActionChip(
                            label: Text(p.$2),
                            onPressed: () => setState(
                              () => d['due'] = dateKey(
                                shiftDay(RecordDay.today, p.$1),
                              ),
                            ),
                          ),
                      ],
                    ),
                    TextFormField(
                      initialValue: d['tag'],
                      decoration: InputDecoration(
                        labelText: context.l10n.ui('标签', 'Tag', 'タグ'),
                      ),
                      onChanged: (v) => d['tag'] = v.trim(),
                    ),
                  ],
                ),
                ...group(context.l10n.ui('子任务', 'Subtasks', 'サブタスク'), [
                  for (final item in items)
                    Row(
                      key: ObjectKey(item),
                      children: [
                        Checkbox(
                          value: item['done'],
                          onChanged: (v) => setState(() => item['done'] = v!),
                        ),
                        Expanded(
                          child: TaskInk(
                            item['text'],
                            done: item['done'],
                            style: Theme.of(context).textTheme.bodyLarge,
                            child: TextFormField(
                              initialValue: item['text'],
                              maxLines: null,
                              onChanged: (v) {
                                item['text'] = v;
                                if (item['done'] == true) setState(() {});
                              },
                              decoration: const InputDecoration(
                                isCollapsed: true,
                                contentPadding: EdgeInsets.zero,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: context.l10n.ui(
                            '移除子任务',
                            'Remove subtask',
                            'サブタスクを削除',
                          ),
                          onPressed: () => setState(() => items.remove(item)),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  TextField(
                    controller: addStep,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => appendStep(),
                    decoration: InputDecoration(
                      hintText: context.l10n.ui(
                        '添加子任务',
                        'Add subtask',
                        'サブタスクを追加',
                      ),
                      suffixIcon: IconButton(
                        tooltip: context.l10n.ui(
                          '添加子任务',
                          'Add subtask',
                          'サブタスクを追加',
                        ),
                        icon: const Icon(Icons.add),
                        onPressed: appendStep,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      final template = templates[v]!;
                      if (title.text.isEmpty) title.text = v;
                      setState(
                        () => items.addAll(
                          template
                              .split('\n')
                              .map((v) => {'text': v, 'done': false}),
                        ),
                      );
                    },
                    itemBuilder: (_) => [
                      for (final s in templates.keys)
                        PopupMenuItem(value: s, child: Text(s)),
                    ],
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.library_add_outlined),
                      title: Text(
                        context.l10n.ui(
                          '从模板添加',
                          'Add from template',
                          'テンプレートから追加',
                        ),
                      ),
                    ),
                  ),
                ]),
                MiuixSwitchTile(
                  secondary: const Icon(Icons.push_pin_outlined),
                  title: Text(
                    context.l10n.ui('组内置顶', 'Pin in group', 'グループの先頭に固定'),
                  ),
                  value: d['pin'],
                  onChanged: (v) => setState(() => d['pin'] = v),
                ),
              ],
              if (Platform.isAndroid || Platform.isMacOS)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.alarm),
                  title: Text(context.l10n.ui('通知提醒', 'Reminder', 'リマインダー')),
                  subtitle: Text(
                    d['reminder'] < 0
                        ? context.l10n.ui('关闭', 'Off', 'オフ')
                        : TimeOfDay(
                            hour: d['reminder'] ~/ 60,
                            minute: d['reminder'] % 60,
                          ).format(context),
                  ),
                  onTap: () async {
                    final m = d['reminder'] as int;
                    final t = await showTimePicker(
                      context: context,
                      initialTime: m < 0
                          ? TimeOfDay.now()
                          : TimeOfDay(hour: m ~/ 60, minute: m % 60),
                    );
                    if (t != null && mounted) {
                      setState(() => d['reminder'] = t.hour * 60 + t.minute);
                    }
                  },
                  trailing: d['reminder'] >= 0
                      ? IconButton(
                          tooltip: context.l10n.ui(
                            '关闭提醒',
                            'Remove reminder',
                            '通知を解除',
                          ),
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(() => d['reminder'] = -1),
                        )
                      : null,
                ),
            ],
          ),
        ),
      ),
    );
    if (widget.fullscreen) {
      return Scaffold(
        appBar: AppBar(
          leading: CloseButton(onPressed: () => Navigator.pop(context)),
          title: Text(
            habit
                ? context.l10n.ui('编辑习惯', 'Edit habit', '習慣を編集')
                : widget.entry.id == null
                ? context.l10n.ui('新建任务', 'New task', '新規タスク')
                : context.l10n.ui('编辑任务', 'Edit task', 'タスクを編集'),
          ),
          actions: [
            IconButton(
              tooltip: context.l10n.save,
              icon: const Icon(Icons.check),
              onPressed: submit,
            ),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(child: content),
          ),
        ),
      );
    }
    return MiuixPrompt(
      title: Text(
        widget.entry.id == null
            ? (habit
                  ? context.l10n.ui('添加习惯', 'Add habit', '習慣を追加')
                  : context.l10n.ui('添加任务', 'Add task', 'タスクを追加'))
            : (habit
                  ? context.l10n.ui('编辑习惯', 'Edit habit', '習慣を編集')
                  : context.l10n.ui('编辑任务', 'Edit task', 'タスクを編集')),
      ),
      content: content,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            context.l10n.cancel,
            style: TextStyle(
              fontFamily: 'Roboto',
              fontFamilyFallback: ['NotoSerifSC'],
            ),
          ),
        ),
        FilledButton(
          onPressed: submit,
          child: Text(
            context.l10n.save,
            style: TextStyle(
              fontFamily: 'Roboto',
              fontFamilyFallback: ['NotoSerifSC'],
            ),
          ),
        ),
      ],
    );
  }
}
