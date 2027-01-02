import 'dart:io';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/persistence.dart';
import 'package:recordmytime/models/time_event.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'incremental writes preserve synced rows and prevent legacy resurrection',
    () async {
      final dir = await Directory.systemTemp.createTemp('event_inc');
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      await databaseFactory.setDatabasesPath(dir.path);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (_) async => dir.path);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null);
      });
      TimeEvent event(int i) => TimeEvent(
        id: 'e$i',
        hours: 1,
        minutes: 0,
        description: '记录 $i',
        addedAt: DateTime(2026, 12, 16, 9, i),
        type: EventType.study,
      );
      SharedPreferences.setMockInitialValues({
        'events': jsonEncode([
          for (var i = 0; i < 1000; i++) event(i).toJson(),
        ]),
      });
      final service = PersistenceService();
      expect((await service.loadEvents()).length, 1000);
      final db = await LocalDatabase.instance.database;
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      await db.execute(
        "UPDATE time_events SET updated_at='2026-12-16T10:00:00.000Z' WHERE id='e0'",
      );
      await db.execute('CREATE TABLE audit(kind TEXT)');
      for (final kind in ['INSERT', 'DELETE', 'UPDATE']) {
        await db.execute(
          "CREATE TRIGGER audit_$kind AFTER $kind ON time_events BEGIN INSERT INTO audit VALUES('$kind'); END",
        );
      }
      await service.addEvent(event(1000));
      expect(await db.query('audit'), [
        {'kind': 'INSERT'},
      ]);
      await service.deleteEvents({'e1', 'e2'});
      expect((await db.query('audit')).length, 3);
      expect((await db.query('deleted_records')).length, 2);
      expect(
        (await db.query('time_events', where: "id='e0'")).single['updated_at'],
        '2026-12-16T10:00:00.000Z',
      );
      expect((await service.loadEvents()).length, 999);
      await db.delete('time_events');
      expect(await service.loadEvents(), isEmpty);
    },
  );
}
