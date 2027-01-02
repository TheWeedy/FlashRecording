import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import '../../utils/notification_preferences.dart';
import '../../utils/record_day.dart';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'planner_entry.dart';

class PlanReminders {
  // One-shot reminders respect local calendar dates, end dates and completed
  // days. Refill the next 60 occurrences across all plans on launch/resume,
  // daily while open, and after local changes, sync or day-boundary changes.
  static const _limit = 60;
  static List<({DateTime at, PlanEntry entry})> occurrences(
    Iterable<PlanEntry> entries,
    DateTime now, {
    required int boundary,
  }) {
    final today = RecordDay.of(now, boundary: boundary);
    final queue = <({DateTime at, PlanEntry entry})>[];
    for (final e in entries) {
      final minutes = e.data['reminder'] as int? ?? -1;
      if (minutes < 0 ||
          minutes >= 1440 ||
          e.archived ||
          (!e.habit && e.data['done'])) {
        continue;
      }
      final start = DateTime.tryParse(e.data[e.habit ? 'start' : 'due']);
      if (start == null) continue;
      var day = e.habit && start.isBefore(today) ? today : start;
      final end = e.habit ? DateTime.tryParse(e.data['end']) : day;
      final stride = e.interval >= 2 ? e.interval : 1;
      if (e.habit && stride > 1) {
        while (!e.scheduled(day) && (end == null || !day.isAfter(end))) {
          day = shiftDay(day, 1);
        }
      }
      if (e.habit &&
          stride == 1 &&
          !(e.data['week'] as List).any((d) => d is int && d >= 1 && d <= 7)) {
        continue;
      }
      var added = 0;
      while (added < _limit && (end == null || !day.isAfter(end))) {
        if (!e.habit || (e.scheduled(day) && !e.complete(day))) {
          final offset = e.habit && minutes < boundary * 60 ? 1 : 0;
          final at = DateTime(
            day.year,
            day.month,
            day.day + offset,
            minutes ~/ 60,
            minutes % 60,
          );
          if (at.isAfter(now)) {
            queue.add((at: at, entry: e));
            added++;
          }
        }
        day = shiftDay(day, stride);
      }
    }
    queue.sort((a, b) {
      final byTime = a.at.compareTo(b.at);
      return byTime != 0
          ? byTime
          : (a.entry.id ?? 0).compareTo(b.entry.id ?? 0);
    });
    return queue.take(_limit).toList();
  }

  static Future<void> _tail = Future.value();
  static DateTime? _lastDay;
  static Future<void> refreshMac({
    bool report = false,
    bool daily = false,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.macOS ||
        daily && _lastDay == RecordDay.today) {
      return;
    }
    final job = _tail.then((_) => _replaceMac());
    _tail = job.catchError((Object error) {
      debugPrint('Planner reminders: $error');
    });
    if (report) {
      await job;
    } else {
      await _tail;
    }
  }

  static Future<void> _replaceMac() async {
    // Run the normal diff with an empty queue when muted. This also removes
    // pending planner notifications on launch, resume and after sync.
    final entries = await ReminderCategory.planner.isEnabled()
        ? await PlanStore.load()
        : const <PlanEntry>[];
    final queue = occurrences(
      entries,
      DateTime.now(),
      boundary: RecordDay.hour,
    );
    final plugin = FlutterLocalNotificationsPlugin();
    // Other app reminders use nonnegative IDs. Never cancel unrelated notices.
    final existing = {
      for (final p in await plugin.pendingNotificationRequests())
        if (p.payload?.startsWith('planner:') == true) p.id: p,
    };
    for (int i = 0; i < queue.length; i++) {
      final id = -61000 - i, item = queue[i];
      final payload =
          'planner:${item.entry.id}:${item.at.millisecondsSinceEpoch}';
      final old = existing.remove(id);
      if (old?.payload == payload && old?.title == item.entry.title) continue;
      await plugin.zonedSchedule(
        id: id,
        title: item.entry.title,
        payload: payload,
        scheduledDate: tz.TZDateTime.from(item.at, tz.UTC),
        notificationDetails: const NotificationDetails(
          macOS: DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
            presentBanner: true,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
    for (final id in existing.keys) {
      await plugin.cancel(id: id);
    }
    _lastDay = RecordDay.today;
  }

  static const channel = MethodChannel(
    'com.pyynb.edu.recordmytime/notification_settings',
  );
  static Future<void> refreshHabitDays() async {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await refreshMac();
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    for (final e in await PlanStore.load()) {
      if (e.habit && e.data['reminder'] >= 0) await update(e.id!, e);
    }
  }

  static Future<bool?> update(int localId, PlanEntry? entry) async {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await refreshMac(report: true);
      return true;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return true;
    final e = entry;
    final active =
        e != null &&
        !e.archived &&
        e.data['reminder'] >= 0 &&
        (e.habit || !e.data['done']);
    final rule = active
        ? {
            for (final k in [
              'habit',
              'title',
              'week',
              'start',
              'end',
              'due',
              'reminder',
            ])
              k: e.data[k],
            'intervalDays': e.interval,
            'boundaryHour': RecordDay.hour,
            'skip': e.habit && e.complete(RecordDay.today)
                ? dateKey(RecordDay.today)
                : '',
          }
        : null;
    return channel.invokeMethod<bool>('plannerAlarm', {
      'id': localId,
      'rule': rule == null ? null : jsonEncode(rule),
    });
  }
}
