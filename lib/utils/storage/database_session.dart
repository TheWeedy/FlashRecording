import 'dart:async';

import 'package:sqflite/sqflite.dart';

/// Owns the single live handle and serializes swaps with in-flight opens.
/// Knows nothing about the restore protocol, schema or filesystem layout.
class DatabaseSession {
  DatabaseSession._();
  static final shared = DatabaseSession._();

  Database? _db;
  LocalDatabaseLease? _lease;
  final _zoneKey = Object();
  Object? _owner;
  int _generation = 0;
  int _opening = 0;
  Completer<void>? _idle;
  Future<void> Function()? onWaiting;

  bool get locked => _lease != null;
  bool get _exclusive =>
      _owner != null && identical(Zone.current[_zoneKey], _owner);

  Future<LocalDatabaseLease> acquire({bool wait = false}) async {
    while (_lease != null) {
      if (!wait || _exclusive) {
        throw StateError('Database maintenance already active.');
      }
      await _lease!._released.future;
    }
    final lease = _lease = LocalDatabaseLease._();
    _generation++;
    try {
      if (_opening > 0) {
        final idle = _idle = Completer<void>();
        await onWaiting?.call();
        await idle.future;
      }
      return lease;
    } catch (_) {
      release(lease);
      rethrow;
    }
  }

  void release(LocalDatabaseLease lease) {
    if (lease != _lease || _owner != null) {
      throw StateError('Invalid or busy database lease.');
    }
    _generation++;
    _lease = null;
    lease._released.complete();
  }

  Future<T> exclusive<T>(
    LocalDatabaseLease lease,
    Future<T> Function() action,
  ) async {
    if (lease != _lease || _owner != null) {
      throw StateError('Invalid or busy database lease.');
    }
    final owner = _owner = Object();
    try {
      return await runZoned(action, zoneValues: {_zoneKey: owner});
    } finally {
      _owner = null;
    }
  }

  Future<Database> open({
    required Future<void> Function() recover,
    required Future<Database> Function() connect,
    required bool Function() insideJournal,
    Future<void> Function()? beforePublish,
  }) async {
    while (true) {
      if (!_exclusive && insideJournal()) {
        throw StateError('Database access inside journal requires its owner.');
      }
      if (locked && !_exclusive) {
        await _lease!._released.future;
        continue;
      }
      final generation = _generation;
      final current = _db;
      if (current != null && current.isOpen) return current;
      // Recovery may wait on a journal lock. Never count that wait as an
      // open: the maintenance owner must be free to drain and take the lock.
      if (!_exclusive) await recover();
      if (_generation != generation || (locked && !_exclusive)) continue;
      _opening++;
      try {
        final opened = await connect();
        await beforePublish?.call();
        if (_generation != generation || (locked && !_exclusive)) {
          if (opened.isOpen) await opened.close();
          continue;
        }
        final winner = _db;
        if (winner != null && winner.isOpen && !identical(winner, opened)) {
          if (opened.isOpen) await opened.close();
          return winner;
        }
        return _db = opened;
      } finally {
        if (--_opening == 0) {
          _idle?.complete();
          _idle = null;
        }
      }
    }
  }

  Future<void> close() async {
    if (locked && !_exclusive) {
      throw StateError('Database maintenance in progress.');
    }
    final db = _db;
    _db = null;
    await db?.close();
  }
}

class LocalDatabaseLease {
  LocalDatabaseLease._();
  final _released = Completer<void>();
  factory LocalDatabaseLease.debugForTestOnly() => LocalDatabaseLease._();
}
