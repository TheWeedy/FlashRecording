import 'dart:convert';
import '../../utils/app_maintenance.dart';
import '../../utils/local_database.dart';
import '../../utils/deleted_record_service.dart';
import 'planner_schema.dart';
import 'package:sqflite/sqflite.dart';

String dateKey(DateTime d) => d.toIso8601String().substring(0, 10);
DateTime shiftDay(DateTime d, int offset) =>
    DateTime(d.year, d.month, d.day + offset);
const quadrants = ['重要且紧急', '重要不紧急', '不重要但紧急', '不重要不紧急'];
const periods = ['已过期', '最近 7 天', '更远', '无日期', '已完成'];

class PlanEntry {
  PlanEntry(this.data, {this.id, Map<String, dynamic>? original})
    : baseline = original ?? jsonDecode(jsonEncode(data));
  Map<String, dynamic> baseline;
  int? id;
  final Map<String, dynamic> data;
  factory PlanEntry.fresh(bool habit, int q, DateTime today) => PlanEntry({
    'habit': habit,
    'title': '',
    'group': '其他',
    'icon': '🌱',
    'week': [1, 2, 3, 4, 5, 6, 7],
    'goal': 1,
    'start': dateKey(today),
    'end': '',
    'logs': {},
    'askLog': false,
    'q': q,
    'due': '',
    'tag': '',
    'memo': '',
    'steps': [],
    'done': false,
    'pin': false,
    'reminder': -1,
  });
  PlanEntry copy() =>
      PlanEntry(jsonDecode(jsonEncode(data)), id: id, original: baseline);
  bool get habit => data['habit'];
  String get title => data['title'];
  Map get logs => data['logs'];
  int count(DateTime d) => logs[dateKey(d)]?['count'] ?? 0;
  String get taskList => data['list'] ?? '';
  int get priority => data['priority'] ?? 0;
  bool get archived => data['archived'] == true;
  String get unit => data['unit'] ?? '';
  int get interval => (data['intervalDays'] as int? ?? 0).clamp(0, 365);
  int get step => (data['amount'] as int? ?? 1).clamp(1, data['goal'] as int);
  int target(DateTime day) {
    final log = logs[dateKey(day)];
    if (log == null) return data['goal'];
    if (log['target'] != null) return log['target'];
    final legacy = data['legacyGoal'] as int?;
    if (!log.containsKey('unit') && legacy != null && count(day) >= legacy) {
      return legacy;
    }
    return data['goal'];
  }

  bool complete(DateTime d) => count(d) >= target(d);
  String progress(DateTime day) {
    final log = logs[dateKey(day)];
    final suffix = log == null
        ? unit
        : log['unit'] ?? data['legacyUnit'] ?? unit;
    return '${count(day)}/${target(day)}${suffix == '' ? '' : ' $suffix'}';
  }

  int nextCount(DateTime d) => (count(d) + step).clamp(0, target(d));
  bool scheduled(DateTime d) {
    final day = dateKey(d);
    if (day.compareTo(data['start']) < 0 ||
        data['end'] != '' && day.compareTo(data['end']) > 0) {
      return false;
    }
    if (interval < 2) return (data['week'] as List).contains(d.weekday);
    // Calendar dates, not elapsed local hours across DST transitions.
    final start = DateTime.parse(data['start']);
    return DateTime.utc(d.year, d.month, d.day)
                .difference(DateTime.utc(start.year, start.month, start.day))
                .inDays %
            interval ==
        0;
  }

  ({int month, int total, int rate}) summary(DateTime month, DateTime now) {
    var planned = 0, met = 0, total = 0, monthly = 0;
    for (final key in logs.keys) {
      final day = DateTime.tryParse(key);
      if (day != null && !day.isAfter(now) && complete(day)) {
        total++;
        if (day.year == month.year && day.month == month.month) monthly++;
      }
    }
    for (
      var d = DateTime(month.year, month.month);
      d.month == month.month && !d.isAfter(now);
      d = shiftDay(d, 1)
    ) {
      if (!scheduled(d)) continue;
      planned++;
      if (complete(d)) met++;
    }
    return (
      month: monthly,
      total: total,
      rate: planned == 0 ? 0 : (met * 100 / planned).round(),
    );
  }

  int streak(DateTime day) {
    var n = 0;
    var d = day;
    if (!complete(d)) d = shiftDay(d, -1);
    while (dateKey(d).compareTo(data['start']) >= 0) {
      if (scheduled(d)) {
        if (!complete(d)) break;
        n++;
      }
      d = shiftDay(d, -1);
    }
    return n;
  }

  void markTask(bool done, DateTime today) {
    final every = data['repeatDays'] as int? ?? 0;
    final due = DateTime.tryParse(data['due']);
    if (done && every > 0 && due != null) {
      var next = shiftDay(due, every);
      while (dateKey(next).compareTo(dateKey(today)) <= 0) {
        next = shiftDay(next, every);
      }
      data['due'] = dateKey(next);
      data['done'] = false;
      for (final step in data['steps']) {
        step['done'] = false;
      }
    } else {
      data['done'] = done;
    }
  }

