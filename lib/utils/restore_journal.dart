import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'local_database.dart';
import 'managed_file_paths.dart';

class RestoreJournalLease {
  RestoreJournalLease._();
  bool _ended = false;
  bool _recoveryCompleted = false;
  bool _recoveryInProgress = false;
}

class RestoreRecoveryException implements Exception {
  const RestoreRecoveryException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Persistent journal for the backup restore swap. The old database and
/// knowledge directory stay intact until the new pair has been installed and
/// verified. Interrupted switches are rolled back only when the journal and
/// old copies prove consistency; otherwise recovery fails closed and preserves
/// every file for manual inspection.
class RestoreJournal {
  const RestoreJournal._();

  static const directoryName = '.recordmytime_restore';
  static const journalName = 'journal.json';
  static const _validPhases = {
    'staging',
    'prepared',
    'old_database_saved',
    'database_replaced',
    'old_knowledge_moved',
    'knowledge_replaced',
    'verified',
    'committed',
    'rolled_back',
  };

  static bool _switchInProgress = false;
  static Future<void> _journalQueue = Future<void>.value();
  static Future<void> _mutationQueue = Future<void>.value();

  @visibleForTesting
  static Future<void> Function()? debugOnBeforeJournalWrite;
  static RestoreJournalLease? _activeLease;
  static final Object _leaseZoneKey = Object();

  static Future<T> runWithJournalLock<T>(
    Future<T> Function(RestoreJournalLease lease) action,
  ) {
    final activeToken = Zone.current[_leaseZoneKey];
    if (activeToken is RestoreJournalLease && _ownsLease(activeToken)) {
      return Future<T>.error(
        StateError('Nested journal lock acquisition is not allowed.'),
      );
    }
    final completer = Completer<T>();
    _journalQueue = _journalQueue.then((_) async {
      final lease = RestoreJournalLease._();
      _activeLease = lease;
      try {
        final value = await runZoned(
          () => action(lease),
          zoneValues: {_leaseZoneKey: lease},
        );
        completer.complete(value);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        lease._ended = true;
        if (identical(_activeLease, lease)) _activeLease = null;
      }
    });
    return completer.future;
  }

  static bool _ownsLease(RestoreJournalLease lease) =>
      !lease._ended && identical(lease, _activeLease);

  static bool get isInsideJournalLease {
    final token = Zone.current[_leaseZoneKey];
    return token is RestoreJournalLease && _ownsLease(token);
  }

  static bool get isCurrentLeaseRecoveryCompleted {
    final token = Zone.current[_leaseZoneKey];
    return token is RestoreJournalLease &&
        _ownsLease(token) &&
        token._recoveryCompleted;
  }

  static void _invalidateActiveRecovery() {
    final lease = _activeLease;
    if (lease != null) lease._recoveryCompleted = false;
  }

  static bool get _ownsCurrentZoneLease {
    final token = Zone.current[_leaseZoneKey];
    return token is RestoreJournalLease && _ownsLease(token);
  }

  static Future<T> _withJournalMutation<T>(Future<T> Function() action) {
    if (!_ownsCurrentZoneLease) {
      if (LocalDatabase.instance.isInExclusiveMaintenance) {
        return Future<T>.error(
          StateError(
            'Journal mutation during maintenance requires the owning lock.',
          ),
        );
      }
      return runWithJournalLock((_) {
        if (!_ownsCurrentZoneLease) {
          throw StateError('Journal mutation requires the owning lock.');
        }
        return _enqueueMutation(action);
      });
    }
    return _enqueueMutation(action);
  }

