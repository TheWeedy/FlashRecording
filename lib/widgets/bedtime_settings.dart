import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/app_localizations.dart';
import 'app_components.dart';

class BedtimeSettings extends StatefulWidget {
  const BedtimeSettings({super.key});

  static Future<void> refreshDayBoundary() async {
    try {
      await _BedtimeSettingsState.channel.invokeMethod<void>('refresh');
    } on PlatformException catch (error) {
      debugPrint('Bedtime refresh: ${error.code}');
    } on MissingPluginException {
      // The native widget is unavailable on this build.
    }
  }

  @override
  State<BedtimeSettings> createState() => _BedtimeSettingsState();
}

class _BedtimeSettingsState extends State<BedtimeSettings> {
  static const channel = MethodChannel('recordmytime/bedtime');
  List<int>? times;
  bool failed = false;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final value = await channel.invokeListMethod<int>('get');
      if (!mounted) return;
      setState(() {
        times = value;
        failed = value?.length != 2;
      });
    } on PlatformException {
      if (mounted) setState(() => failed = true);
    } on MissingPluginException {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> pick(int index) async {
    final current = times!;
    final minutes = current[index];
    final value = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
      helpText: label(index),
    );
    if (!mounted || value == null) return;
    final next = [...current]..[index] = value.hour * 60 + value.minute;
    final l = context.l10n;
    if (next.first == next.last) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l.ui(
              '下班时间和睡觉时间需要不同',
              'Choose two different times',
              '異なる時刻を選択してください',
            ),
          ),
        ),
      );
      return;
    }
    setState(() => busy = true);
    try {
      await channel.invokeMethod<void>('save', {
        'offWork': next.first,
        'bedtime': next.last,
      });
      if (mounted) setState(() => times = next);
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l.ui(
                '更新时间失败，请重试',
                'Could not update times. Try again.',
                '時刻を更新できませんでした',
              ),
            ),
          ),
        );
        await load();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String label(int index) => index == 0
      ? context.l10n.ui('下班时间', 'End of work', '退勤時刻')
      : context.l10n.ui('睡觉时间', 'Bedtime', '就寝時刻');

  String clock(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

  Future<void> openNoteEditor() async {
    try {
      await channel.invokeMethod<void>('editNote');
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui('暂时无法打开便签编辑器', 'Could not open the note editor'),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final current = times;
    return AppPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              l.ui('睡前倒计时 · 桌面小部件', 'Bedtime countdown widget', '就寝カウントダウン'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (failed)
            TextButton(
              onPressed: load,
              child: Text(
                l.ui('读取失败，点击重试', 'Unable to load. Retry', '読み込みを再試行'),
              ),
            )
          else if (current == null)
            const LinearProgressIndicator()
          else ...[
            for (int i = 0; i < 2; i++)
              ListTile(
                leading: Icon(
                  i == 0 ? Icons.work_outline : Icons.bedtime_outlined,
                ),
                title: Text(label(i)),
                trailing: Text(
                  clock(current[i]),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                onTap: busy ? null : () => pick(i),
              ),
            ListTile(
              leading: const Icon(Icons.edit_note_outlined),
              title: Text(
                l.ui('睡前便签常驻通知', 'Persistent bedtime note', '就寝前の常駐メモ'),
              ),
              subtitle: Text(
                l.ui(
                  '编辑「睡前还打算干什么」与次日截止时间',
                  'Edit before-bed plans and next-day cutoff',
                  '就寝前の予定と翌日の終了時刻を編集',
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: openNoteEditor,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Text(
                [
                  if (current.first > current.last)
                    l.ui(
                      '睡觉时间为次日。',
                      'Bedtime is the following day.',
                      '就寝は翌日です。',
                    ),
                  l.ui(
                    '长按桌面可添加小部件。睡前 3、2、1 小时分别变黄、橙、橙红，超时后红色正计时至换日。关闭睡前通知不影响计时。开启时可点击提醒编辑常驻便签。',
                    'The widget turns yellow, orange and orange-red 3, 2 and 1 hour before bed. Muting bedtime notifications keeps the timer running. Tap a reminder to edit the pinned note.',
                    '就寝3・2・1時間前に黄・オレンジ・橙赤に変わります。就寝前の通知をオフにしても計時は続きます。通知をタップすると常駐メモを編集できます。',
                  ),
                ].join(' '),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
