import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'app_maintenance.dart';
import 'cloud_sync_service.dart';
import 'local_database.dart';
import 'managed_file_cleanup.dart';
import 'managed_file_paths.dart';
import 'note_persistence.dart';
import 'restore_journal.dart';

class DataBackupException implements Exception {
  const DataBackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DataBackupResult {
  const DataBackupResult({required this.path, required this.sizeBytes});

  final String path;
  final int sizeBytes;
}

class DataRestoreResult {
  const DataRestoreResult({required this.path});

  final String path;
}

typedef RestoreStageCallback = FutureOr<void> Function(String stage);

class DataBackupService {
  DataBackupService({
    this.onRestoreStage,
    this.maintenanceDrainTimeout = const Duration(seconds: 15),
  });

  final RestoreStageCallback? onRestoreStage;
  final Duration maintenanceDrainTimeout;

  static const _manifestPath = 'manifest.json';
  static const _databaseEntryPath = 'database/record_my_time.db';
  static const _knowledgeEntryPrefix = 'knowledge/';
  static bool _restoreInProgress = false;
  static bool _exportInProgress = false;
  static const _manifestFormat = 'recordmytime-backup';
  static const _manifestVersion = 2;
  static const _backupLockChannel = MethodChannel('recordmytime/backup');

  static const _requiredColumns = <String, List<String>>{
    'time_events': [
      'id',
      'hours',
      'minutes',
      'description',
      'note',
      'added_at',
      'updated_at',
      'type',
      'linked_todo_id',
      'linked_todo_title',
      'record_mode',
    ],
    'todo_items': [
      'id',
      'title',
      'metric_type',
      'progress_value',
      'is_system',
      'color_value',
      'sort_order',
      'created_at',
      'updated_at',
      'ai_title_generated_at',
      'archived_at',
    ],
    'notes': [
      'id',
      'title',
      'delta_json',
      'plain_text_preview',
      'created_at',
      'updated_at',
      'archived_at',
    ],
    'deleted_records': ['record_key', 'entity_type', 'entity_id', 'deleted_at'],
    'file_items': [
      'id',
      'title',
      'kind',
      'mime_type',
      'original_url',
      'local_path',
      'markdown_path',
      'plain_text_preview',
      'size_bytes',
      'created_at',
      'updated_at',
      'ai_title_generated_at',
      'archived_at',
    ],
    'file_tags': ['id', 'name', 'created_at', 'updated_at', 'sort_order'],
    'file_item_tags': ['file_item_id', 'tag_id'],
    'file_cleanup_queue': ['path', 'created_at'],
    'note_media_chunks': ['id', 'bytes'],
    'plan_keys': ['id', 'plan_id'],
    'plan_definitions': ['id', 'body', 'updated_at'],
    'plan_checkins': ['id', 'plan_id', 'day', 'body', 'updated_at'],
  };

  Future<void> _stage(String stage) async {
    await onRestoreStage?.call(stage);
  }

  Future<DataBackupResult?> exportAllData() async {
    if (_restoreInProgress || _exportInProgress) {
      throw const DataBackupException(
        'A restore or export is already in progress.',
      );
    }
    _exportInProgress = true;
    try {
      return await _exportAllDataImpl();
    } finally {
      _exportInProgress = false;
    }
  }