  static Future<T> _enqueueMutation<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _mutationQueue = _mutationQueue.then((_) async {
      try {
        if (!_ownsCurrentZoneLease) {
          throw StateError('Journal mutation lease has expired.');
        }
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  static void beginSwitch() {
    _switchInProgress = true;
    _invalidateActiveRecovery();
  }

  static void endSwitch() {
    _switchInProgress = false;
  }

  static String directoryPath(String basePath) =>
      p.join(basePath, directoryName);
  static String journalPath(String basePath) =>
      p.join(directoryPath(basePath), journalName);
  static String newDatabasePath(String basePath) =>
      p.join(directoryPath(basePath), 'new_db', 'record_my_time.db');
  static String newKnowledgePath(String basePath) =>
      p.join(directoryPath(basePath), 'new_knowledge');
  static String oldDatabaseDir(String basePath) =>
      p.join(directoryPath(basePath), 'old_db');
  static String oldKnowledgePath(String basePath) =>
      p.join(directoryPath(basePath), 'old_knowledge');
  static String oldDatabaseCompleteMarker(String basePath) =>
      p.join(oldDatabaseDir(basePath), 'complete');
  static String databaseTouchedMarker(String basePath) =>
      p.join(directoryPath(basePath), 'database_touched');
  static String knowledgeTouchedMarker(String basePath) =>
      p.join(directoryPath(basePath), 'knowledge_touched');
  static String rollbackKnowledgeMarker(String basePath) =>
      p.join(directoryPath(basePath), 'rollback_knowledge');

  static Future<void> writeMarker(String path) {
    return _withJournalMutation(() => _writeMarkerImpl(path));
  }

  static Future<void> _writeMarkerImpl(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString('1', flush: true);
    _invalidateActiveRecovery();
  }

  static Future<Map<String, dynamic>?> readJournal(String basePath) async {
    final primary = File(journalPath(basePath));
    final backup = File('${journalPath(basePath)}.bak');
    if (await primary.exists()) {
      try {
        final decoded = jsonDecode(await primary.readAsString());
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if (_isCompleteJournal(map)) return map;
        }
      } catch (_) {}
      return <String, dynamic>{'phase': 'corrupt'};
    }
    if (await backup.exists()) {
      // A backup journal may lag behind the live swap; it cannot prove
      // whether the target was already replaced or committed.
      return <String, dynamic>{'phase': 'corrupt'};
    }
    return null;
  }

  static bool _isCompleteJournal(Map<String, dynamic> map) {
    final phase = map['phase'];
    return phase is String &&
        _validPhases.contains(phase) &&
        map['database_path'] is String &&
        '${map['database_path']}'.trim().isNotEmpty &&
        map['knowledge_path'] is String &&
        '${map['knowledge_path']}'.trim().isNotEmpty &&
        map['had_database'] is bool &&
        map['had_knowledge'] is bool;
  }

  static Future<void> writeJournal(
    String basePath,
    Map<String, dynamic> journal,
  ) {
    return _withJournalMutation(() => _writeJournalImpl(basePath, journal));
  }

  static Future<void> _writeJournalImpl(
    String basePath,
    Map<String, dynamic> journal,
  ) async {
    final hook = debugOnBeforeJournalWrite;
    if (hook != null) await hook();
    _invalidateActiveRecovery();
    final dir = Directory(directoryPath(basePath));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final target = File(journalPath(basePath));
    final backup = File('${target.path}.bak');
    final temp = File('${target.path}.tmp');
    await temp.writeAsString(jsonEncode(journal), flush: true);
    if (await target.exists()) {
      final backupTemp = File('${target.path}.bak.tmp');
      await target.copy(backupTemp.path);
      if (await backup.exists()) await backup.delete();
      await backupTemp.rename(backup.path);
    }
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(target.path);
  }

  static Future<void> deleteDirectory(String basePath) {
    return _withJournalMutation(() => _deleteDirectoryImpl(basePath));
  }

  static Future<void> _deleteDirectoryImpl(String basePath) async {
    _invalidateActiveRecovery();
    final dir = Directory(directoryPath(basePath));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  static Future<void> recoverIfNeeded({
    String? basePath,
    RestoreJournalLease? lease,
  }) async {
    if (lease == null) {
      final dbLease = await LocalDatabase.instance
          .acquireExclusiveMaintenance();
      try {
        await LocalDatabase.instance.runExclusive(
          dbLease,
          () => LocalDatabase.instance.close(),
        );
        await runWithJournalLock(
          (ownedLease) =>
              recoverIfNeeded(basePath: basePath, lease: ownedLease),
        );
      } finally {
        LocalDatabase.instance.endExclusiveMaintenance(dbLease);
      }
      return;
    }
    if (!_ownsLease(lease)) {
      throw StateError('Invalid or expired restore journal lease.');
    }
    if (lease._recoveryInProgress) {
      throw StateError('Recovery is already running for this lease.');
    }
    lease._recoveryInProgress = true;
    lease._recoveryCompleted = false;
    try {
      final checked = await _recoverChecked(basePath);
      if (checked) lease._recoveryCompleted = true;
    } finally {
      lease._recoveryInProgress = false;
    }
  }

  static Future<bool> _recoverChecked(String? basePath) async {
    if (_switchInProgress) return false;
    final String base;
    if (basePath != null) {
      base = basePath;
    } else {
      try {
        base = await ManagedFilePaths.basePath();
      } on MissingPluginException {
        // Missing path provider must not skip journal protection or open a
        // potentially mixed database state.
        rethrow;
      }
    }
    final dir = Directory(directoryPath(base));
    if (!await dir.exists()) return true;
    final journal = await readJournal(base);
    if (journal == null) {
      if (await dir.list().isEmpty) {
        await _deleteDirectoryImpl(base);
        return true;
      }
      throw RestoreRecoveryException(
        'Restore journal is missing but recovery files exist at ${dir.path}. '
        'Files were left untouched; restore or remove them manually.',
      );
    }
    final phase = '${journal['phase'] ?? 'corrupt'}';
    if (phase == 'committed' || phase == 'rolled_back') {
      await _cleanupCommittedImpl(base);
      return true;
    }
    if (phase == 'corrupt' || !_isCompleteJournal(journal)) {
      throw RestoreRecoveryException(
        'Restore journal is damaged. Recovery files were preserved at '
        '${dir.path}; no files were changed.',
      );
    }
    await _rollback(base, journal, trustedProcessState: false);
    return true;
  }

  static Future<void> rollbackTrustedInProcess(
    String basePath,
    Map<String, dynamic> journal,
    RestoreJournalLease lease,
  ) {
    if (!_ownsLease(lease) || !_ownsCurrentZoneLease) {
      return Future<void>.error(
        StateError('Trusted rollback requires the owning journal lease.'),
      );
    }
    return _enqueueMutation(
      () => _rollback(basePath, journal, trustedProcessState: true),
    );
  }

  static Future<void> rollback(String basePath, Map<String, dynamic> journal) {
    return _withJournalMutation(
      () => _rollback(basePath, journal, trustedProcessState: false),
    );
  }

  static Future<void> _rollback(
    String basePath,
    Map<String, dynamic> journal, {
    required bool trustedProcessState,
  }) async {
    if (!_ownsCurrentZoneLease) {
      throw StateError('Rollback requires the owning journal lock.');
    }
    if (!_isCompleteJournal(journal)) {
      throw RestoreRecoveryException(
        'Restore journal is incomplete. Recovery files were preserved at '
        '${directoryPath(basePath)}; no files were changed.',
      );
    }
    final databasePath = '${journal['database_path']}'.trim();
    final knowledgePath = '${journal['knowledge_path']}'.trim();
    await _validateExpectedPaths(basePath, databasePath, knowledgePath);
    final hadDatabase = journal['had_database'] == true;
    final hadKnowledge = journal['had_knowledge'] == true;
    final dbTouched = await File(databaseTouchedMarker(basePath)).exists();
    final knowledgeTouched = await File(
      knowledgeTouchedMarker(basePath),
    ).exists();
    if (!dbTouched && !knowledgeTouched) {
      final hasOldCopies =
          await Directory(oldDatabaseDir(basePath)).exists() ||
          await Directory(oldKnowledgePath(basePath)).exists();
      if (hasOldCopies && !trustedProcessState) {
        throw RestoreRecoveryException(
          'Rollback cannot prove whether the target was modified (touch markers '
          'missing). Recovery files were preserved at ${directoryPath(basePath)}.',
        );
      }
      await _deleteDirectoryImpl(basePath);
      return;
    }

    if (dbTouched) {
      final oldDir = Directory(oldDatabaseDir(basePath));
      final oldDb = File(p.join(oldDir.path, p.basename(databasePath)));
      final oldMarker = File(oldDatabaseCompleteMarker(basePath));
      if (hadDatabase) {
        if (!await oldMarker.exists() ||
            !await oldDb.exists() ||
            await oldDb.length() == 0) {
          throw RestoreRecoveryException(
            'Rollback cannot prove the old database backup is complete. '
            'Recovery files were preserved at ${directoryPath(basePath)}.',
          );
        }
        await _validateOldDatabaseBackup(oldDb);
        await _restoreDatabaseFiles(databasePath, oldDir);
      } else {
        await _deleteDatabaseFiles(databasePath);
      }
    }

    if (knowledgeTouched) {
      final oldKnowledge = Directory(oldKnowledgePath(basePath));
      final targetKnowledge = Directory(knowledgePath);
      if (hadKnowledge) {
        if (await oldKnowledge.exists()) {
          if (await targetKnowledge.exists()) {
            await targetKnowledge.delete(recursive: true);
          }
          await targetKnowledge.parent.create(recursive: true);
          await _copyDirectory(oldKnowledge, targetKnowledge);
        } else if (await targetKnowledge.exists() &&
            await Directory(newKnowledgePath(basePath)).exists()) {
          // Staged new folder still present: target is still the old folder.
        } else {
          throw RestoreRecoveryException(
            'Rollback cannot prove the old attachment folder is intact. '
            'Recovery files were preserved at ${directoryPath(basePath)}.',
          );
        }
      } else {
        if (await targetKnowledge.exists()) {
          await targetKnowledge.delete(recursive: true);
        }
      }
    }
    // Mark the rollback complete while the old copies are still preserved;
    // a crash before this point is idempotent (old copies remain), and a crash
    // after it only needs committed-style cleanup without touching the target.
    journal['phase'] = 'rolled_back';
    await _writeJournalImpl(basePath, journal);
    await _cleanupCommittedImpl(basePath);
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    if (!await target.exists()) await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: false,
      followLinks: false,
    )) {
      final name = p.basename(entity.path);
      final destination = p.join(target.path, name);
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(destination));
      } else if (entity is File) {
        await entity.copy(destination);
      }
    }
  }

