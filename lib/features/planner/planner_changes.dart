import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../utils/local_database.dart';
import 'planner_entry.dart';
import 'planner_reminders.dart';
import 'widget_bridge.dart';

abstract final class PlannerChanges {
  static final revision = ValueNotifier<int>(0);
  static Future<void> publish(Set<String> affected) async {
    if (affected.isEmpty) return;
    revision.value++;
    await MatrixWidgetBridge.refresh();
    if (Platform.isMacOS) await PlanReminders.refreshMac();
    if (Platform.isAndroid) {
      final db = await LocalDatabase.instance.database,
          entries = {for (final e in await PlanStore.load()) e.id: e};
      for (final uid in affected) {
        final keys = await db.query(
          'plan_keys',
          columns: ['id'],
          where: 'plan_id=?',
          whereArgs: [uid],
        );
        if (keys.isNotEmpty) {
          final id = keys.single['id'] as int;
          await PlanReminders.update(id, entries[id]);
        }
      }
    }
  }
}
