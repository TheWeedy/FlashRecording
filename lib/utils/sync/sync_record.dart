import 'dart:convert';

import '../../features/planner/planner_schema.dart';

enum SyncDecision { unchanged, pull, push }

class SyncRecord {
  const SyncRecord({
    required this.entityType,
    required this.localId,
    required this.payload,
    required this.updatedAt,
    this.deletedAt,
    this.recordId,
  });

  final String entityType, localId;
  final String? recordId;
  final Map<String, dynamic> payload;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  String get key => '$entityType:$localId';
  DateTime get changedAt => deletedAt ?? updatedAt;
  bool get isDeleted => deletedAt != null;

  static DateTime timestamp(Map row, [Object? fallback]) =>
      DateTime.tryParse('${row['updated_at']}') ??
      DateTime.tryParse(
        '${fallback ?? row['created_at'] ?? row['added_at']}',
      ) ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  factory SyncRecord.fromData(String id, Map<String, dynamic> data) {
    final decoded = jsonDecode('${data['payload_json'] ?? '{}'}');
    final payload = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
    // Legacy clients sent '' for images/PDF/web before the first extraction.
    if (data['entity_type'] == 'file_item' &&
        payload['kind'] != 'text' &&
        payload['markdown_content'] == '' &&
        payload['markdown_state'] != 'empty') {
      payload['markdown_content'] = null;
    }
    return SyncRecord(
      recordId: id,
      entityType: data['entity_type'],
      localId: data['local_id'],
      payload: payload,
      updatedAt: timestamp(payload, data['updated_at']),
      deletedAt: DateTime.tryParse('${data['deleted_at']}'),
    );
  }

  // PocketBase replaces payload_json as a single string. A missing local
  // file is not a user edit and may never erase the last readable copy.
  Map<String, dynamic> body(String owner, SyncRecord? remote) {
    final data = {...payload};
    if (entityType == 'file_item' &&
        !isDeleted &&
        data['markdown_content'] == null &&
        remote?.payload['markdown_content'] is String) {
      data['markdown_content'] = remote!.payload['markdown_content'];
      if (remote.payload['markdown_state'] == 'empty') {
        data['markdown_state'] = 'empty';
      }
    }
    return {
      'owner': owner,
      'entity_type': entityType,
      'local_id': localId,
      'payload_json': jsonEncode(data),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      'deleted_at': deletedAt?.toUtc().toIso8601String(),
    };
  }

  static SyncDecision decide(SyncRecord? local, SyncRecord? remote) {
    if (local == null) {
      return remote == null ? SyncDecision.unchanged : SyncDecision.pull;
    }
    if (remote == null) return SyncDecision.push;
    if (local.key != remote.key) {
      throw StateError('Inconsistent record identity');
    }
    final time = local.changedAt.compareTo(remote.changedAt);
    // A plan deletion is final. For other entities a deletion wins ties.
    if (local.isDeleted != remote.isDeleted &&
        (local.entityType == planDefinitions || time == 0)) {
      return remote.isDeleted ? SyncDecision.pull : SyncDecision.push;
    }
    if (time != 0) return time > 0 ? SyncDecision.push : SyncDecision.pull;
    if (local.isDeleted) return SyncDecision.unchanged;
    if (local.entityType == 'file_item' &&
        local.payload['markdown_content'] == null &&
        remote.payload['markdown_content'] is String) {
      return SyncDecision.pull;
    }
    final a = jsonEncode(_canonicalJson(local.payload));
    final b = jsonEncode(_canonicalJson(remote.payload));
    if (a == b) return SyncDecision.unchanged;
    return planKinds.contains(local.entityType) && b.compareTo(a) > 0
        ? SyncDecision.pull
        : SyncDecision.push;
  }

  static Object? _canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => '$key').toList()..sort();
      return {for (final key in keys) key: _canonicalJson(value[key])};
    }
    if (value is Iterable) {
      return value.map(_canonicalJson).toList();
    }
    return value;
  }
}
