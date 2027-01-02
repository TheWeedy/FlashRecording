import '../features/planner/widget_bridge.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pocketbase/pocketbase.dart';
import 'package:sqflite/sqflite.dart';

import 'package:flutter/foundation.dart';
import '../features/planner/planner_schema.dart';
import '../features/planner/planner_entry.dart';
import '../features/planner/planner_reminders.dart';
import 'deleted_record_service.dart';
import 'local_database.dart';
import 'managed_file_cleanup.dart';
import 'managed_file_paths.dart';
import 'note_media.dart';
import 'pocketbase_auth_service.dart';
import 'sync_settings_service.dart';

class CloudSyncException implements Exception {
  const CloudSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CloudSyncService {
  CloudSyncService._();

  static final CloudSyncService instance = CloudSyncService._();

  final plannerRevision = ValueNotifier<int>(0);
  static const _collection = 'sync_records';
  static const _legacySnapshotEntityType = 'app_state';
  static const _legacySnapshotLocalId = 'full_snapshot';
  static const _timeEvent = DeletedRecordService.entityTimeEvent;
  static const _todoItem = DeletedRecordService.entityTodoItem;
  static const _note = DeletedRecordService.entityNote;
  static const _fileItem = DeletedRecordService.entityFileItem;
  static const _fileTag = DeletedRecordService.entityFileTag;
  static const _debounceDuration = Duration(seconds: 5);
  static const _minimumSyncInterval = Duration(seconds: 20);
  static const _retryDelay = Duration(seconds: 45);
  static const _maxPushBatchSize = 40;

  static const _entityTables = <String, _TableSpec>{
    planDefinitions: _TableSpec(
      table: 'plan_definitions',
      timestampColumn: 'updated_at',
      orderBy: 'id',
    ),
    planCheckins: _TableSpec(
      table: 'plan_checkins',
      timestampColumn: 'updated_at',
      orderBy: 'id',
    ),
    _timeEvent: _TableSpec(
      table: 'time_events',
      timestampColumn: 'updated_at',
      orderBy: 'added_at DESC',
    ),
    _todoItem: _TableSpec(
      table: 'todo_items',
      timestampColumn: 'updated_at',
      orderBy: 'sort_order ASC, created_at ASC',
    ),
    _note: _TableSpec(
      table: 'notes',
      timestampColumn: 'updated_at',
      orderBy: 'updated_at DESC',
    ),
    _fileItem: _TableSpec(
      table: 'file_items',
      timestampColumn: 'updated_at',
      orderBy: 'updated_at DESC',
    ),
    _fileTag: _TableSpec(
      table: 'file_tags',
      timestampColumn: 'updated_at',
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    ),
  };

  final SyncSettingsService _settingsService = SyncSettingsService();
  final PocketBaseAuthService _authService = PocketBaseAuthService();

  Timer? _debounceTimer;
  Future<bool>? _activeSync;
  bool _pendingSync = false;
  bool _forceNextSync = false;
  bool _maintenance = false;
  bool _maintenanceSnapshotPending = false;
  bool _maintenanceSnapshotForce = false;
  int _maintenanceStartRevision = 0;
  int _inFlightOperations = 0;
  final List<Completer<void>> _idleWaiters = [];
  Future<void> _dirtyMarkChain = Future<void>.value();
  Future<void> _remoteQueue = Future<void>.value();
  int _localChangeGeneration = 0;
  DateTime? _lastAttemptAt;

  Future<T> _serializeRemote<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _remoteQueue = _remoteQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _beginOperation() {
    _inFlightOperations++;
  }

  void _endOperation() {
    _inFlightOperations--;
    if (_inFlightOperations == 0 && _idleWaiters.isNotEmpty) {
      final waiters = List<Completer<void>>.of(_idleWaiters);
      _idleWaiters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.complete();
      }
    }
  }

  Future<void> _waitForIdle() async {
    if (_inFlightOperations == 0) return;
    final waiter = Completer<void>();
    _idleWaiters.add(waiter);
    await waiter.future;
  }

  int get inFlightOperations => _inFlightOperations;

  @visibleForTesting
  Future<void> Function()? debugOnEnterMaintenanceWaiting;

  /// Pauses background sync while the local database/files are replaced.
  /// Waits for queued drains, direct syncAccount calls and best-effort pushes.
  Future<void> enterMaintenance() async {
    _maintenance = true;
    final pendingBefore = _pendingSync;
    final forceBefore = _forceNextSync;
    _debounceTimer?.cancel();
    final active = _activeSync;
    if (active != null || _inFlightOperations > 0) {
      final hook = debugOnEnterMaintenanceWaiting;
      if (hook != null) await hook();
    }
    if (active != null) {
      try {
        await active;
      } catch (_) {}
    }
    await _waitForIdle();
    await _dirtyMarkChain;
    _maintenanceStartRevision = await _settingsService.currentLocalRevision();
    _maintenanceSnapshotPending = pendingBefore || _pendingSync;
    _maintenanceSnapshotForce = forceBefore || _forceNextSync;
    _pendingSync = false;
    _forceNextSync = false;
  }

