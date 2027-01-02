import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/planner/planner_reminders.dart';
import 'notification_preferences.dart';

enum TaskReminderResult { sent, muted, permissionDenied }

class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static const MethodChannel _platformChannel = MethodChannel(
    'com.pyynb.edu.recordmytime/notification_settings',
  );

  static const String _todoChannelId = 'task_reminders_high_priority_v2';
  static const String _todoChannelName = 'Task reminders';
  static const String _todoChannelDescription =
      'Manual reminders for tracked tasks';

  static const AndroidNotificationChannel _todoChannel =
      AndroidNotificationChannel(
        _todoChannelId,
        _todoChannelName,
        description: _todoChannelDescription,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      );

  Future<void> initialize() async {
    try {
      final settings = InitializationSettings(
        android: defaultTargetPlatform == TargetPlatform.android
            ? const AndroidInitializationSettings('ic_notification')
            : null,
        macOS: defaultTargetPlatform == TargetPlatform.macOS
            ? const DarwinInitializationSettings(
                requestAlertPermission: false,
                requestBadgePermission: false,
                requestSoundPermission: false,
              )
            : null,
      );
      await _plugin.initialize(settings: settings);

      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        await androidPlugin?.createNotificationChannel(_todoChannel);
      }
    } catch (error, stackTrace) {
      debugPrint('Notification initialization failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<bool> ensurePermissionGranted() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        if (androidPlugin == null) {
          return true;
        }
        final granted = await androidPlugin.areNotificationsEnabled();
        if (granted ?? false) {
          return true;
        }
        final requested = await androidPlugin.requestNotificationsPermission();
        return requested ?? false;
      }

      if (defaultTargetPlatform == TargetPlatform.macOS) {
        final macPlugin = _plugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >();
        if (macPlugin == null) {
          return true;
        }
        final granted = await macPlugin.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }

      return true;
    } catch (error, stackTrace) {
      debugPrint('Notification permission request failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      return false;
    }
  }

  Future<void> openNotificationSettings() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        await Process.run('open', [
          'x-apple.systempreferences:com.apple.preference.notifications?Notification',
        ]);
        return;
      }
      await _platformChannel.invokeMethod<void>('openNotificationSettings');
    } catch (error, stackTrace) {
      debugPrint('Opening notification settings failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  /// Save before reconciling alarms: a receiver can run even if the app is closed.
  /// If scheduling fails, restore both the old preference and the old schedule.
  Future<void> setEnabled(ReminderCategory category, bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.getBool(category.key);
    if ((previous ?? true) == enabled) return;
    try {
      if (!await prefs.setBool(category.key, enabled)) {
        throw StateError('Could not save notification preference');
      }
      await _refresh(category, enabled);
    } catch (_) {
      if (previous == null) {
        await prefs.remove(category.key);
      } else {
        await prefs.setBool(category.key, previous);
      }
      await _refresh(category, previous ?? true);
      rethrow;
    }
  }

  Future<void> _refresh(ReminderCategory category, bool enabled) async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      await _platformChannel.invokeMethod<void>(
        'refreshNotifications',
        category.key,
      );
    } else if (defaultTargetPlatform == TargetPlatform.macOS) {
      if (category == ReminderCategory.planner) {
        await PlanReminders.refreshMac(report: true);
      }
      if (!enabled) {
        final prefix = '${category.name}:';
        for (final notice in await _plugin.getActiveNotifications()) {
          if (notice.id != null && notice.payload?.startsWith(prefix) == true) {
            await _plugin.cancel(id: notice.id!);
          }
        }
      }
    }
  }

  Future<TaskReminderResult> showTodoReminder({
    required String title,
    required String body,
    required int id,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (!ReminderCategory.task.enabled(prefs)) return TaskReminderResult.muted;
    if (!await ensurePermissionGranted()) {
      return TaskReminderResult.permissionDenied;
    }
    if (!ReminderCategory.task.enabled(prefs)) return TaskReminderResult.muted;

    final details = NotificationDetails(
      android: defaultTargetPlatform == TargetPlatform.android
          ? const AndroidNotificationDetails(
              _todoChannelId,
              _todoChannelName,
              channelDescription: _todoChannelDescription,
              tag: 'task',
              icon: 'ic_notification',
              importance: Importance.max,
              priority: Priority.high,
              category: AndroidNotificationCategory.reminder,
              visibility: NotificationVisibility.public,
              playSound: true,
              enableVibration: true,
              ticker: 'Task reminder',
            )
          : null,
      macOS: defaultTargetPlatform == TargetPlatform.macOS
          ? const DarwinNotificationDetails(
              presentAlert: true,
              presentBadge: true,
              presentSound: true,
            )
          : null,
    );
    await _plugin.show(
      id: id & 0x7fffffff,
      title: title,
      body: body,
      payload: 'task:$id',
      notificationDetails: details,
    );
    return TaskReminderResult.sent;
  }
}