  static Future<void> cleanupCommitted(String basePath) {
    return _withJournalMutation(() => _cleanupCommittedImpl(basePath));
  }

  static Future<void> _cleanupCommittedImpl(String basePath) async {
    _invalidateActiveRecovery();
    final dir = Directory(directoryPath(basePath));
    if (!await dir.exists()) return;
    final keepNames = {journalName, '$journalName.bak'};
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && keepNames.contains(p.basename(entity.path))) {
        continue;
      }
      try {
        await entity.delete(recursive: true);
      } catch (_) {
        return;
      }
    }
    final backup = File('${journalPath(basePath)}.bak');
    if (await backup.exists()) await backup.delete();
    final primary = File(journalPath(basePath));
    if (await primary.exists()) await primary.delete();
    await _deleteDirectoryImpl(basePath);
  }

  static Future<void> _validateExpectedPaths(
    String basePath,
    String databasePath,
    String knowledgePath,
  ) async {
    final expectedBase = p.normalize(
      (await getApplicationSupportDirectory()).path,
    );
    final expectedKnowledge = p.normalize(
      p.join(expectedBase, ManagedFilePaths.knowledgeDirName),
    );
    final expectedDatabase = p.normalize(
      p.join(await getDatabasesPath(), 'record_my_time.db'),
    );
    if (p.normalize(basePath) != expectedBase ||
        p.normalize(knowledgePath) != expectedKnowledge ||
        p.normalize(databasePath) != expectedDatabase) {
      throw RestoreRecoveryException(
        'Restore journal paths do not match the current app storage. '
        'Recovery files were preserved at ${directoryPath(basePath)}.',
      );
    }
  }

  static Future<void> _validateOldDatabaseBackup(File oldDb) async {
    Database? db;
    try {
      db = await openDatabase(oldDb.path, readOnly: true);
      final result = await db.rawQuery('PRAGMA integrity_check');
      final ok =
          result.length == 1 &&
          '${result.first.values.first}'.toLowerCase() == 'ok';
      if (!ok) {
        throw const RestoreRecoveryException(
          'Old database backup failed integrity validation.',
        );
      }
    } catch (error) {
      if (error is RestoreRecoveryException) rethrow;
      throw const RestoreRecoveryException(
        'Old database backup could not be opened.',
      );
    } finally {
      await db?.close();
    }
  }

  static Future<void> _restoreDatabaseFiles(
    String databasePath,
    Directory oldDir,
  ) async {
    await _deleteDatabaseFiles(databasePath);
    final parent = Directory(p.dirname(databasePath));
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final oldDb = File(p.join(oldDir.path, p.basename(databasePath)));
    await oldDb.copy(databasePath);
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final backupSidecar = File(
        p.join(oldDir.path, p.basename(databasePath) + suffix),
      );
      if (await backupSidecar.exists()) {
        await backupSidecar.copy(databasePath + suffix);
      }
    }
  }

  static Future<void> _deleteDatabaseFiles(String databasePath) async {
    for (final path in [
      databasePath,
      '$databasePath-wal',
      '$databasePath-shm',
      '$databasePath-journal',
      '$databasePath.restoring',
    ]) {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }
}
