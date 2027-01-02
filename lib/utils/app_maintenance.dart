import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Process-wide write gate used while a backup is being restored. Writers
/// register their whole async lifecycle; maintenance waits for all registered
/// writers to finish before the database/files are swapped and rejects new
/// writers until the swap completes. If writers cannot be drained in time the
/// restore is aborted instead of proceeding concurrently.
///
/// Guarded calls must not be nested: each public write entry point owns one
/// lifecycle permit, and internal helpers are left unguarded so no detached
/// child task can outlive its permit.
class AppMaintenance {
  const AppMaintenance._();

  static bool _locked = false;
  static int _activeWrites = 0;
  static Completer<void>? _idle;

  static bool get isLocked => _locked;
  static int get activeWrites => _activeWrites;

  @visibleForTesting
  static Future<void> Function()? debugOnLockWaiting;

  static Future<T> guardWrite<T>(Future<T> Function() action) async {
    if (_locked) {
      throw StateError('Data restore in progress. Try again in a moment.');
    }
    _activeWrites++;
    try {
      return await action();
    } finally {
      _activeWrites--;
      if (_activeWrites == 0) {
        final idle = _idle;
        _idle = null;
        if (idle != null && !idle.isCompleted) idle.complete();
      }
    }
  }

  /// Locks new writers out and waits for already-running writes to finish.
  /// Throws and releases the lock if they do not finish within [timeout].
  static Future<void> lockAndDrain({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_locked) {
      throw StateError('Data restore already in progress.');
    }
    _locked = true;
    if (_activeWrites == 0) return;
    final hook = debugOnLockWaiting;
    if (hook != null) await hook();
    final idle = Completer<void>();
    _idle = idle;
    try {
      await idle.future.timeout(timeout);
    } catch (_) {
      _locked = false;
      if (identical(_idle, idle)) _idle = null;
      rethrow;
    }
  }

  static void unlock() {
    _locked = false;
  }
}