  Future<DataBackupResult?> _exportAllDataImpl() async {
    var syncPaused = false;
    var maintenanceLocked = false;
    var nativePaused = false;
    LocalDatabaseLease? databaseLease;
    File? tempFile;
    try {
      await CloudSyncService.instance.enterMaintenance();
      syncPaused = true;
      try {
        await AppMaintenance.lockAndDrain(timeout: maintenanceDrainTimeout);
      } catch (_) {
        throw const DataBackupException(
          'Could not pause local writes before exporting.',
        );
      }
      maintenanceLocked = true;
      nativePaused = await _pauseAndroidWriters();
      databaseLease = await LocalDatabase.instance.beginExclusiveMaintenance();
      final dbLease = databaseLease;

      final result = await RestoreJournal.runWithJournalLock((
        journalLease,
      ) async {
        final basePath = await ManagedFilePaths.basePath();
        await LocalDatabase.instance.close();
        await NotePersistenceService.closeBackup();
        await RestoreJournal.recoverIfNeeded(
          basePath: basePath,
          lease: journalLease,
        );
        await _stage('exportGateHeld');
        await LocalDatabase.instance.runExclusive(dbLease, () async {
          final db = await LocalDatabase.instance.database;
          await db.rawQuery('SELECT 1');
          await ManagedFileCleanup.drainWith(db, basePath);
          await NotePersistenceService.closeBackup();
        });
        await LocalDatabase.instance.close();

        final tempDir = await getTemporaryDirectory();
        tempFile = File(
          p.join(
            tempDir.path,
            'recordmytime-backup-${DateTime.now().microsecondsSinceEpoch}.zip',
          ),
        );
        if (await tempFile!.exists()) {
          await tempFile!.delete();
        }

        final encoder = ZipFileEncoder();
        var encoderOpen = false;
        try {
          encoder.create(tempFile!.path);
          encoderOpen = true;
          encoder.addArchiveFile(
            ArchiveFile.string(_manifestPath, _manifestJson()),
          );
          await encoder.addFile(
            File(await LocalDatabase.instance.databasePath),
            _databaseEntryPath,
          );

          final knowledgeDirectory = await _knowledgeDirectory();
          if (await knowledgeDirectory.exists()) {
            await encoder.addDirectory(
              knowledgeDirectory,
              includeDirName: true,
              followLinks: false,
            );
          }
        } catch (_) {
          throw const DataBackupException('Could not prepare the backup file.');
        } finally {
          if (encoderOpen) {
            await encoder.close();
          }
        }

        final bytes = await tempFile!.readAsBytes();
        final targetPath = await FilePicker.saveFile(
          dialogTitle: 'Export RecordMyTime data',
          fileName: _defaultBackupFileName(),
          type: FileType.custom,
          allowedExtensions: const ['zip'],
          bytes: bytes,
        );
        if (targetPath == null) {
          return null;
        }
        return DataBackupResult(path: targetPath, sizeBytes: bytes.length);
      });
      return result;
    } finally {
      final cleanupErrors = <String>[];
      Future<void> step(String label, FutureOr<void> Function() action) async {
        try {
          await action();
        } catch (error) {
          cleanupErrors.add('$label: $error');
        }
      }

      await step('sync', () async {
        if (syncPaused) {
          await CloudSyncService.instance.leaveMaintenance(aborted: true);
        }
      });
      await step('writeGate', () async {
        if (maintenanceLocked) AppMaintenance.unlock();
      });
      await step('databaseLease', () async {
        if (databaseLease != null) {
          LocalDatabase.instance.endExclusiveMaintenance(databaseLease);
        }
      });
      await step('native', () async {
        if (nativePaused) await _resumeAndroidWriters();
      });
      await step('tempFile', () async {
        final file = tempFile;
        if (file != null) {
          await file.delete().catchError((_) => file);
        }
      });
      if (cleanupErrors.isNotEmpty) {
        throw DataBackupException(
          'Export cleanup failed: ${cleanupErrors.join("; ")}',
        );
      }
    }
  }

  Future<DataRestoreResult?> importAllData() async {
    if (_restoreInProgress || _exportInProgress) {
      throw const DataBackupException(
        'Another restore or export is already in progress.',
      );
    }
    _restoreInProgress = true;
    try {
      return await _importAllDataImpl();
    } finally {
      _restoreInProgress = false;
    }
  }

  Future<DataRestoreResult?> _importAllDataImpl() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Import RecordMyTime data',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      allowMultiple: false,
    );
    final pickedPath = result?.files.single.path;
    if (pickedPath == null || pickedPath.isEmpty) {
      return null;
    }

