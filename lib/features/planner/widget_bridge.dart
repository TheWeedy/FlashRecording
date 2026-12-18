import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../utils/local_database.dart';
import 'planner_entry.dart';
import 'dart:io';
import 'package:flutter/services.dart';

class MatrixWidgetBridge {
  static const channel = MethodChannel('recordmytime/matrixWidget');
  static Future<void> refresh() async {
    if (!Platform.isAndroid && !Platform.isMacOS) return;
    try {
      if (Platform.isMacOS) {
        final db = await LocalDatabase.instance.database;
        // Avoid loading check-in history or sending memos into the extension.
        final rows = await db.rawQuery(
          'SELECT k.id, d.body FROM plan_definitions d JOIN plan_keys k ON k.plan_id=d.id',
        );
        final tasks = rows.map(
          (r) => PlanEntry(jsonDecode(r['body'] as String), id: r['id'] as int),
        );
        await channel.invokeMethod<void>(
          'refresh',
          jsonEncode(matrixSnapshot(tasks)),
        );
      } else {
        await channel.invokeMethod<void>('refresh');
      }
    } on PlatformException {
      // The launcher will request its next periodic refresh independently.
    } on MissingPluginException {
      // No launcher host (for example in a widget test).
    } on Exception catch (error) {
      // A snapshot failure must not mark an already committed edit as failed.
      if (!Platform.isMacOS) rethrow;
      debugPrint('Widget refresh: ${error.runtimeType}');
    }
  }
}

List<Map<String, Object>> matrixSnapshot(Iterable<PlanEntry> entries) {
  final groups = List.generate(4, (_) => <PlanEntry>[]);
  for (final task in entries) {
    final q = task.data['q'];
    if (!task.habit &&
        task.data['done'] != true &&
        q is int &&
        q >= 0 &&
        q < 4) {
      groups[q].add(task);
    }
  }
  return [
    for (final group in groups)
      {
        'count': group.length,
        'tasks': [
          for (final task in (group..sort(compareMatrixTasks)).take(6))
            {
              'id': task.id!,
              'title': String.fromCharCodes(task.title.trim().runes.take(80)),
            },
        ],
      },
  ];
}
