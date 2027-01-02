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
import 'note_media.dart';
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
  static bool _busy = false;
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

  static final _local = LocalDatabase.instance;

  Future<T> _single<T>(Future<T> Function() action) async {
    if (_busy) {
      throw const DataBackupException(
        'A restore or export is already in progress.',
      );
    }
    _busy = true;
    try {
      return await action();
    } on RestoreRecoveryException catch (error) {
      throw DataBackupException(error.message);
    } on FileSystemException catch (error) {
      throw DataBackupException(error.message);
    } on DatabaseException {
      throw const DataBackupException('The backup database is not compatible.');
    } finally {
      _busy = false;
    }
  }

  // Acquire in one order for both directions. Each successful acquisition
  // registers its release immediately, including failure during setup.
  Future<T> _withSnapshot<T>(
    String basePath,
    Future<T> Function(LocalDatabaseLease, RestoreJournalLease) action, {
    bool restoring = false,
  }) async {
    final sync = CloudSyncService.instance;
    final releases = <FutureOr<void> Function()>[];
    var committed = false;
    try {
      await sync.enterMaintenance();
      releases.add(() => sync.leaveMaintenance(aborted: !committed));
      try {
        await AppMaintenance.lockAndDrain(timeout: maintenanceDrainTimeout);
      } catch (_) {
        throw const DataBackupException(
          'Could not pause local writes before backup.',
        );
      }
      releases.add(AppMaintenance.unlock);
      if (await _pauseAndroidWriters()) releases.add(_resumeAndroidWriters);
      final lease = await _local.beginExclusiveMaintenance();
      releases.add(() => _local.endExclusiveMaintenance(lease));
      final result = await RestoreJournal.runWithJournalLock((journal) async {
        await _local.runExclusive(lease, _local.close);
        await NotePersistenceService.closeBackup();
        await RestoreJournal.recoverIfNeeded(
          basePath: basePath,
          lease: journal,
        );
        return action(lease, journal);
      });
      committed = restoring;
      return result;
    } finally {
      final errors = <Object>[];
      for (final release in releases.reversed) {
        try {
          await release();
        } catch (error) {
          errors.add(error);
        }
      }
      if (errors.isNotEmpty) {
        final status = committed
            ? 'Restore committed; cleanup failed'
            : 'Backup cleanup failed';
        throw DataBackupException('$status: ${errors.join("; ")}');
      }
    }
  }

  Future<DataBackupResult?> exportAllData() => _single(() async {
    final basePath = await ManagedFilePaths.basePath();
    final tempDir = await getTemporaryDirectory();
    final tempFile = File(
      p.join(
        tempDir.path,
        'recordmytime-backup-${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    try {
      await _withSnapshot(basePath, (lease, _) async {
        await _stage('exportGateHeld');
        await _local.runExclusive(lease, () async {
          final db = await _local.database;
          try {
            await ManagedFileCleanup.drainWith(db, basePath);
            await _checkIntegrity(db);
            await _validateSchema(db);
            await _validateAttachments(
              db,
              await _knowledgeDirectory(),
              basePath,
            );
          } finally {
            await _local.close();
          }
        });
        final encoder = ZipFileEncoder();
        var encoderOpen = false;
        try {
          encoder.create(tempFile.path);
          encoderOpen = true;
          encoder.addArchiveFile(
            ArchiveFile.string(_manifestPath, _manifestJson()),
          );
          await encoder.addFile(
            File(await _local.databasePath),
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
      });
      // The ZIP is now independent of the live store. Never hold writer
      // permissions while waiting on the system file picker.
      final bytes = await tempFile.readAsBytes();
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
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete().catchError((_) => tempFile);
      }
    }
  });

  Future<DataRestoreResult?> importAllData() => _single(() async {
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
      final databasePath = await _local.databasePath;

      return await _withSnapshot(basePath, (lease, journalLease) async {
        await RestoreJournal.deleteDirectory(basePath);
        final journal = <String, dynamic>{
          'format_version': 1,
          'phase': 'staging',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'database_path': databasePath,
          'knowledge_path': knowledgePath,
          'had_database': false,
          'had_knowledge': false,
        };
        await RestoreJournal.writeJournal(basePath, journal);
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
          journal['phase'] = 'copying_database';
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
          await _stage('oldBackedUp');

          await RestoreJournal.writeMarker(
            RestoreJournal.databaseTouchedMarker(basePath),
          );
          journal['phase'] = 'old_database_saved';
          await RestoreJournal.writeJournal(basePath, journal);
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
          await _local.runExclusive(lease, () async {
            await (await _local.database).rawQuery('SELECT 1');
          });
          await _stage('afterReopen');

          journal['phase'] = 'committed';
          await RestoreJournal.writeJournal(basePath, journal);
          try {
            await RestoreJournal.cleanupCommitted(basePath);
          } catch (_) {
            // The committed journal is cleaned up on the next database open.
          }
          return DataRestoreResult(path: pickedPath);
        } catch (error) {
          try {
            await _local.runExclusive(lease, _local.close);
            await NotePersistenceService.closeBackup();
            await RestoreJournal.rollbackTrustedInProcess(
              basePath,
              journal,
              journalLease,
            );
          } on RestoreRecoveryException catch (recovery) {
            throw DataBackupException(recovery.message);
          } catch (_) {
            // Retain the journal and copies for startup recovery.
            throw const DataBackupException(
              'Restore interrupted; recovery pending.',
            );
          }
          if (error is DataBackupException) rethrow;
          throw const DataBackupException('Could not restore the backup.');
        } finally {
          RestoreJournal.endSwitch();
        }
      }, restoring: true);
    } finally {
      await archive.clear();
    }
  });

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
      await _validateAttachments(
        db,
        knowledgeDirectory,
        basePath,
        normalize: true,
      );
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

  Future<void> _validateAttachments(
    Database db,
    Directory knowledgeDirectory,
    String basePath, {
    bool normalize = false,
  }) async {
    try {
      await NoteMedia.validateAll(db);
    } catch (_) {
      throw const DataBackupException(
        'The backup contains missing or damaged note attachments.',
      );
    }
    final rows = await db.query(
      'file_items',
      columns: ['id', 'local_path', 'markdown_path'],
    );
    for (final row in rows) {
      final changes = <String, String>{};
      for (final field in ['local_path', 'markdown_path']) {
        final value = '${row[field] ?? ''}';
        final path = await _normalizeRestoredPath(
          value,
          knowledgeDirectory,
          basePath,
        );
        if (normalize && path != value) changes[field] = path;
      }
      if (changes.isNotEmpty) {
        await db.update(
          'file_items',
          changes,
          where: 'id=?',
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
      await _validateAttachments(
        db,
        Directory(knowledgePath),
        p.dirname(knowledgePath),
      );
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