    final archive = await _readArchive(pickedPath);
    var journalWritten = false;
    var committed = false;
    var syncPaused = false;
    var maintenanceLocked = false;
    LocalDatabaseLease? databaseLease;
    var nativePaused = false;
    try {
      await _validateManifest(archive);
      final databaseEntry = archive.findFile(_databaseEntryPath);
      if (databaseEntry == null || !databaseEntry.isFile) {
        throw const DataBackupException(
          'The backup does not contain a database.',
        );
      }

      final basePath = await ManagedFilePaths.basePath();
      final knowledgePath = p.join(basePath, ManagedFilePaths.knowledgeDirName);
      final databasePath = await LocalDatabase.instance.databasePath;

      // Lock order: sync maintenance -> app write drain -> native pause ->
      // database maintenance lease -> journal lock. Holding the journal lock
      // while waiting for writers would deadlock their DB-getter recovery.
      await CloudSyncService.instance.enterMaintenance();
      syncPaused = true;
      try {
        await AppMaintenance.lockAndDrain(timeout: maintenanceDrainTimeout);
      } catch (_) {
        throw const DataBackupException(
          'Could not pause local writes before restoring.',
        );
      }
      maintenanceLocked = true;
      nativePaused = await _pauseAndroidWriters();
      databaseLease = await LocalDatabase.instance.beginExclusiveMaintenance();
      final lease = databaseLease;

      return await RestoreJournal.runWithJournalLock((journalLease) async {
        late Map<String, dynamic> journal;
        await LocalDatabase.instance.close();
        await NotePersistenceService.closeBackup();
        await RestoreJournal.recoverIfNeeded(
          basePath: basePath,
          lease: journalLease,
        );
        await RestoreJournal.deleteDirectory(basePath);
        journal = <String, dynamic>{
          'format_version': 1,
          'phase': 'staging',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'database_path': databasePath,
          'knowledge_path': knowledgePath,
          'had_database': false,
          'had_knowledge': false,
        };
        await RestoreJournal.writeJournal(basePath, journal);
        journalWritten = true;
        RestoreJournal.beginSwitch();
        try {
          final stagedDatabase = File(RestoreJournal.newDatabasePath(basePath));
          final stagedKnowledge = Directory(
            RestoreJournal.newKnowledgePath(basePath),
          );
          await stagedDatabase.parent.create(recursive: true);
          await stagedKnowledge.create(recursive: true);
          await stagedDatabase.writeAsBytes(databaseEntry.content, flush: true);
          await _extractKnowledge(archive, stagedKnowledge);
          await _validateAndPrepareDatabase(
            stagedDatabase,
            stagedKnowledge,
            basePath,
          );
          await _stage('validated');

          // Snapshot existence only after all tracked writers are drained,
          // the database is closed, and the maintenance lease blocks new opens.
          final hadDatabase = await File(databasePath).exists();
          final hadKnowledge = await Directory(knowledgePath).exists();
          journal['had_database'] = hadDatabase;
          journal['had_knowledge'] = hadKnowledge;
          journal['phase'] = 'prepared';
          await RestoreJournal.writeJournal(basePath, journal);

          final oldDatabaseDir = Directory(
            RestoreJournal.oldDatabaseDir(basePath),
          );
          await oldDatabaseDir.create(recursive: true);
          if (hadDatabase) {
            await _copyDatabaseFiles(databasePath, oldDatabaseDir);
            await File(
              RestoreJournal.oldDatabaseCompleteMarker(basePath),
            ).writeAsString('1', flush: true);
          }
          journal['phase'] = 'old_database_saved';
          await RestoreJournal.writeJournal(basePath, journal);
          await _stage('oldBackedUp');

          await RestoreJournal.writeMarker(
            RestoreJournal.databaseTouchedMarker(basePath),
          );
          await _stage('beforeDatabaseReplace');
          await _installDatabase(stagedDatabase, databasePath);
          journal['phase'] = 'database_replaced';
          await RestoreJournal.writeJournal(basePath, journal);
          await _stage('afterDatabaseReplace');

          final targetKnowledge = Directory(knowledgePath);
          await RestoreJournal.writeMarker(
            RestoreJournal.knowledgeTouchedMarker(basePath),
          );
          await _stage('beforeKnowledgeReplace');
          if (hadKnowledge) {
            if (await targetKnowledge.exists()) {
              await targetKnowledge.rename(
                RestoreJournal.oldKnowledgePath(basePath),
              );
            }
          }
          journal['phase'] = 'old_knowledge_moved';
          await RestoreJournal.writeJournal(basePath, journal);

          if (await targetKnowledge.exists()) {
            await targetKnowledge.delete(recursive: true);
          }
          if (await stagedKnowledge.exists()) {
            await stagedKnowledge.rename(knowledgePath);
          } else {
            await targetKnowledge.create(recursive: true);
          }
          journal['phase'] = 'knowledge_replaced';
          await RestoreJournal.writeJournal(basePath, journal);
          await _stage('afterKnowledgeReplace');

          await _verifyInstalled(databasePath, knowledgePath);
          journal['phase'] = 'verified';
          await RestoreJournal.writeJournal(basePath, journal);
          await _stage('beforeReopen');
          final reopened = await LocalDatabase.instance.runExclusive(
            lease,
            () => LocalDatabase.instance.database,
          );
          await reopened.rawQuery('SELECT 1');
          await _stage('afterReopen');

          journal['phase'] = 'committed';
          await RestoreJournal.writeJournal(basePath, journal);
          committed = true;
          try {
            await RestoreJournal.cleanupCommitted(basePath);
          } catch (_) {
            // The committed journal is cleaned up on the next database open.
          }
          return DataRestoreResult(path: pickedPath);
        } catch (error) {
          RestoreRecoveryException? recoveryError;
          if (!committed && journalWritten) {
            try {
              await LocalDatabase.instance.close();
              await NotePersistenceService.closeBackup();
              await RestoreJournal.rollbackTrustedInProcess(
                basePath,
                journal,
                journalLease,
              );
            } on RestoreRecoveryException catch (recovery) {
              recoveryError = recovery;
            } catch (_) {
              // Keep the journal and old copies for the next startup recovery.
            }
          } else if (!journalWritten) {
            await RestoreJournal.deleteDirectory(basePath).catchError((_) {});
          }
          if (recoveryError != null) {
            throw DataBackupException(recoveryError.message);
          }
          if (error is DataBackupException) {
            rethrow;
          }
          throw const DataBackupException('Could not restore the backup.');
        } finally {
          final innerErrors = <String>[];
          try {
            if (journalWritten) RestoreJournal.endSwitch();
          } catch (error) {
            innerErrors.add('journalSwitch: $error');
          }
          try {
            if (!committed && !journalWritten) {
              await RestoreJournal.deleteDirectory(basePath).catchError((_) {});
            }
          } catch (error) {
            innerErrors.add('staging: $error');
          }
          if (innerErrors.isNotEmpty) {
            throw DataBackupException(
              'Restore cleanup failed: ${innerErrors.join("; ")}',
            );
          }
        }
      });
    } finally {
      final cleanupErrors = <String>[];
      Future<void> step(String label, FutureOr<void> Function() action) async {
        try {
          await action();
        } catch (error) {
          cleanupErrors.add('$label: $error');
        }
      }

      await step('sync', () async {
        if (syncPaused) {
          await CloudSyncService.instance.leaveMaintenance(aborted: !committed);
        }
      });
      await step('writeGate', () async {
        if (maintenanceLocked) AppMaintenance.unlock();
      });
      await step('databaseLease', () async {
        if (databaseLease != null) {
          LocalDatabase.instance.endExclusiveMaintenance(databaseLease);
        }
      });
      await step('native', () async {
        if (nativePaused) {
          await _resumeAndroidWriters();
        }
      });
      for (final file in archive.files) {
        try {
          file.closeSync();
        } catch (error) {
          cleanupErrors.add('archive: $error');
        }
      }
      if (cleanupErrors.isNotEmpty) {
        throw DataBackupException(
          'Restore cleanup failed: ${cleanupErrors.join("; ")}',
        );
      }
    }
  }

  Future<Archive> _readArchive(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      return ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const DataBackupException('The backup file is invalid.');
    }
  }

  Future<void> _validateManifest(Archive archive) async {
    final entry = archive.findFile(_manifestPath);
    if (entry == null) {
      // Older backups without a manifest are accepted only if their database
      // passes the full compatibility/schema/reference validation below.
      return;
    }
    try {
      final decoded = jsonDecode(utf8.decode(entry.content));
      if (decoded is! Map) {
        throw const FormatException();
      }
      if ('${decoded['format'] ?? ''}' != _manifestFormat) {
        throw const FormatException();
      }
      final version = decoded['format_version'];
      if (version is! int || version < 1 || version > _manifestVersion) {
        throw const FormatException();
      }
      final databaseVersion = decoded['database_version'];
      if (databaseVersion != null &&
          (databaseVersion is! int ||
              databaseVersion < 1 ||
              databaseVersion > LocalDatabase.currentVersion)) {
        throw const FormatException();
      }
    } catch (_) {
      throw const DataBackupException('The backup manifest is not compatible.');
    }
  }

  Future<void> _validateAndPrepareDatabase(
    File databaseFile,
    Directory knowledgeDirectory,
    String basePath,
  ) async {
    Database? db;
    try {
      db = await openDatabase(databaseFile.path, readOnly: true);
      await _checkIntegrity(db);
      final versionRows = await db.rawQuery('PRAGMA user_version');
      final version = versionRows.isEmpty
          ? 0
          : (versionRows.first.values.first as num?)?.toInt() ?? 0;
      if (version < 1 || version > LocalDatabase.currentVersion) {
        throw const DataBackupException(
          'The backup database version is not supported.',
        );
      }
      await db.close();
      db = null;

      if (version < LocalDatabase.currentVersion) {
        db = await openDatabase(
          databaseFile.path,
          version: LocalDatabase.currentVersion,
          onUpgrade: LocalDatabase.migrateDatabase,
        );
        await db.close();
      }

      db = await openDatabase(databaseFile.path);
      await _validateSchema(db);
      await _normalizeAndValidateFilePaths(db, knowledgeDirectory, basePath);
      await _checkIntegrity(db);
    } catch (error) {
      if (error is DataBackupException) rethrow;
      throw const DataBackupException('The backup database is not compatible.');
    } finally {
      await db?.close();
    }
  }

  Future<void> _checkIntegrity(Database db) async {
    final result = await db.rawQuery('PRAGMA integrity_check');
    final ok =
        result.length == 1 &&
        '${result.first.values.first}'.toLowerCase() == 'ok';
    if (!ok) {
      throw const DataBackupException('The backup database is corrupted.');
    }
  }

  Future<void> _validateSchema(Database db) async {
    for (final entry in _requiredColumns.entries) {
      final columns = await db.rawQuery('PRAGMA table_info(${entry.key})');
      if (columns.isEmpty) {
        throw const DataBackupException(
          'The backup database is not compatible.',
        );
      }
      final names = {for (final row in columns) '${row['name'] ?? ''}'};
      if (!entry.value.every(names.contains)) {
        throw const DataBackupException(
          'The backup database is not compatible.',
        );
      }
      await db.rawQuery('SELECT 1 FROM ${entry.key} LIMIT 1');
    }
  }

  Future<void> _normalizeAndValidateFilePaths(
    Database db,
    Directory knowledgeDirectory,
    String basePath,
  ) async {
    final rows = await db.query(
      'file_items',
      columns: ['id', 'local_path', 'markdown_path'],
    );
    for (final row in rows) {
      final rawLocal = '${row['local_path'] ?? ''}';
      final rawMarkdown = '${row['markdown_path'] ?? ''}';
      final local = await _normalizeRestoredPath(
        rawLocal,
        knowledgeDirectory,
        basePath,
      );
      final markdown = await _normalizeRestoredPath(
        rawMarkdown,
        knowledgeDirectory,
        basePath,
      );
      if (local != rawLocal || markdown != rawMarkdown) {
        await db.update(
          'file_items',
          {'local_path': local, 'markdown_path': markdown},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
    }
  }

  Future<String> _normalizeRestoredPath(
    String raw,
    Directory knowledgeDirectory,
    String basePath,
  ) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final stored = ManagedFilePaths.normalizeStored(
      ManagedFilePaths.encode(trimmed, basePath),
    );
    if (!ManagedFilePaths.isSafeKnowledgeRelative(stored)) {
      throw const DataBackupException(
        'The backup references an attachment outside app storage.',
      );
    }
    final parts = p.posix.split(stored);
    final archived = File(
      p.joinAll([knowledgeDirectory.path, ...parts.skip(1)]),
    );
    if (!await archived.exists()) {
      throw const DataBackupException(
        'The backup is missing a referenced attachment.',
      );
    }
    return stored;
  }

  Future<void> _verifyInstalled(
    String databasePath,
    String knowledgePath,
  ) async {
    Database? db;
    try {
      db = await openDatabase(databasePath, readOnly: true);
      await _checkIntegrity(db);
      await _validateSchema(db);
      final rows = await db.query(
        'file_items',
        columns: ['id', 'local_path', 'markdown_path'],
      );
      for (final row in rows) {
        for (final value in [row['local_path'], row['markdown_path']]) {
          final stored = ManagedFilePaths.normalizeStored('${value ?? ''}');
          if (stored.isEmpty) continue;
          if (!ManagedFilePaths.isSafeKnowledgeRelative(stored)) {
            throw const DataBackupException(
              'The restored database has an invalid attachment reference.',
            );
          }
          final parts = p.posix.split(stored);
          final file = File(p.joinAll([knowledgePath, ...parts.skip(1)]));
          if (!await file.exists()) {
            throw const DataBackupException(
              'The restored database references a missing attachment.',
            );
          }
        }
      }
    } catch (error) {
      if (error is DataBackupException) rethrow;
      throw const DataBackupException(
        'The restored data could not be verified.',
      );
    } finally {
      await db?.close();
    }
  }

  Future<void> _copyDatabaseFiles(String databasePath, Directory target) async {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final source = File(databasePath + suffix);
      if (await source.exists()) {
        await source.copy(
          p.join(target.path, p.basename(databasePath) + suffix),
        );
      }
    }
  }

  Future<void> _installDatabase(File source, String databasePath) async {
    final parent = Directory(p.dirname(databasePath));
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final staged = File('$databasePath.restoring');
    await source.copy(staged.path);
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final file = File(databasePath + suffix);
      if (await file.exists()) {
        await file.delete();
      }
    }
    await staged.rename(databasePath);
  }

  Future<void> _extractKnowledge(Archive archive, Directory target) async {
    for (final entry in archive.files) {
      if (!entry.isFile || !entry.name.startsWith(_knowledgeEntryPrefix)) {
        continue;
      }
      final relativePath = entry.name.substring(_knowledgeEntryPrefix.length);
      if (relativePath.isEmpty || !_isSafeRelativePath(relativePath)) {
        throw const DataBackupException(
          'The backup contains an invalid attachment path.',
        );
      }
      final output = File(
        p.joinAll([target.path, ...p.posix.split(relativePath)]),
      );
      final normalizedTarget = p.normalize(target.path);
      final normalizedOutput = p.normalize(output.path);
      if (!p.isWithin(normalizedTarget, normalizedOutput)) {
        throw const DataBackupException(
          'The backup contains an invalid attachment path.',
        );
      }
      if (!await output.parent.exists()) {
        await output.parent.create(recursive: true);
      }
      await output.writeAsBytes(entry.content, flush: true);
    }
  }

  bool _isSafeRelativePath(String value) {
    return isSafeKnowledgeArchivePath(value);
  }

  static final _windowsReservedNames = <String>{
    'CON',
    'PRN',
    'AUX',
    'NUL',
    r'CONIN$',
    r'CONOUT$',
    for (var i = 1; i <= 9; i++) 'COM$i',
    for (var i = 1; i <= 9; i++) 'LPT$i',
  };

  /// Validates a `knowledge/` archive entry. Structural traversal is rejected
  /// everywhere; Windows-only aliases/device names are rejected on Windows so
  /// POSIX backups with legal historical names remain restorable there.
  static bool isSafeKnowledgeArchivePath(String value, {bool? windows}) {
    final checkWindows = windows ?? Platform.isWindows;
    if (value.isEmpty ||
        value.contains('\\') ||
        value.startsWith('/') ||
        p.posix.isAbsolute(value) ||
        value.runes.any((rune) => rune < 0x20 || rune == 0x7f)) {
      return false;
    }
    for (final part in value.split('/')) {
      if (part.isEmpty || part == '.' || part == '..') {
        return false;
      }
      if (checkWindows &&
          (part.contains(':') ||
              RegExp(r'^[A-Za-z]:').hasMatch(part) ||
              part.endsWith('.') ||
              part.endsWith(' ') ||
              _windowsReservedNames.contains(_windowsDeviceStem(part)))) {
        return false;
      }
    }
    return true;
  }

  static String _windowsDeviceStem(String part) {
    var stem = part.replaceFirst(RegExp(r'[. ]+$'), '');
    final dot = stem.indexOf('.');
    if (dot >= 0) stem = stem.substring(0, dot);
    return stem.replaceFirst(RegExp(r'[. ]+$'), '').toUpperCase();
  }

  Future<bool> _pauseAndroidWriters() async {
    if (!Platform.isAndroid) return false;
    try {
      final paused = await _backupLockChannel.invokeMethod<bool>('pause');
      if (paused != true) {
        throw const DataBackupException(
          'Background tasks are still writing data. Try again in a moment.',
        );
      }
      return true;
    } on MissingPluginException {
      throw const DataBackupException(
        'Could not pause background writers before restore.',
      );
    } on PlatformException {
      throw const DataBackupException(
        'Could not pause background writers before restore.',
      );
    }
  }

  Future<void> _resumeAndroidWriters() async {
    try {
      await _backupLockChannel.invokeMethod<void>('resume');
    } on MissingPluginException {
      // Non-Android hosts have no background writer to resume.
    } on PlatformException {
      // Best effort; the scheduler also resumes on the next app action.
    }
  }

  Future<Directory> _knowledgeDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, ManagedFilePaths.knowledgeDirName));
  }

  String _manifestJson() {
    return const JsonEncoder.withIndent('  ').convert({
      'format': _manifestFormat,
      'format_version': _manifestVersion,
      'database_version': LocalDatabase.currentVersion,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'includes': ['database', 'knowledge'],
    });
  }

  String _defaultBackupFileName() {
    final now = DateTime.now();
    final date =
        '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}';
    final time =
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}';
    return 'recordmytime-backup-$date-$time.zip';
  }
}