  /// Successful restore keeps the old behaviour: no stale pending upload of
  /// pre-restore work is scheduled, and the persisted dirty flag left by
  /// pre-restore writers is cleared while writers are still blocked. Aborted
  /// restore preserves the original pending/force triggers and does not clear
  /// dirty state, so dirty local edits still sync later.
  Future<void> leaveMaintenance({required bool aborted}) async {
    if (aborted) {
      await _dirtyMarkChain;
      _maintenance = false;
      _pendingSync = _pendingSync || _maintenanceSnapshotPending;
      _forceNextSync = _forceNextSync || _maintenanceSnapshotForce;
      _maintenanceSnapshotPending = false;
      _maintenanceSnapshotForce = false;
      if (_pendingSync || _forceNextSync) {
        _scheduleDrain(_debounceDuration);
      }
      return;
    }
    await _dirtyMarkChain;
    await _settingsService.clearLocalDirtyIfRevisionUnchanged(
      _maintenanceStartRevision,
    );
    _dirtyMarkChain = Future<void>.value();
    _maintenance = false;
    final hasNewWork = _pendingSync || _forceNextSync;
    _maintenanceSnapshotPending = false;
    _maintenanceSnapshotForce = false;
    if (hasNewWork) {
      _scheduleDrain(_debounceDuration);
    } else {
      _pendingSync = false;
      _forceNextSync = false;
    }
  }

  bool get isInMaintenance => _maintenance;
  bool get isSyncPending => _pendingSync || _forceNextSync;

  void scheduleSync() {
    _localChangeGeneration++;
    final mark = _settingsService.markLocalDirty();
    _dirtyMarkChain = _dirtyMarkChain
        .then((_) => mark)
        .catchError((Object _) {});
    _pendingSync = true;
    // Local edits should upload after the debounce window even if a pull just
    // ran; otherwise the minimum interval makes sync look stalled.
    _forceNextSync = true;
    if (_maintenance) return;
    _scheduleDrain(_debounceDuration);
  }

  Future<void> syncNow({bool force = false, bool throwOnError = false}) async {
    if (_maintenance) return;
    final activeSync = _activeSync;
    if (activeSync != null && !force && !throwOnError) {
      await activeSync.catchError((_) => false);
      return;
    }
    if (_maintenance) return;

    // Passive navigation should not enqueue a trailing full sync.
    final last = _lastAttemptAt;
    if (!force &&
        !throwOnError &&
        last != null &&
        !_forceNextSync &&
        DateTime.now().difference(last) < _minimumSyncInterval) {
      return;
    }
    _pendingSync = true;
    _forceNextSync = _forceNextSync || force;
    _debounceTimer?.cancel();
    await _drainQueue(throwOnError: throwOnError);
  }

  Future<void> pushLocalRecordNow({
    required String entityType,
    required String localId,
  }) async {
    if (_maintenance) return;
    _beginOperation();
    try {
      await _serializeRemote(
        () => _pushLocalRecordNowInternal(
          entityType: entityType,
          localId: localId,
        ),
      );
    } finally {
      _endOperation();
    }
  }

  Future<void> _pushLocalRecordNowInternal({
    required String entityType,
    required String localId,
  }) async {
    try {
      final settings = await _settingsService.load();
      if (!settings.isConfigured) {
        return;
      }

      final session = await _authService.loadSession(settings);
      if (!session.isLoggedIn || session.userId == null) {
        return;
      }

      final localRecords = await _loadLocalRecords();
      final local = localRecords['$entityType:$localId'];
      if (local == null) {
        return;
      }

      final pb = await _authService.createClient(
        settings.serverUrl,
        username: settings.username,
      );
      final remote = await _findRemoteRecord(pb, session.userId!, local);
      if (remote == null ||
          local.changedAt.isAfter(remote.changedAt) ||
          local.changedAt.isAtSameMomentAs(remote.changedAt) &&
              !_recordsHaveSameContent(local, remote)) {
        await _pushRecordWithConflictRecovery(
          pb,
          session.userId!,
          _PushJob(local, remote: remote),
        );
      }
    } catch (_) {
      // The queued sync remains dirty and will retry; this best-effort path
      // keeps recent note edits from waiting behind unrelated sync work.
    }
  }

