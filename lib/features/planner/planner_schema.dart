import 'dart:convert';
import 'package:sqflite/sqflite.dart';

const planDefinitions = 'planner_definition';
const planCheckins = 'planner_checkin';
const planKinds = {planDefinitions, planCheckins};
String planTimestamp() => DateTime.fromMillisecondsSinceEpoch(
  DateTime.now().millisecondsSinceEpoch,
  isUtc: true,
).toIso8601String();

Future<String> newPlanKey(DatabaseExecutor db) async =>
    (await db.rawQuery('SELECT lower(hex(randomblob(16))) AS k')).single['k']
        as String;

Future<void> createPlannerSyncSchema(DatabaseExecutor db) async {
  await db.execute(
    'CREATE TABLE plan_keys (id INTEGER PRIMARY KEY AUTOINCREMENT, plan_id TEXT NOT NULL UNIQUE)',
  );
  await db.execute(
    'CREATE TABLE plan_definitions (id TEXT PRIMARY KEY, body TEXT NOT NULL, updated_at TEXT NOT NULL)',
  );
  await db.execute(
    'CREATE TABLE plan_checkins (id TEXT PRIMARY KEY, plan_id TEXT NOT NULL, day TEXT NOT NULL, body TEXT NOT NULL, updated_at TEXT NOT NULL)',
  );
  await db.execute(
    'CREATE INDEX plan_days_by_parent ON plan_checkins(plan_id)',
  );
  for (final r in await db.query('planner_entries')) {
    final data = jsonDecode(r['body'] as String) as Map,
        logs = data.remove('logs') as Map;
    final uid = await newPlanKey(db), stamp = planTimestamp();
    await db.insert('plan_keys', {'id': r['id'], 'plan_id': uid});
    await db.insert('plan_definitions', {
      'id': uid,
      'body': jsonEncode(data),
      'updated_at': stamp,
    });
    for (final l in logs.entries) {
      await db.insert('plan_checkins', {
        'id': '$uid:${l.key}',
        'plan_id': uid,
        'day': l.key,
        'body': jsonEncode(l.value),
        'updated_at': stamp,
      });
    }
  }
  await db.execute('DROP TABLE planner_entries');
}
