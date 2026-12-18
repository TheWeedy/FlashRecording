import '../../utils/record_day.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'planner_entry.dart';

class PlanReminders {
  static const channel = MethodChannel(
    'com.pyynb.edu.recordmytime/notification_settings',
  );
  static Future<void> refreshHabitDays() async {
    if (!Platform.isAndroid) return;
    for (final e in await PlanStore.load()) {
      if (e.habit && e.data['reminder'] >= 0) await update(e.id!, e);
    }
  }

  static Future<bool?> update(int localId, PlanEntry? entry) async {
    if (!Platform.isAndroid) return true;
    final e = entry;
    final active =
        e != null && e.data['reminder'] >= 0 && (e.habit || !e.data['done']);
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
