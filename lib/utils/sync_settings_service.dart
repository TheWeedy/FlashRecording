import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/sync_settings.dart';

class SyncSettingsService {
  static const _serverUrlKey = 'sync_server_url';
  static const _usernameKey = 'sync_username';
  static const _passwordKey = 'sync_password';
  static const _syncDirtyKey = 'sync_local_dirty';
  static const _lastLocalChangeAtKey = 'sync_last_local_change_at';
  static const _localRevisionKey = 'sync_local_revision';
  static const _stateKey = 'sync_local_state';

  static Future<void> _writeChain = Future<void>.value();

  @visibleForTesting
  static Future<void> Function()? debugOnConditionalClear;

  static Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeChain = _writeChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  static Future<void> _settled() => _writeChain;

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
      return (state['revision'] as num?)?.toInt() ?? 0;
    }
    return prefs.getInt(_localRevisionKey) ?? 0;
  }

  Future<DateTime?> _readChangedAt(SharedPreferences prefs) async {
    final state = _decodeState(prefs.getString(_stateKey));
    final raw = state.isNotEmpty
        ? state['changed_at'] as String?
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
    await prefs.setString(
      _stateKey,
      jsonEncode({
        'dirty': dirty,
        'revision': revision,
        'changed_at': changedAt,
      }),
    );
  }

  Future<SyncSettings> load() async {
    await _settled();
    final prefs = await SharedPreferences.getInstance();
    return SyncSettings(
      serverUrl: prefs.getString(_serverUrlKey) ?? '',
      username: prefs.getString(_usernameKey) ?? '',
      password: prefs.getString(_passwordKey) ?? '',
    );
  }

  Future<void> save(SyncSettings settings) {
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_serverUrlKey, settings.serverUrl.trim());
      await prefs.setString(_usernameKey, settings.username.trim());
      await prefs.setString(_passwordKey, settings.password);
    });
  }

  Future<void> clear() {
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_serverUrlKey);
      await prefs.remove(_usernameKey);
      await prefs.remove(_passwordKey);
    });
  }

  Future<void> markLocalDirty() {
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      final revision = await _readRevision(prefs) + 1;
      final now = DateTime.now().toUtc().toIso8601String();
      // Single-key update avoids torn dirty/revision states on process exit.
      await _writeState(prefs, dirty: true, revision: revision, changedAt: now);
    });
  }

  Future<void> clearLocalDirty() {
    return _enqueue(() async {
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
    return _enqueue(() async {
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
    await _settled();
    final prefs = await SharedPreferences.getInstance();
    return _readRevision(prefs);
  }

  Future<bool> isLocalDirty() async {
    await _settled();
    final prefs = await SharedPreferences.getInstance();
    final state = _decodeState(prefs.getString(_stateKey));
    if (state.isNotEmpty) {
      return state['dirty'] == true;
    }
    return prefs.getBool(_syncDirtyKey) ?? false;
  }

  Future<DateTime?> loadLastLocalChangeAt() async {
    await _settled();
    final prefs = await SharedPreferences.getInstance();
    return _readChangedAt(prefs);
  }
}
