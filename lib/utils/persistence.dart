import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../models/time_event.dart';
import 'app_maintenance.dart';
import 'cloud_sync_service.dart';
import 'deleted_record_service.dart';
import 'local_database.dart';

class PersistenceService {
  static const String _legacyEventsKey = 'events';
  static const String _legacyBackupKey = 'events_legacy_backup';
  static const String _migrationDoneKey = 'events_migration_done';

  final DeletedRecordService _deletedRecordService = DeletedRecordService();

  Future<List<TimeEvent>> loadEvents() {
    return AppMaintenance.guardWrite(() async {
      await _migrateLegacyEventsIfNeeded();

      final db = await LocalDatabase.instance.database;
      final rows = await db.query('time_events', orderBy: 'added_at DESC');

      if (rows.isNotEmpty) {
        return rows
            .map(
              (row) => TimeEvent.fromJson({
                'id': row['id'],
                'hours': row['hours'],
                'minutes': row['minutes'],
                'description': row['description'],
                'note': row['note'],
                'addedAt': row['added_at'],
                'type': row['type'],
                'linkedTodoId': row['linked_todo_id'],
                'linkedTodoTitle': row['linked_todo_title'],
                'recordMode': row['record_mode'],
              }),
            )
            .toList();
      }

      // Once migrated, an empty table means the last event was deleted.
      return [];
    });
  }

  Map<String, Object?> _row(TimeEvent event) => {
    'id': event.id,
    'hours': event.hours,
    'minutes': event.minutes,
    'description': event.description,
    'note': event.note,
    'added_at': event.addedAt.toIso8601String(),
    'updated_at': event.addedAt.toIso8601String(),
    'type': event.type.name,
    'linked_todo_id': event.linkedTodoId,
    'linked_todo_title': event.linkedTodoTitle,
    'record_mode': event.recordMode.name,
  };

  Future<void> addEvent(TimeEvent event) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      await db.transaction((txn) async {
        await txn.insert('time_events', _row(event));
        await _deletedRecordService.clearDeletion(
          entityType: DeletedRecordService.entityTimeEvent,
          entityId: event.id,
          executor: txn,
        );
      });
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> deleteEvents(Set<String> ids) {
    return AppMaintenance.guardWrite(() async {
      if (ids.isEmpty) return;
      final db = await LocalDatabase.instance.database;
      final stamp = DateTime.now().toUtc().toIso8601String();
      const kind = DeletedRecordService.entityTimeEvent;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final id in ids) {
          batch.delete('time_events', where: 'id=?', whereArgs: [id]);
          batch.insert('deleted_records', {
            'record_key': '$kind:$id',
            'entity_type': kind,
            'entity_id': id,
            'deleted_at': stamp,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> _migrateLegacyEventsIfNeeded() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_migrationDoneKey) == true) {
      return;
    }

    final db = await LocalDatabase.instance.database;
    final existingCount = await _queryEventCount(db);
    if (existingCount > 0) {
      await prefs.setBool(_migrationDoneKey, true);
      return;
    }

    final legacyJson = prefs.getString(_legacyEventsKey);
    if (legacyJson == null || legacyJson.trim().isEmpty || legacyJson == '[]') {
      await prefs.setBool(_migrationDoneKey, true);
      return;
    }

    final List<dynamic> jsonList = jsonDecode(legacyJson) as List<dynamic>;
    final legacyEvents = jsonList
        .map((e) => TimeEvent.fromJson(e as Map<String, dynamic>))
        .toList();

    if (legacyEvents.isEmpty) {
      await prefs.setBool(_migrationDoneKey, true);
      return;
    }

    await prefs.setString(_legacyBackupKey, legacyJson);

    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final event in legacyEvents) {
        batch.insert('time_events', _row(event));
      }
      await batch.commit(noResult: true);
    });

    final migratedCount = await _queryEventCount(db);
    if (migratedCount == legacyEvents.length) {
      await prefs.setBool(_migrationDoneKey, true);
    }
  }

  Future<int> _queryEventCount(Database db) async {
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM time_events',
    );
    if (result.isEmpty) {
      return 0;
    }

    final value = result.first['count'];
    if (value is int) {
      return value;
    }

    return int.tryParse('$value') ?? 0;
  }
}
