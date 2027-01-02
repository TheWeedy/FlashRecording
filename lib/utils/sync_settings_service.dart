import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/sync_settings.dart';
import 'serial_queue.dart';

class SyncSettingsService {
  static const _serverUrlKey = 'sync_server_url';
  static const _usernameKey = 'sync_username';
  static const _passwordKey = 'sync_password';
  static const _syncDirtyKey = 'sync_local_dirty';
  static const _lastLocalChangeAtKey = 'sync_last_local_change_at';
  static const _localRevisionKey = 'sync_local_revision';
  static const _stateKey = 'sync_local_state';

  static final _writes = SerialQueue();

  @visibleForTesting
  static Future<void> Function()? debugOnConditionalClear;

  static Map<String, Object?> _decodeState(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } catch (_) {}
    return const {};
  }

  Future<int> _readRevision(SharedPreferences prefs) async {
    final state = _decodeState(prefs.getString(_stateKey));
    if (state.isNotEmpty) {
      final value = state['revision'];
      return value is num ? value.toInt() : 0;
    }
    return prefs.getInt(_localRevisionKey) ?? 0;
  }

  Future<DateTime?> _readChangedAt(SharedPreferences prefs) async {
    final state = _decodeState(prefs.getString(_stateKey));
    final raw = state.isNotEmpty
        ? state['changed_at']?.toString()
        : prefs.getString(_lastLocalChangeAtKey);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> _writeState(
    SharedPreferences prefs, {
    required bool dirty,
    required int revision,
    required String? changedAt,
  }) async {
    final stored = await prefs.setString(
      _stateKey,
      jsonEncode({
        'dirty': dirty,
        'revision': revision,
        'changed_at': changedAt,
      }),
    );
    if (!stored) throw StateError('Could not persist sync state.');
  }

  Future<SyncSettings> load() async {
    await _writes.settled;
    final prefs = await SharedPreferences.getInstance();
    return SyncSettings(
      serverUrl: prefs.getString(_serverUrlKey) ?? '',
      username: prefs.getString(_usernameKey) ?? '',
      password: prefs.getString(_passwordKey) ?? '',
    );
  }

  Future<void> save(SyncSettings settings) {
    return _writes.run(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_serverUrlKey, settings.serverUrl.trim());
      await prefs.setString(_usernameKey, settings.username.trim());
      await prefs.setString(_passwordKey, settings.password);
    });
  }

  Future<void> clear() {
    return _writes.run(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_serverUrlKey);
      await prefs.remove(_usernameKey);
      await prefs.remove(_passwordKey);
    });
  }

  Future<void> markLocalDirty() {
    return _writes.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final revision = await _readRevision(prefs) + 1;
      final now = DateTime.now().toUtc().toIso8601String();
      // Single-key update avoids torn dirty/revision states on process exit.
      await _writeState(prefs, dirty: true, revision: revision, changedAt: now);
    });
  }

  Future<void> clearLocalDirty() {
    return _writes.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final revision = await _readRevision(prefs);
      final changedAt = await _readChangedAt(prefs);
      await _writeState(
        prefs,
        dirty: false,
        revision: revision,
        changedAt: changedAt?.toIso8601String(),
      );
    });
  }

  Future<bool> clearLocalDirtyIfRevisionUnchanged(int expectedRevision) {
    return _writes.run(() async {
      final hook = debugOnConditionalClear;
      if (hook != null) await hook();
      final prefs = await SharedPreferences.getInstance();
      final current = await _readRevision(prefs);
      if (current != expectedRevision) {
        return false;
      }
      final changedAt = await _readChangedAt(prefs);
      await _writeState(
        prefs,
        dirty: false,
        revision: current,
        changedAt: changedAt?.toIso8601String(),
      );
      return true;
    });
  }

  Future<int> currentLocalRevision() async {
    await _writes.settled;
    final prefs = await SharedPreferences.getInstance();
    return _readRevision(prefs);
  }

  Future<bool> isLocalDirty() async {
    await _writes.settled;
    final prefs = await SharedPreferences.getInstance();
    final state = _decodeState(prefs.getString(_stateKey));
    if (state.isNotEmpty) {
      return state['dirty'] == true;
    }
    return prefs.getBool(_syncDirtyKey) ?? false;
  }

  Future<DateTime?> loadLastLocalChangeAt() async {
    await _writes.settled;
    final prefs = await SharedPreferences.getInstance();
    return _readChangedAt(prefs);
  }
}