  void _scheduleDrain(Duration delay) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () {
      if (_maintenance) return;
      unawaited(_drainQueue());
    });
  }

  Future<void> _drainQueue({bool throwOnError = false}) async {
    if (_maintenance) return;
    if (_activeSync != null) {
      try {
        await _activeSync;
      } catch (_) {
        if (throwOnError) {
          rethrow;
        }
      }
      // Maintenance may have started while waiting for the previous sync.
      if (_maintenance) return;
      if (!_pendingSync && !_forceNextSync) {
        return;
      }
    }

    if (_maintenance) return;
    if (!_pendingSync && !_forceNextSync) {
      return;
    }

    final force = _forceNextSync;
    final lastAttemptAt = _lastAttemptAt;
    if (!force && lastAttemptAt != null) {
      final elapsed = DateTime.now().difference(lastAttemptAt);
      if (elapsed < _minimumSyncInterval) {
        _scheduleDrain(_minimumSyncInterval - elapsed);
        return;
      }
    }

    _pendingSync = false;
    _forceNextSync = false;
    _lastAttemptAt = DateTime.now();

    final activeSync = _runSingleSync(throwOnError: throwOnError);
    _activeSync = activeSync;
    var succeeded = false;
    Object? syncError;
    StackTrace? syncStackTrace;
    try {
      succeeded = await activeSync;
    } catch (error, stackTrace) {
      syncError = error;
      syncStackTrace = stackTrace;
    } finally {
      _activeSync = null;
    }

    if (_pendingSync || _forceNextSync) {
      _scheduleDrain(_debounceDuration);
    } else if (!succeeded && await _settingsService.isLocalDirty()) {
      _pendingSync = true;
      _scheduleDrain(_retryDelay);
    }

    if (syncError != null) {
      Error.throwWithStackTrace(syncError, syncStackTrace!);
    }
  }

  Future<bool> _runSingleSync({required bool throwOnError}) async {
    try {
      final settings = await _settingsService.load();
      if (!settings.isConfigured) {
        return true;
      }

      final session = await _authService.loadSession(settings);
      if (!session.isLoggedIn || session.userId == null) {
        return true;
      }

      final pb = await _authService.createClient(
        settings.serverUrl,
        username: settings.username,
      );
      await syncAccount(pb, session.userId!);
      return true;
    } on ClientException catch (error) {
      final mapped = _mapClientException(error);
      if (throwOnError) {
        throw mapped;
      }
      return false;
    } on CloudSyncException {
      if (throwOnError) {
        rethrow;
      }
      return false;
    } catch (error) {
      if (throwOnError) {
        throw CloudSyncException('Sync failed: $error');
      }
      return false;
    }
  }

  Future<void> syncAccount(PocketBase pb, String userId) async {
    if (_maintenance) return;
    _beginOperation();
    try {
      await _serializeRemote(() => _syncAccountInternal(pb, userId));
    } finally {
      _endOperation();
    }
  }

  Future<void> _syncAccountInternal(PocketBase pb, String userId) async {
    await _dirtyMarkChain;
    final generationAtStart = _localChangeGeneration;
    final revisionAtStart = await _settingsService.currentLocalRevision();
    final localRecords = await _loadLocalRecords();
    final remoteRecords = await _loadRemoteRecords(pb, userId);
    final affected = <String>{};
    final keys = <String>{...localRecords.keys, ...remoteRecords.keys};
    final recordsToPush = <_PushJob>[];
    var changedLocal = false;

    for (final key in keys) {
      final local = localRecords[key];
      final remote = remoteRecords[key];
      if (remote != null && planKinds.contains(remote.entityType)) {
        // A deleted plan is final. A check-in never recreates its parent.
        if (remote.entityType == planDefinitions &&
            local?.deletedAt != null &&
            !remote.isDeleted) {
          recordsToPush.add(_PushJob(local!, remote: remote));
          continue;
        }
        if (remote.entityType == planDefinitions &&
            remote.isDeleted &&
            local?.deletedAt == null) {
          if (await _applyRemoteRecord(remote)) {
            affected.add(remote.localId);
            changedLocal = true;
          } else {
            await _queueLocalWinner(remote, recordsToPush);
          }
          continue;
        }
      }
      if (local == null && remote == null) {
        continue;
      }

      if (remote == null) {
        recordsToPush.add(_PushJob(local!));
        continue;
      }

      if (local == null) {
        if (await _applyRemoteRecord(remote)) {
          if (planKinds.contains(remote.entityType)) {
            affected.add(remote.localId.split(":").first);
          }
          changedLocal = true;
        } else {
          await _queueLocalWinner(remote, recordsToPush);
        }
        continue;
      }

      final localChangedAt = local.changedAt;
      final remoteChangedAt = remote.changedAt;
      if (localChangedAt.isAfter(remoteChangedAt)) {
        recordsToPush.add(_PushJob(local, remote: remote));
      } else if (remoteChangedAt.isAfter(localChangedAt)) {
        if (await _applyRemoteRecord(remote)) {
          if (planKinds.contains(remote.entityType)) {
            affected.add(remote.localId.split(":").first);
          }
          changedLocal = true;
        } else {
          await _queueLocalWinner(remote, recordsToPush);
        }
      } else if (!_recordsHaveSameContent(local, remote)) {
        if (planKinds.contains(remote.entityType) &&
            _preferPlannerRemote(local, remote)) {
          if (await _applyRemoteRecord(remote)) {
            affected.add(remote.localId.split(':').first);
            changedLocal = true;
          } else {
            await _queueLocalWinner(remote, recordsToPush);
          }
        } else {
          recordsToPush.add(_PushJob(local, remote: remote));
        }
      }
    }

    if (affected.isNotEmpty) {
      plannerRevision.value++;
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
    final changedRemote = recordsToPush.isNotEmpty;
    if (changedRemote) {
      await _pushRecords(pb, userId, recordsToPush);
    }

    await NoteMedia.sync(pb, userId);
    if (changedLocal) {
      await _normalizeTodoSortOrder();
    }
    if (changedLocal ||
        changedRemote ||
        await _settingsService.isLocalDirty()) {
      // If a local edit scheduled new work while this sync was in flight, keep
      // the persisted dirty flag so failure retry and the next drain still run.
      // The revision check is also enforced atomically in SharedPreferences so
      // an edit arriving around this clear cannot be marked as synced.
      if (!_pendingSync &&
          !_forceNextSync &&
          _localChangeGeneration == generationAtStart &&
          await _settingsService.currentLocalRevision() == revisionAtStart) {
        await _settingsService.clearLocalDirtyIfRevisionUnchanged(
          revisionAtStart,
        );
      }
    }
  }

  Future<void> _queueLocalWinner(
    _RemoteSyncRecord remote,
    List<_PushJob> recordsToPush,
  ) async {
    final current = await _loadLocalRecord(remote.entityType, remote.localId);
    if (current != null) {
      recordsToPush.add(_PushJob(current, remote: remote));
    }
  }

  Future<_SyncRecord?> _loadLocalRecord(
    String entityType,
    String localId,
  ) async {
    final spec = _entityTables[entityType];
    if (spec == null) return null;
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      spec.table,
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    _SyncRecord? record;
    if (rows.isNotEmpty) {
      final row = rows.first;
      final tags = entityType == _fileItem
          ? await db
                .query(
                  'file_item_tags',
                  columns: ['tag_id'],
                  where: 'file_item_id = ?',
                  whereArgs: [localId],
                  orderBy: 'tag_id ASC',
                )
                .then((value) => [for (final r in value) '${r['tag_id']}'])
          : const <String>[];
      final payload = await _payloadForRow(
        tags: tags,
        entityType: entityType,
        row: row,
      );
      final updatedAt = _parseDate(
        row[spec.timestampColumn],
        fallback: _fallbackRowTimestamp(row),
      );
      record = _SyncRecord(
        entityType: entityType,
        localId: localId,
        payload: payload,
        updatedAt: updatedAt,
      );
    }
    final tomb = await db.query(
      'deleted_records',
      where: 'record_key = ?',
      whereArgs: ['$entityType:$localId'],
      limit: 1,
    );
    if (tomb.isNotEmpty) {
      final deletedAt = _parseDate(tomb.first['deleted_at']);
      final deleted = _SyncRecord(
        entityType: entityType,
        localId: localId,
        payload: const {},
        updatedAt: deletedAt,
        deletedAt: deletedAt,
      );
      if (record == null || deleted.changedAt.isAfter(record.changedAt)) {
        record = deleted;
      }
    }
    return record;
  }

  Future<Map<String, _SyncRecord>> _loadLocalRecords() async {
    final db = await LocalDatabase.instance.database;
    final records = <String, _SyncRecord>{};

    final tags = <String, List<String>>{};
    for (final row in await db.query(
      'file_item_tags',
      columns: ['file_item_id', 'tag_id'],
      orderBy: 'tag_id ASC',
    )) {
      (tags[row['file_item_id'] as String] ??= []).add(row['tag_id'] as String);
    }
    for (final entry in _entityTables.entries) {
      final rows = await db.query(
        entry.value.table,
        orderBy: entry.value.orderBy,
      );
      for (final row in rows) {
        final id = '${row['id'] ?? ''}';
        if (id.isEmpty) {
          continue;
        }
        final payload = await _payloadForRow(
          tags: tags[id] ?? const [],
          entityType: entry.key,
          row: row,
        );
        final updatedAt = _parseDate(
          row[entry.value.timestampColumn],
          fallback: _fallbackRowTimestamp(row),
        );
        final record = _SyncRecord(
          entityType: entry.key,
          localId: id,
          payload: payload,
          updatedAt: updatedAt,
        );
        records[record.key] = record;
      }
    }

    final deletedRows = await db.query('deleted_records');
    for (final row in deletedRows) {
      final entityType = '${row['entity_type'] ?? ''}';
      final entityId = '${row['entity_id'] ?? ''}';
      if (!_entityTables.containsKey(entityType) || entityId.isEmpty) {
        continue;
      }
      final deletedAt = _parseDate(row['deleted_at']);
      final record = _SyncRecord(
        entityType: entityType,
        localId: entityId,
        payload: const {},
        updatedAt: deletedAt,
        deletedAt: deletedAt,
      );
      final existing = records[record.key];
      if (existing == null || record.changedAt.isAfter(existing.changedAt)) {
        records[record.key] = record;
      }
    }

    return records;
  }

  Future<Map<String, dynamic>> _payloadForRow({
    required List<String> tags,
    required String entityType,
    required Map<String, Object?> row,
  }) async {
    final payload = _normalizeRow(row);
    if (entityType == _fileItem) {
      final markdownContent = await _readFileItemMarkdownContent(row);
      payload['local_path'] = '';
      payload['markdown_path'] = '';
      payload['tag_ids'] = tags;
      payload['markdown_content'] = markdownContent;
    }
    return payload;
  }

  Future<String?> _readFileItemMarkdownContent(Map<String, Object?> row) async {
    final basePath = await ManagedFilePaths.basePath();
    final markdownPath = ManagedFilePaths.resolve(
      '${row['markdown_path'] ?? ''}',
      basePath,
    );
    final localPath = ManagedFilePaths.resolve(
      '${row['local_path'] ?? ''}',
      basePath,
    );
    final kind = '${row['kind'] ?? ''}'.trim();
    final candidates = <String>[
      if (markdownPath.isNotEmpty) markdownPath,
      if (kind == 'text' && localPath.isNotEmpty && localPath != markdownPath)
        localPath,
    ];
    if (candidates.isEmpty) return null;
    for (final path in candidates) {
      try {
        final file = File(path);
        if (await file.exists()) {
          return await file.readAsString();
        }
      } catch (_) {
        // Unreadable local files send null (no content provided) rather than
        // an empty string that would erase the remote copy.
      }
    }
    return null;
  }

  Future<Map<String, _RemoteSyncRecord>> _loadRemoteRecords(
    PocketBase pb,
    String userId,
  ) async {
    final rows = await pb
        .collection(_collection)
        .getFullList(
          filter: 'owner = "$userId" && entity_type != "${NoteMedia.entity}"',
          sort: 'entity_type,local_id',
        );
    final records = <String, _RemoteSyncRecord>{};
    RecordModel? legacySnapshot;

    for (final row in rows) {
      final entityType = '${row.data['entity_type'] ?? ''}';
      final localId = '${row.data['local_id'] ?? ''}';
      if (entityType == _legacySnapshotEntityType &&
          localId == _legacySnapshotLocalId) {
        legacySnapshot = row;
        continue;
      }
      if (!_entityTables.containsKey(entityType) || localId.isEmpty) {
        continue;
      }
      final record = _RemoteSyncRecord.fromRecord(row);
      records[record.key] = record;
    }

    if (records.isEmpty && legacySnapshot != null) {
      records.addAll(_recordsFromLegacySnapshot(legacySnapshot));
    }

    return records;
  }

  Map<String, _RemoteSyncRecord> _recordsFromLegacySnapshot(RecordModel row) {
    final payloadJson = '${row.data['payload_json'] ?? '{}'}';
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map) {
      return const {};
    }
    final snapshot = Map<String, dynamic>.from(decoded);
    final records = <String, _RemoteSyncRecord>{};
    final sections = {
      _timeEvent: 'time_events',
      _todoItem: 'todo_items',
      _note: 'notes',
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
        final updatedAt = _parseDate(
          payload['updated_at'],
          fallback: _fallbackRowTimestamp(payload),
        );
        final record = _RemoteSyncRecord(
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

  Future<void> _pushRecords(
    PocketBase pb,
    String userId,
    List<_PushJob> jobs,
  ) async {
    for (var start = 0; start < jobs.length; start += _maxPushBatchSize) {
      final end = (start + _maxPushBatchSize).clamp(0, jobs.length);
      final batchJobs = jobs.sublist(start, end);
      await _pushBatch(pb, userId, batchJobs);
    }
  }

  Future<void> _pushBatch(
    PocketBase pb,
    String userId,
    List<_PushJob> jobs,
  ) async {
    if (jobs.isEmpty) {
      return;
    }
    if (jobs.length == 1) {
      await _pushRecordWithConflictRecovery(pb, userId, jobs.single);
      return;
    }

    final refreshed = <_PushJob>[];
    for (final job in jobs) {
      final latest = await _loadLocalRecord(
        job.local.entityType,
        job.local.localId,
      );
      var candidate = latest != null
          ? _PushJob(latest, remote: job.remote)
          : job;
      if (candidate.remote?.recordId != null) {
        final latestRemote = await _findRemoteRecord(
          pb,
          userId,
          candidate.local,
        );
        if (latestRemote != null) {
          if (latestRemote.changedAt.isAfter(candidate.local.changedAt)) {
            final applied = await _applyRemoteRecord(latestRemote);
            if (!applied) {
              final current = await _loadLocalRecord(
                latestRemote.entityType,
                latestRemote.localId,
              );
              if (current != null) {
                refreshed.add(_PushJob(current, remote: latestRemote));
              }
            }
            continue;
          }
          candidate = _PushJob(candidate.local, remote: latestRemote);
        }
      }
      refreshed.add(candidate);
    }
    if (refreshed.isEmpty) return;
    final batch = pb.createBatch();
    final collection = batch.collection(_collection);
    for (final job in refreshed) {
      final body = _remoteBody(userId, job.local);
      final recordId = job.remote?.recordId;
      if (recordId == null) {
        collection.create(body: body);
      } else {
        collection.update(recordId, body: body);
      }
    }

    try {
      final results = await batch.send();
      for (
        var index = 0;
        index < results.length && index < refreshed.length;
        index++
      ) {
        final status = results[index].status.toInt();
        if (status >= 400) {
          await _pushRecordWithConflictRecovery(pb, userId, refreshed[index]);
        }
      }
    } on ClientException {
      for (final job in refreshed) {
        await _pushRecordWithConflictRecovery(pb, userId, job);
      }
    }
  }

  Future<void> _pushRecordWithConflictRecovery(
    PocketBase pb,
    String userId,
    _PushJob job,
  ) async {
    final latest = await _loadLocalRecord(
      job.local.entityType,
      job.local.localId,
    );
    final effective =
        latest != null && !latest.changedAt.isBefore(job.local.changedAt)
        ? _PushJob(latest, remote: job.remote)
        : job;
    var local = effective.local;
    var remote = effective.remote;
    if (remote?.recordId != null) {
      final latestRemote = await _findRemoteRecord(pb, userId, local);
      if (latestRemote != null) {
        if (latestRemote.changedAt.isAfter(local.changedAt)) {
          final applied = await _applyRemoteRecord(latestRemote);
          if (applied) return;
          final current = await _loadLocalRecord(
            latestRemote.entityType,
            latestRemote.localId,
          );
          if (current == null ||
              !current.changedAt.isAfter(latestRemote.changedAt)) {
            return;
          }
          local = current;
          remote = latestRemote;
        } else {
          remote = latestRemote;
        }
      }
    }
    try {
      await _pushRecord(pb, userId, local, remote: remote);
    } on ClientException catch (error) {
      if (remote?.recordId != null && error.statusCode == 404) {
        await _pushRecord(pb, userId, local);
        return;
      }
      if (!_isLikelyCreateConflict(error)) {
        rethrow;
      }
      final foundRemote = await _findRemoteRecord(pb, userId, local);
      if (foundRemote == null) {
        rethrow;
      }
      if (local.changedAt.isAfter(foundRemote.changedAt)) {
        await _pushRecord(pb, userId, local, remote: foundRemote);
      }
    }
  }

  Future<void> _pushRecord(
    PocketBase pb,
    String userId,
    _SyncRecord local, {
    _RemoteSyncRecord? remote,
  }) async {
    final body = _remoteBody(userId, local);
    if (remote?.recordId == null) {
      await pb.collection(_collection).create(body: body);
    } else {
      await pb.collection(_collection).update(remote!.recordId!, body: body);
    }
  }

  Map<String, dynamic> _remoteBody(String userId, _SyncRecord local) {
    final deletedAt = local.deletedAt == null
        ? null
        : _remoteDateString(local.deletedAt!);
    return <String, dynamic>{
      'owner': userId,
      'entity_type': local.entityType,
      'local_id': local.localId,
      'payload_json': jsonEncode(local.payload),
      'updated_at': _remoteDateString(local.updatedAt),
      'deleted_at': deletedAt,
    };
  }

  String _remoteDateString(DateTime value) => value.toUtc().toIso8601String();

  bool _recordsHaveSameContent(_SyncRecord local, _SyncRecord remote) {
    if ((local.deletedAt == null) != (remote.deletedAt == null)) {
      return false;
    }
    return jsonEncode(_canonicalJson(local.payload)) ==
        jsonEncode(_canonicalJson(remote.payload));
  }

  bool _preferPlannerRemote(_SyncRecord local, _RemoteSyncRecord remote) {
    if ((local.deletedAt != null) != remote.isDeleted) return remote.isDeleted;
    return jsonEncode(
          _canonicalJson(remote.payload),
        ).compareTo(jsonEncode(_canonicalJson(local.payload))) >
        0;
  }

  Object? _canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => '$key').toList()..sort();
      return {for (final key in keys) key: _canonicalJson(value[key])};
    }
    if (value is Iterable) {
      return value.map(_canonicalJson).toList();
    }
    return value;
  }

  Future<_RemoteSyncRecord?> _findRemoteRecord(
    PocketBase pb,
    String userId,
    _SyncRecord local,
  ) async {
    final filter =
        'owner = "${_escapePocketBaseFilterValue(userId)}" && '
        'entity_type = "${_escapePocketBaseFilterValue(local.entityType)}" && '
        'local_id = "${_escapePocketBaseFilterValue(local.localId)}"';
    try {
      final row = await pb.collection(_collection).getFirstListItem(filter);
      return _RemoteSyncRecord.fromRecord(row);
    } on ClientException catch (error) {
      if (error.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  bool _isLikelyCreateConflict(ClientException error) {
    if (error.statusCode != 400 && error.statusCode != 409) {
      return false;
    }
    final message = _extractMessage(error).toLowerCase();
    return message.contains('unique') ||
        message.contains('already') ||
        message.contains('exists') ||
        message.contains('conflict') ||
        message.contains('duplicate');
  }

  String _escapePocketBaseFilterValue(String value) {
    return value.replaceAll('\\', r'\\').replaceAll('"', r'\"');
  }

  Future<bool> _applyRemoteRecord(_RemoteSyncRecord remote) async {
    final spec = _entityTables[remote.entityType];
    if (spec == null) return false;
    final db = await LocalDatabase.instance.database;
    final basePath = await ManagedFilePaths.basePath();
    String? createdFileAbsolute;
    var committed = false;
    try {
      final outcome = await db.transaction((txn) async {
        if (await _shouldKeepLocalDuringApply(txn, remote, spec)) {
          return const _ApplyOutcome.applied(false);
        }
        if (remote.isDeleted) {
          return _applyRemoteDelete(txn, remote);
        }
        return _applyRemoteUpsert(
          txn,
          remote,
          basePath,
          onFileCreated: (path) => createdFileAbsolute = path,
        );
      });
      if (!outcome.applied) {
        return false;
      }
      committed = true;
      if (outcome.cleanupQueued) {
        try {
          await ManagedFileCleanup.drain();
        } catch (_) {
          // Cleanup stays queued for retry; the DB commit already succeeded.
        }
      }
      return true;
    } catch (_) {
      final created = createdFileAbsolute;
      if (!committed && created != null) {
        try {
          final file = File(created);
          if (await file.exists()) await file.delete();
        } catch (_) {
          // Best effort cleanup of the unpublished file.
        }
      }
      rethrow;
    }
  }

  Future<bool> _shouldKeepLocalDuringApply(
    Transaction txn,
    _RemoteSyncRecord remote,
    _TableSpec spec,
  ) async {
    final rows = await txn.query(
      spec.table,
      where: 'id = ?',
      whereArgs: [remote.localId],
      limit: 1,
    );
    final tomb = await txn.query(
      'deleted_records',
      where: 'record_key = ?',
      whereArgs: [remote.key],
      limit: 1,
    );
    DateTime? localChangedAt;
    var hasTombstone = false;
    if (rows.isNotEmpty) {
      localChangedAt = _parseDate(
        rows.first[spec.timestampColumn],
        fallback: _fallbackRowTimestamp(rows.first),
      );
    }
    if (tomb.isNotEmpty) {
      final deletedAt = _parseDate(tomb.first['deleted_at']);
      hasTombstone = true;
      if (localChangedAt == null || deletedAt.isAfter(localChangedAt)) {
        localChangedAt = deletedAt;
      } else {
        hasTombstone = false;
      }
    }
    if (remote.entityType == planDefinitions &&
        hasTombstone &&
        !remote.isDeleted) {
      return true;
    }
    if (remote.entityType == planDefinitions && remote.isDeleted) {
      return false;
    }
    if (localChangedAt == null) return false;
    return !localChangedAt.isBefore(remote.changedAt);
  }

  Future<_ApplyOutcome> _applyRemoteDelete(
    Transaction txn,
    _RemoteSyncRecord remote,
  ) async {
    final spec = _entityTables[remote.entityType];
    if (spec == null) {
      return const _ApplyOutcome.applied(false);
    }
    if (remote.entityType == _fileItem) {
      final existing = await txn.query(
        'file_items',
        columns: ['local_path', 'markdown_path'],
        where: 'id = ?',
        whereArgs: [remote.localId],
        limit: 1,
      );
      final paths = <String>[];
      if (existing.isNotEmpty) {
        final local = '${existing.first['local_path'] ?? ''}';
        final markdown = '${existing.first['markdown_path'] ?? ''}';
        if (local.isNotEmpty) paths.add(local);
        if (markdown.isNotEmpty && markdown != local) paths.add(markdown);
      }
      if (paths.isNotEmpty) {
        await ManagedFileCleanup.enqueue(
          txn,
          paths,
          timestamp: DateTime.now().toUtc().toIso8601String(),
        );
      }
      await txn.delete(
        'file_item_tags',
        where: 'file_item_id = ?',
        whereArgs: [remote.localId],
      );
    } else if (remote.entityType == _fileTag) {
      await txn.delete(
        'file_item_tags',
        where: 'tag_id = ?',
        whereArgs: [remote.localId],
      );
    }
    await txn.delete(spec.table, where: 'id = ?', whereArgs: [remote.localId]);
    await DeletedRecordService().recordDeletion(
      entityType: remote.entityType,
      entityId: remote.localId,
      deletedAt: remote.deletedAt,
      executor: txn,
    );
    return _ApplyOutcome.applied(
      true,
      cleanupQueued: remote.entityType == _fileItem,
    );
  }

  Future<_ApplyOutcome> _applyRemoteUpsert(
    Transaction txn,
    _RemoteSyncRecord remote,
    String basePath, {
    void Function(String absolute)? onFileCreated,
  }) async {
    final spec = _entityTables[remote.entityType];
    if (spec == null) {
      return const _ApplyOutcome.applied(false);
    }
    final payload = Map<String, dynamic>.from(remote.payload);
    if (planKinds.contains(remote.entityType)) {
      payload['id'] = remote.localId;
      if (remote.entityType == planDefinitions) {
        await txn.insert('plan_keys', {
          'plan_id': remote.localId,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      } else {
        if (remote.localId != '${payload["plan_id"]}:${payload["day"]}') {
          throw const FormatException('打卡记录标识不匹配');
        }
      }
    }
    final tagIds = payload.remove('tag_ids');
    final markdownContent = payload.remove('markdown_content');
    await DeletedRecordService().clearDeletion(
      entityType: remote.entityType,
      entityId: remote.localId,
      executor: txn,
    );

    String? createdAbsolute;
    var cleanupQueued = false;
    if (remote.entityType == _fileItem) {
      final existing = await txn.query(
        'file_items',
        columns: ['local_path', 'markdown_path'],
        where: 'id = ?',
        whereArgs: [remote.localId],
        limit: 1,
      );
      final existingLocalPath = existing.isNotEmpty
          ? '${existing.first['local_path'] ?? ''}'
          : '';
      final existingMarkdownPath = existing.isNotEmpty
          ? '${existing.first['markdown_path'] ?? ''}'
          : '';
      payload['local_path'] = existingLocalPath;
      payload['markdown_path'] = existingMarkdownPath;
      if (markdownContent is String) {
        final kind = '${payload['kind'] ?? ''}';
        final written = await _writeSyncedFileItemMarkdown(
          localId: remote.localId,
          kind: kind,
          existingMarkdownPath: existingMarkdownPath,
          content: markdownContent,
          basePath: basePath,
        );
        createdAbsolute = written.absolutePath;
        onFileCreated?.call(createdAbsolute);
        payload['markdown_path'] = written.storedPath;
        if (kind == 'text' &&
            (existingLocalPath.isEmpty ||
                existingLocalPath == existingMarkdownPath)) {
          payload['local_path'] = written.storedPath;
        }
        if ((payload['size_bytes'] as Object?) == null ||
            '${payload['size_bytes']}'.isEmpty ||
            '${payload['size_bytes']}' == '0') {
          payload['size_bytes'] = await File(written.absolutePath).length();
        }
        if (existingMarkdownPath.isNotEmpty &&
            existingMarkdownPath != written.storedPath) {
          await ManagedFileCleanup.enqueue(txn, [
            existingMarkdownPath,
          ], timestamp: DateTime.now().toUtc().toIso8601String());
          cleanupQueued = true;
        }
      }
      final columns = await _tableColumns(txn, spec.table);
      payload.removeWhere((key, _) => !columns.contains(key));
    } else if (remote.entityType == _todoItem) {
      final columns = await _tableColumns(txn, spec.table);
      payload.removeWhere((key, _) => !columns.contains(key));
    }

    await txn.insert(
      spec.table,
      payload,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    if (remote.entityType == _fileItem && tagIds is List) {
      await txn.delete(
        'file_item_tags',
        where: 'file_item_id = ?',
        whereArgs: [remote.localId],
      );
      final batch = txn.batch();
      for (final tagId in tagIds) {
        batch.insert('file_item_tags', {
          'file_item_id': remote.localId,
          'tag_id': '$tagId',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    }
    return _ApplyOutcome.applied(true, cleanupQueued: cleanupQueued);
  }

  Future<Set<String>> _tableColumns(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {
      for (final row in rows)
        if (row['name'] is String) row['name'] as String,
    };
  }

  Future<_WrittenMarkdown> _writeSyncedFileItemMarkdown({
    required String localId,
    required String kind,
    required String existingMarkdownPath,
    required String content,
    required String basePath,
  }) async {
    final knowledgeRoot = p.normalize(
      p.join(basePath, ManagedFilePaths.knowledgeDirName),
    );
    String? directoryPath;
    if (existingMarkdownPath.trim().isNotEmpty) {
      final existingAbsolute = ManagedFilePaths.resolve(
        existingMarkdownPath.trim(),
        basePath,
      );
      if (p.isWithin(knowledgeRoot, p.normalize(existingAbsolute))) {
        directoryPath = p.dirname(existingAbsolute);
      }
    }
    directoryPath ??= p.join(knowledgeRoot, _markdownDirectoryForKind(kind));
    final directory = Directory(directoryPath);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final unique = DateTime.now().microsecondsSinceEpoch;
    final file = File(p.join(directory.path, '$localId-$unique.md'));
    await file.writeAsString(content, flush: true);
    return _WrittenMarkdown(
      absolutePath: file.path,
      storedPath: ManagedFilePaths.encode(file.path, basePath),
    );
  }

  String _markdownDirectoryForKind(String kind) {
    if (kind == 'web') {
      return 'web_markdown';
    }
    return 'text';
  }

  Future<void> _normalizeTodoSortOrder() async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'todo_items',
      columns: ['id'],
      orderBy: 'sort_order ASC, is_system DESC, created_at ASC',
    );
    final batch = db.batch();
    for (var index = 0; index < rows.length; index++) {
      batch.update(
        'todo_items',
        {'sort_order': index},
        where: 'id = ?',
        whereArgs: [rows[index]['id']],
      );
    }
    await batch.commit(noResult: true);
  }

  Map<String, dynamic> _normalizeRow(Map<String, Object?> row) {
    return {for (final entry in row.entries) entry.key: entry.value};
  }

  DateTime _fallbackRowTimestamp(Map<dynamic, dynamic> row) {
    return _parseDate(row['created_at'] ?? row['added_at']);
  }

  DateTime _parseDate(Object? value, {DateTime? fallback}) {
    final parsed = DateTime.tryParse('${value ?? ''}');
    if (parsed != null) {
      return parsed;
    }
    return fallback ?? DateTime.fromMillisecondsSinceEpoch(0);
  }

  CloudSyncException _mapClientException(ClientException error) {
    final message = _extractMessage(error).toLowerCase();
    if (error.statusCode == 0) {
      return const CloudSyncException(
        'Could not reach the sync server. Check the network and URL.',
      );
    }
    if (error.statusCode == 404 && message.contains(_collection)) {
      return const CloudSyncException(
        'The sync_records collection is missing on the server.',
      );
    }
    if (error.statusCode == 400 && message.contains(_collection)) {
      return const CloudSyncException(
        'The sync_records schema is incomplete. Check owner, entity_type, local_id, payload_json, updated_at, and deleted_at.',
      );
    }
    if (message.isNotEmpty) {
      return CloudSyncException(message);
    }
    return CloudSyncException('Sync failed (${error.statusCode})');
  }

  String _extractMessage(ClientException error) {
    final response = error.response;
    if (response.isEmpty) {
      return '';
    }
    final topLevel = response['message'];
    if (topLevel is String && topLevel.trim().isNotEmpty) {
      return topLevel.trim();
    }
    final data = response['data'];
    if (data is Map) {
      for (final entry in data.values) {
        if (entry is Map && entry['message'] is String) {
          final message = (entry['message'] as String).trim();
          if (message.isNotEmpty) {
            return message;
          }
        }
      }
    }
    return '';
  }
}

class _TableSpec {
  const _TableSpec({
    required this.table,
    required this.timestampColumn,
    required this.orderBy,
  });

  final String table;
  final String timestampColumn;
  final String orderBy;
}

class _SyncRecord {
  const _SyncRecord({
    required this.entityType,
    required this.localId,
    required this.payload,
    required this.updatedAt,
    this.deletedAt,
  });

  final String entityType;
  final String localId;
  final Map<String, dynamic> payload;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  String get key => '$entityType:$localId';
  DateTime get changedAt => deletedAt ?? updatedAt;
}

class _ApplyOutcome {
  const _ApplyOutcome.applied(this.applied, {this.cleanupQueued = false});

  final bool applied;
  final bool cleanupQueued;
}

class _WrittenMarkdown {
  const _WrittenMarkdown({
    required this.absolutePath,
    required this.storedPath,
  });

  final String absolutePath;
  final String storedPath;
}

class _PushJob {
  const _PushJob(this.local, {this.remote});

  final _SyncRecord local;
  final _RemoteSyncRecord? remote;
}

class _RemoteSyncRecord extends _SyncRecord {
  const _RemoteSyncRecord({
    required super.entityType,
    required super.localId,
    required super.payload,
    required super.updatedAt,
    super.deletedAt,
    this.recordId,
  });

  factory _RemoteSyncRecord.fromRecord(RecordModel record) {
    final payloadJson = '${record.data['payload_json'] ?? '{}'}';
    final decoded = jsonDecode(payloadJson);
    final payload = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
    final deletedAt = _parseSyncDate(record.data['deleted_at']);
    final payloadUpdatedAt = _parseSyncDate(payload['updated_at']);
    final remoteUpdatedAt = _parseSyncDate(record.data['updated_at']);
    return _RemoteSyncRecord(
      recordId: record.id,
      entityType: '${record.data['entity_type'] ?? ''}',
      localId: '${record.data['local_id'] ?? ''}',
      payload: payload,
      updatedAt:
          payloadUpdatedAt ??
          remoteUpdatedAt ??
          DateTime.fromMillisecondsSinceEpoch(0),
      deletedAt: deletedAt,
    );
  }

  final String? recordId;

  bool get isDeleted => deletedAt != null;
}

DateTime? _parseSyncDate(Object? value) {
  final raw = '${value ?? ''}'.trim();
  if (raw.isEmpty) {
    return null;
  }
  return DateTime.tryParse(raw);
}
