import 'dart:convert';
import 'dart:math' show min;

import 'package:pocketbase/pocketbase.dart';

import '../../features/planner/planner_changes.dart';
import '../deleted_record_service.dart';
import '../note_media.dart';
import 'sync_record.dart';
import 'sync_store.dart';

typedef _Write = ({SyncRecord local, SyncRecord? remote});

/// The same reconciliation is used for first pull, preflight and retries.
class SyncExchange {
  SyncExchange(this.pb, this.userId);
  final PocketBase pb;
  final String userId;
  final _store = SyncStore();
  static const collectionName = 'sync_records';
  static const _maxPushBatchSize = 40;
  static const _legacySnapshotEntityType = 'app_state';
  static const _legacySnapshotLocalId = 'full_snapshot';

  Future<void> _finish() async {
    try {
      await _store.finish();
    } finally {
      await PlannerChanges.publish(_store.plans);
    }
  }

  Future<void> pushOne(String type, String id) async {
    try {
      final local = await _store.one(type, id);
      if (local != null) {
        await _single((local: local, remote: null), lookup: true);
      }
    } finally {
      await _finish();
    }
  }

  Future<void> run() async {
    final locals = await _store.load();
    final remotes = await _loadRemoteRecords();
    final writes = <_Write>[];
    try {
      for (final key in {...locals.keys, ...remotes.keys}) {
        final job = await _resolve(locals[key], remotes[key]);
        if (job != null) writes.add(job);
      }
      for (var i = 0; i < writes.length; i += _maxPushBatchSize) {
        await _push(
          writes.sublist(i, min(i + _maxPushBatchSize, writes.length)),
        );
      }
      await NoteMedia.sync(pb, userId);
    } finally {
      // An unrelated failed request must not suppress notifications for a
      // plan which has already been committed to SQLite.
      await _finish();
    }
  }

  Future<_Write?> _resolve(SyncRecord? local, SyncRecord? remote) async {
    switch (SyncRecord.decide(local, remote)) {
      case SyncDecision.unchanged:
        return null;
      case SyncDecision.pull:
        local = await _store.apply(remote!);
      case SyncDecision.push:
        break;
    }
    return local == null ? null : (local: local, remote: remote);
  }

  Future<_Write?> _refresh(_Write job, {bool lookup = false}) async {
    final key = job.local;
    final remote = lookup || job.remote?.recordId != null
        ? await _find(key)
        : job.remote;
    final current = await _store.one(key.entityType, key.localId);
    return _resolve(current, remote);
  }

  Future<void> _push(List<_Write> jobs) async {
    if (jobs.length == 1) return _single(jobs.single);
    final pending = <_Write>[];
    final batch = pb.createBatch();
    final collection = batch.collection(collectionName);
    for (final job in jobs) {
      final refreshed = await _refresh(job);
      if (refreshed == null) continue;
      pending.add(refreshed);
      final body = refreshed.local.body(userId, refreshed.remote);
      final id = refreshed.remote?.recordId;
      if (id == null) {
        collection.create(body: body);
      } else {
        collection.update(id, body: body);
      }
    }
    if (pending.isEmpty) return;
    final List<int> statuses;
    try {
      statuses = [
        for (final result in await batch.send()) result.status.toInt(),
      ];
    } on ClientException {
      for (final job in pending) {
        // Run the same create/update logic as a standalone job. Existing
        // records are rechecked; duplicate creates resolve through _find.
        await _single(job);
      }
      return;
    }
    for (var i = 0; i < pending.length; i++) {
      if (i >= statuses.length || statuses[i] >= 400) {
        await _single(pending[i]);
      }
    }
  }

  Future<void> _single(_Write job, {bool lookup = false}) async {
    final refreshed = await _refresh(job, lookup: lookup);
    if (refreshed == null) return;
    final collection = pb.collection(collectionName);
    final id = refreshed.remote?.recordId;
    final body = refreshed.local.body(userId, refreshed.remote);
    try {
      if (id == null) {
        await collection.create(body: body);
      } else {
        await collection.update(id, body: body);
      }
    } on ClientException catch (error) {
      final conflict = id == null
          ? [400, 409].contains(error.statusCode)
          : error.statusCode == 404;
      if (!conflict) rethrow;
      // One bounded retry; re-evaluate both sides even for duplicate creates.
      final retry = await _refresh(refreshed, lookup: true);
      if (retry == null) return;
      final nextBody = retry.local.body(userId, retry.remote);
      final nextId = retry.remote?.recordId;
      if (nextId != null) {
        await collection.update(nextId, body: nextBody);
      } else if (id != null) {
        await collection.create(body: nextBody);
      } else {
        rethrow;
      }
    }
  }

  Future<SyncRecord?> _find(SyncRecord local) async {
    final filter = pb.filter(
      'owner={:owner} && entity_type={:type} && local_id={:id}',
      {'owner': userId, 'type': local.entityType, 'id': local.localId},
    );
    try {
      final row = await pb.collection(collectionName).getFirstListItem(filter);
      final match = SyncRecord.fromData(row.id, row.data);
      if (match.key != local.key || row.data['owner'] != userId) {
        throw StateError('Unexpected record returned by sync lookup.');
      }
      return match;
    } on ClientException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, SyncRecord>> _loadRemoteRecords() async {
    final rows = await pb
        .collection(collectionName)
        .getFullList(
          filter: pb.filter('owner={:owner} && entity_type!={:media}', {
            'owner': userId,
            'media': NoteMedia.entity,
          }),
          sort: 'entity_type,local_id',
        );
    final records = <String, SyncRecord>{};
    RecordModel? legacySnapshot;

    for (final row in rows) {
      final entityType = '${row.data['entity_type'] ?? ''}';
      final localId = '${row.data['local_id'] ?? ''}';
      if (entityType == _legacySnapshotEntityType &&
          localId == _legacySnapshotLocalId) {
        legacySnapshot = row;
        continue;
      }
      if (!SyncStore.tables.containsKey(entityType) || localId.isEmpty) {
        continue;
      }
      final record = SyncRecord.fromData(row.id, row.data);
      records[record.key] = record;
    }

    if (records.isEmpty && legacySnapshot != null) {
      records.addAll(_recordsFromLegacySnapshot(legacySnapshot));
    }

    return records;
  }

  Map<String, SyncRecord> _recordsFromLegacySnapshot(RecordModel row) {
    final payloadJson = '${row.data['payload_json'] ?? '{}'}';
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map) {
      return const {};
    }
    final snapshot = Map<String, dynamic>.from(decoded);
    final records = <String, SyncRecord>{};
    final sections = {
      DeletedRecordService.entityTimeEvent: 'time_events',
      DeletedRecordService.entityTodoItem: 'todo_items',
      DeletedRecordService.entityNote: 'notes',
    };
    for (final entry in sections.entries) {
      final rows = snapshot[entry.value];
      if (rows is! List) {
        continue;
      }
      for (final rawRow in rows.whereType<Map>()) {
        final payload = Map<String, dynamic>.from(rawRow);
        final id = '${payload['id'] ?? ''}';
        if (id.isEmpty) {
          continue;
        }
        final updatedAt = SyncRecord.timestamp(payload);
        final record = SyncRecord(
          entityType: entry.key,
          localId: id,
          payload: payload,
          updatedAt: updatedAt,
        );
        records[record.key] = record;
      }
    }
    return records;
  }
}
