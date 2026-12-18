import 'planner_motion.dart';
import '../../utils/record_day.dart';
import 'dart:io';
import '../../widgets/app_components.dart';
import '../../widgets/miuix_controls.dart';
import 'package:flutter/material.dart';
import 'planner_entry.dart';
import 'habit_symbol.dart';
import '../../utils/notification_service.dart';

class PlanForm extends StatefulWidget {
  const PlanForm(this.entry, {super.key, this.fullscreen = false});
  final PlanEntry entry;
  final bool fullscreen;
  @override
  State<PlanForm> createState() => _PlanFormState();
}

class _PlanFormState extends State<PlanForm> {
  late final d = widget.entry.data;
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
      lastDate: DateTime(2100, 12, 31),
    );
    if (picked != null && mounted) setState(() => d[field] = dateKey(picked));
  }

  Widget dateRow(String label, String field, {bool clear = true}) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: Text(d[field] == '' ? '未设置' : d[field]),
    onTap: () => date(field),
    trailing: clear && d[field] != ''
        ? IconButton(
            tooltip: '清除日期',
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
        ((d['week'] as List).isEmpty ||
            d['end'] != '' && (d['end'] as String).compareTo(d['start']) < 0)) {
      warn('请选择打卡日，并检查结束日期');
      return;
    }
    if (!widget.entry.habit && (d['repeatDays'] ?? 0) > 0 && d['due'] == '') {
      warn('请为重复任务设置首次截止日期');
      return;
    }
    if (!widget.entry.habit && d['reminder'] >= 0 && !d['done']) {
      final day = DateTime.tryParse(d['due']);
      final m = d['reminder'] as int;
      if (day == null ||
          !day.add(Duration(minutes: m)).isAfter(DateTime.now())) {
        warn('请选择未来的任务提醒日期和时间');
        return;
      }
    }
    if (d['reminder'] >= 0 &&
        Platform.isAndroid &&
        !await NotificationService.instance.ensurePermissionGranted()) {
      if (mounted) warn('通知未开启，可在系统设置中允许通知，或清除提醒后保存');
      return;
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
              ...group(habit ? '名称与图标' : '任务内容', [
                TextFormField(
                  controller: title,
                  maxLines: habit ? 1 : null,
                  autofocus: !widget.fullscreen,
                  decoration: InputDecoration(
                    labelText: habit ? '习惯名称' : '准备做什么？',
                  ),
                  validator: (v) => (v ?? '').trim().isEmpty ? '请输入名称' : null,
                ),
                if (!habit)
                  TextFormField(
                    initialValue: d['memo'],
                    decoration: const InputDecoration(labelText: '备注'),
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
                          tooltip: habitSymbols[e]!.$2,
                          showCheckmark: false,
                          label: HabitSymbol(e),
                          selected: d['icon'] == e,
                          onSelected: (_) => setState(() => d['icon'] = e),
                        ),
                    ],
                  ),
              ]),
              if (habit) ...[
                ...group('频率', [
                  const Text('每周打卡日'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 1; i <= 7; i++)
                        FilterChip(
                          label: Text('一二三四五六日'[i - 1]),
                          selected: d['week'].contains(i),
                          onSelected: (on) => setState(
                            () => on ? d['week'].add(i) : d['week'].remove(i),
                          ),
                        ),
                    ],
                  ),
                ]),
                ...group('打卡设置', [
                  TextFormField(
                    initialValue: d['goal'].toString(),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '每日目标（次数）'),
                    validator: (v) {
                      final n = int.tryParse(v ?? '');
                      return n == null || n < 1 || n > 999
                          ? '输入 1 至 999'
                          : null;
                    },
                    onChanged: (v) => d['goal'] = int.tryParse(v) ?? 1,
                  ),
                  TextFormField(
                    initialValue: d['group'],
                    decoration: const InputDecoration(labelText: '习惯分组'),
                    onChanged: (v) =>
                        d['group'] = v.trim().isEmpty ? '其他' : v.trim(),
                  ),
                  TextFormField(
                    initialValue: d['encouragement'] ?? '',
                    decoration: const InputDecoration(labelText: '鼓励语'),
                    onChanged: (v) => d['encouragement'] = v.trim(),
                  ),
                  dateRow('开始日期', 'start', clear: false),
                  dateRow('结束日期 · 留空表示长期', 'end'),
                  MiuixSwitchTile(
                    secondary: const Icon(Icons.edit_note),
                    title: const Text('达标时写打卡日志'),
                    value: d['askLog'],
                    onChanged: (v) => setState(() => d['askLog'] = v),
                  ),
                ]),
              ] else ...[
                ...group('象限与日期', [
                  DropdownButtonFormField<int>(
                    initialValue: d['q'],
                    decoration: const InputDecoration(labelText: '象限'),
                    items: [
                      for (int i = 0; i < 4; i++)
                        DropdownMenuItem(value: i, child: Text(quadrants[i])),
                    ],
                    onChanged: (v) => d['q'] = v,
                  ),
                  dateRow('截止日期', 'due'),
                  DropdownButtonFormField<int>(
                    initialValue: d['repeatDays'] ?? 0,
                    decoration: const InputDecoration(labelText: '完成后重复'),
                    items: [
                      for (final r in [
                        (0, '不重复'),
                        (1, '每天'),
                        (7, '每周'),
                        (14, '每两周'),
                      ])
                        DropdownMenuItem(value: r.$1, child: Text(r.$2)),
                    ],
                    onChanged: (v) => d['repeatDays'] = v,
                  ),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final p in [(0, '今天'), (1, '明天'), (7, '一周后')])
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
                    decoration: const InputDecoration(labelText: '标签'),
                    onChanged: (v) => d['tag'] = v.trim(),
                  ),
                ]),
                ...group('子任务', [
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
                          tooltip: '移除子任务',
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
                      hintText: '添加子任务',
                      suffixIcon: IconButton(
                        tooltip: '添加子任务',
                        icon: const Icon(Icons.add),
                        onPressed: appendStep,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      final template = {
                        '每日回顾': '今天完成了什么？\n明天的第一件事',
                        '出行准备': '证件\n充电器\n行李',
                        '工作准备': '查看日程\n确定今日重点',
                      }[v]!;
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
                      for (final s in ['每日回顾', '出行准备', '工作准备'])
                        PopupMenuItem(value: s, child: Text(s)),
                    ],
                    child: const ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.library_add_outlined),
                      title: Text('从模板添加'),
                    ),
                  ),
                ]),
                MiuixSwitchTile(
                  secondary: const Icon(Icons.push_pin_outlined),
                  title: const Text('组内置顶'),
                  value: d['pin'],
                  onChanged: (v) => setState(() => d['pin'] = v),
                ),
              ],
              if (Platform.isAndroid)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.alarm),
                  title: const Text('通知提醒'),
                  subtitle: Text(
                    d['reminder'] < 0
                        ? '关闭'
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
                          tooltip: '关闭提醒',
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
                ? '编辑习惯'
                : widget.entry.id == null
                ? '新建任务'
                : '编辑任务',
          ),
          actions: [
            IconButton(
              tooltip: '保存',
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
        '${widget.entry.id == null ? "添加" : "编辑"}${habit ? "习惯" : "任务"}',
      ),
      content: content,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(
            '取消',
            style: TextStyle(
              fontFamily: 'Roboto',
              fontFamilyFallback: ['NotoSerifSC'],
            ),
          ),
        ),
        FilledButton(
          onPressed: submit,
          child: const Text(
            '保存',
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
