import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pocketbase/pocketbase.dart';

import '../features/planner/planner_changes.dart';
import 'pocketbase_auth_service.dart';
import 'serial_queue.dart';
import 'sync/sync_exchange.dart';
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

  final plannerRevision = PlannerChanges.revision;
  static const _collection = SyncExchange.collectionName;
  static const _debounceDuration = Duration(seconds: 5);
  static const _minimumSyncInterval = Duration(seconds: 20);
  static const _retryDelay = Duration(seconds: 45);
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
  final _remote = SerialQueue();
  Future<void> _dirtyMarkChain = Future<void>.value();
  int _localChangeGeneration = 0;
  DateTime? _lastAttemptAt;

  int get inFlightOperations => _remote.pending;

  @visibleForTesting
  Future<void> Function()? debugOnEnterMaintenanceWaiting;

  /// Pauses background sync while the local database/files are replaced.
  /// Waits for queued drains, direct syncAccount calls and best-effort pushes.
  Future<void> enterMaintenance() async {
    if (_maintenance) throw StateError('Sync maintenance already active.');
    _maintenance = true;
    _maintenanceSnapshotPending = _pendingSync;
    _maintenanceSnapshotForce = _forceNextSync;
    _debounceTimer?.cancel();
    try {
      final active = _activeSync;
      if (active != null || _remote.pending > 0) {
        await debugOnEnterMaintenanceWaiting?.call();
      }
      if (active != null) await active.catchError((_) => false);
      await _remote.settled;
      await _dirtyMarkChain;
      _maintenanceStartRevision = await _settingsService.currentLocalRevision();
      _maintenanceSnapshotPending |= _pendingSync;
      _maintenanceSnapshotForce |= _forceNextSync;
      _pendingSync = _forceNextSync = false;
    } catch (_) {
      _resume(aborted: true);
      rethrow;
    }
  }

  Future<void> leaveMaintenance({required bool aborted}) async {
    try {
      await _dirtyMarkChain;
      if (!aborted) {
        await _settingsService.clearLocalDirtyIfRevisionUnchanged(
          _maintenanceStartRevision,
        );
      }
    } finally {
      _resume(aborted: aborted);
    }
  }

  void _resume({required bool aborted}) {
    _maintenance = false;
    if (aborted) {
      _pendingSync |= _maintenanceSnapshotPending;
      _forceNextSync |= _maintenanceSnapshotForce;
    }
    _maintenanceSnapshotPending = _maintenanceSnapshotForce = false;
    if (isSyncPending) _scheduleDrain(_debounceDuration);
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
    await _remote.run(() async {
      try {
        final exchange = await _configuredExchange();
        await exchange?.pushOne(entityType, localId);
      } catch (_) {
        // The queued full sync retains the dirty state and retries.
      }
    });
  }

  Future<SyncExchange?> _configuredExchange() async {
    final settings = await _settingsService.load();
    if (!settings.isConfigured) return null;
    final session = await _authService.loadSession(settings);
    if (!session.isLoggedIn || session.userId == null) return null;
    final client = await _authService.createClient(
      settings.serverUrl,
      username: settings.username,
    );
    return SyncExchange(client, session.userId!);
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
    if (!isSyncPending) {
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
      final exchange = await _configuredExchange();
      if (exchange != null && !_maintenance) {
        await _remote.run(() => _syncAccountInternal(exchange));
      }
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
    await _remote.run(() => _syncAccountInternal(SyncExchange(pb, userId)));
  }

  Future<void> _syncAccountInternal(SyncExchange exchange) async {
    await _dirtyMarkChain;
    final generationAtStart = _localChangeGeneration;
    final revisionAtStart = await _settingsService.currentLocalRevision();
    await exchange.run();
    if (!isSyncPending &&
        generationAtStart == _localChangeGeneration &&
        await _settingsService.isLocalDirty()) {
      await _settingsService.clearLocalDirtyIfRevisionUnchanged(
        revisionAtStart,
      );
    }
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