  int period(DateTime today) {
    if (data['done']) return 4;
    final due = data['due'] as String;
    if (due.isEmpty) return 3;
    if (due.compareTo(dateKey(today)) < 0) return 0;
    return due.compareTo(dateKey(shiftDay(today, 6))) <= 0 ? 1 : 2;
  }
}

class PlanStore {
  static Future<List<PlanEntry>> load() {
    return AppMaintenance.guardWrite(
      () async => (await LocalDatabase.instance.database).transaction(read),
    );
  }

  static Future<List<PlanEntry>> read(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      'SELECT k.id, d.id AS uid,d.body FROM plan_definitions d JOIN plan_keys k ON k.plan_id=d.id ORDER BY k.id',
    );
    final logs = <String, Map<String, dynamic>>{};
    for (final row in await db.query('plan_checkins')) {
      (logs[row['plan_id'] as String] ??= {})[row['day'] as String] =
          jsonDecode(row['body'] as String);
    }
    return [
      for (final r in rows)
        PlanEntry({
          ...jsonDecode(r['body'] as String),
          'logs': logs[r['uid']] ?? {},
        }, id: r['id'] as int),
    ];
  }

  static Future<void> save(PlanEntry e) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      e.id = await db.transaction((t) => write(t, e));
      e.baseline = jsonDecode(jsonEncode(e.data));
    });
  }

  static Future<int> write(DatabaseExecutor t, PlanEntry e) async {
    final stamp = planTimestamp();
    final String uid;
    final int localId;
    final body = {...e.data}..remove('logs');
    if (e.id == null) {
      if (!e.habit) body['createdAt'] = stamp;
      uid = await newPlanKey(t);
      localId = await t.insert('plan_keys', {'plan_id': uid});
      await t.insert('plan_definitions', {
        'id': uid,
        'body': jsonEncode(body),
        'updated_at': stamp,
      });
    } else {
      localId = e.id!;
      final existing = await t.rawQuery(
        'SELECT k.plan_id,d.body FROM plan_keys k JOIN plan_definitions d ON k.plan_id=d.id WHERE k.id=?',
        [localId],
      );
      if (existing.isEmpty) throw StateError('此计划已被删除，请刷新');
      uid = existing.single['plan_id'] as String;
      final current = jsonDecode(existing.single['body'] as String) as Map;
      bool dirty = false;
      for (final entry in body.entries) {
        if (jsonEncode(entry.value) != jsonEncode(e.baseline[entry.key])) {
          current[entry.key] = entry.value;
          dirty = true;
        }
      }
      if (dirty) {
        await t.update(
          'plan_definitions',
          {'body': jsonEncode(current), 'updated_at': stamp},
          where: 'id=?',
          whereArgs: [uid],
        );
      }
    }
    final before = e.id == null
            ? <String, dynamic>{}
            : e.baseline['logs'] as Map,
        after = e.logs;
    for (final day in {...before.keys, ...after.keys}) {
      if (jsonEncode(before[day]) == jsonEncode(after[day])) continue;
      final key = '$uid:$day';
      if (after[day] == null) {
        await tombstone(t, planCheckins, 'plan_checkins', key, stamp);
      } else {
        await DeletedRecordService().clearDeletion(
          entityType: planCheckins,
          entityId: key,
          executor: t,
        );
        await t.insert('plan_checkins', {
          'id': key,
          'plan_id': uid,
          'day': day,
          'body': jsonEncode(after[day]),
          'updated_at': stamp,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
    return localId;
  }

  static Future<void> tombstone(
    DatabaseExecutor t,
    String kind,
    String table,
    String key,
    String stamp,
  ) async {
    await t.delete(table, where: 'id=?', whereArgs: [key]);
    await DeletedRecordService().recordDeletion(
      entityType: kind,
      entityId: key,
      deletedAt: DateTime.parse(stamp),
      executor: t,
    );
  }

  static Future<void> remove(int id) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      await db.transaction((t) async {
        final keys = await t.query('plan_keys', where: 'id=?', whereArgs: [id]);
        if (keys.isEmpty) return;
        final uid = keys.single['plan_id'] as String, stamp = planTimestamp();
        for (final l in await t.query(
          'plan_checkins',
          columns: ['id'],
          where: 'plan_id=?',
          whereArgs: [uid],
        )) {
          await tombstone(
            t,
            planCheckins,
            'plan_checkins',
            l['id'] as String,
            stamp,
          );
        }
        await tombstone(t, planDefinitions, 'plan_definitions', uid, stamp);
      });
    });
  }
}

int compareMatrixTasks(PlanEntry a, PlanEntry b) {
  if (a.data['done'] != b.data['done']) {
    return a.data['done'] ? 1 : -1;
  }
  if (a.data['pin'] != b.data['pin']) return a.data['pin'] ? -1 : 1;
  final ad = a.data['due'] as String, bd = b.data['due'] as String;
  if (ad.isEmpty != bd.isEmpty) return ad.isEmpty ? 1 : -1;
  final cmp = ad.compareTo(bd);
  return cmp != 0 ? cmp : a.id!.compareTo(b.id!);
}
