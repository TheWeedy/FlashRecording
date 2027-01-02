import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_localizations.dart';
import '../utils/notification_preferences.dart';
import '../utils/notification_service.dart';
import 'app_components.dart';
import 'miuix_controls.dart';

class NotificationSettings extends StatefulWidget {
  const NotificationSettings({super.key});

  @override
  State<NotificationSettings> createState() => _NotificationSettingsState();
}

class _NotificationSettingsState extends State<NotificationSettings> {
  final _service = NotificationService.instance;
  final _saving = <ReminderCategory>{};
  late Future<SharedPreferences> _load = SharedPreferences.getInstance();

  Future<void> _change(ReminderCategory category, bool value) async {
    if (!_saving.add(category)) return;
    try {
      final allowed = !value || await _service.ensurePermissionGranted();
      await _service.setEnabled(category, value);
      if (mounted && !allowed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.notificationsOffMessage),
            action: SnackBarAction(
              label: context.l10n.openSettings,
              onPressed: _service.openNotificationSettings,
            ),
          ),
        );
      }
    } catch (error) {
      debugPrint('Notification preference: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui(
                '通知设置更新失败，请重试',
                'Could not update notifications. Try again.',
                '通知設定を更新できませんでした。もう一度お試しください。',
              ),
            ),
          ),
        );
      }
    } finally {
      _saving.remove(category);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AppPanel(
      child: FutureBuilder<SharedPreferences>(
        future: _load,
        builder: (context, snapshot) {
          final prefs = snapshot.data;
          if (snapshot.hasError) {
            return TextButton(
              onPressed: () =>
                  setState(() => _load = SharedPreferences.getInstance()),
              child: Text(
                l.ui(
                  '读取通知设置失败，点击重试',
                  'Retry loading notifications',
                  '通知設定を再読み込み',
                ),
              ),
            );
          }
          if (prefs == null) return const LinearProgressIndicator();
          Widget tile(
            ReminderCategory category,
            IconData icon,
            String title,
            String detail,
          ) => MiuixSwitchTile(
            key: ValueKey(category),
            secondary: Icon(icon),
            title: Text(title),
            subtitle: Text(detail),
            value: category.enabled(prefs),
            onChanged: (value) => _change(category, value),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    l.ui('通知', 'Notifications', '通知'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              tile(
                ReminderCategory.task,
                Icons.task_alt_outlined,
                l.ui('任务提醒', 'Task reminders', 'タスクの通知'),
                l.ui(
                  '从任务列表手动发送的提醒',
                  'Reminders sent manually from Tasks',
                  'タスク一覧から手動で送信する通知',
                ),
              ),
              tile(
                ReminderCategory.planner,
                Icons.event_available_outlined,
                l.ui('计划提醒', 'Planner reminders', 'プランの通知'),
                l.ui(
                  '习惯打卡和四象限任务的定时提醒',
                  'Scheduled habits and priority matrix tasks',
                  '習慣の記録と優先度マトリクスの予定通知',
                ),
              ),
              if (defaultTargetPlatform == TargetPlatform.android)
                tile(
                  ReminderCategory.bedtime,
                  Icons.bedtime_outlined,
                  l.ui('睡前通知', 'Bedtime notifications', '就寝前の通知'),
                  l.ui(
                    '睡前 3、2、1 小时提醒及常驻便签',
                    'Reminders 3, 2 and 1 hour before bed and the pinned note',
                    '就寝3・2・1時間前の通知と常駐メモ',
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.notifications_outlined),
                title: Text(
                  l.ui('系统通知设置', 'System notification settings', 'システムの通知設定'),
                ),
                trailing: const Icon(Icons.open_in_new, size: 20),
                onTap: _service.openNotificationSettings,
              ),
            ],
          );
        },
      ),
    );
  }
}
