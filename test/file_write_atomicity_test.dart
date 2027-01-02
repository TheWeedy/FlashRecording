import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/utils/managed_file_cleanup.dart';
import 'package:recordmytime/utils/managed_file_paths.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  const provider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late FileLibraryService library;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('rmt-file-atomic-');
    await databaseFactory.setDatabasesPath(dir.path);
    messenger.setMockMethodCallHandler(provider, (_) async => dir.path);
    library = FileLibraryService();
  });

  tearDown(() async {
    FileLibraryService.debugOnBeforeMarkdownPublish = null;
    FileLibraryService.debugOnAfterMarkdownPublishCommit = null;
    messenger.setMockMethodCallHandler(provider, null);
    await LocalDatabase.instance.close();
    await dir.delete(recursive: true);
  });

  Future<File> makePdf(String name, String text) async {
    final document = PdfDocument();
    final page = document.pages.add();
    page.graphics.drawString(
      text,
      PdfStandardFont(PdfFontFamily.helvetica, 12),
    );
    final bytes = await document.save();
    document.dispose();
    return File('${dir.path}/$name').writeAsBytes(bytes);
  }

  List<String> filesIn(String child) {
    final directory = Directory('${dir.path}/knowledge/$child');
    if (!directory.existsSync()) return const [];
    return directory
        .listSync()
        .whereType<File>()
        .map((file) => file.path)
        .toList()
      ..sort();
  }

  test('addText DB failure removes the newly written markdown file', () async {
    final db = await LocalDatabase.instance.database;
    await db.execute(
      "CREATE TRIGGER reject_file_insert BEFORE INSERT ON file_items BEGIN SELECT RAISE(ABORT, 'inject'); END",
    );
    await expectLater(
      library.addText(title: 'orphan', content: 'body'),
      throwsA(isA<DatabaseException>()),
    );
    expect(filesIn('text'), isEmpty);
    expect(await db.query('file_items'), isEmpty);
  });

  test(
    'addFile DB failure removes copied original and extracted markdown',
    () async {
      final db = await LocalDatabase.instance.database;
      final source = File('${dir.path}/sample.txt')
        ..writeAsStringSync('plain text');
      await db.execute(
        "CREATE TRIGGER reject_file_insert BEFORE INSERT ON file_items BEGIN SELECT RAISE(ABORT, 'inject'); END",
      );
      await expectLater(
        library.addFile(source.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(filesIn('files'), isEmpty);

      final pdf = await makePdf('paper.pdf', 'PDF body 123');
      await expectLater(
        library.addFile(pdf.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(filesIn('files'), isEmpty);
      expect(filesIn('text'), isEmpty);
      expect(await db.query('file_items'), isEmpty);
    },
  );

  test(
    'refreshPdfMarkdown DB failure keeps old file/preview and removes new temp file',
    () async {
      final pdf = await makePdf('doc.pdf', 'Refreshable text 77');
      final item = await library.addFile(pdf.path);
      expect(item.markdownPath, isNotEmpty);
      final oldPath = item.markdownPath;
      final oldContent = await File(oldPath).readAsString();
      final oldPreview = item.plainTextPreview;
      final beforeFiles = filesIn('text');
      final db = await LocalDatabase.instance.database;
      await db.execute(
        "CREATE TRIGGER reject_file_update BEFORE UPDATE ON file_items BEGIN SELECT RAISE(ABORT, 'inject'); END",
      );
      await expectLater(
        library.refreshPdfMarkdown(item),
        throwsA(isA<DatabaseException>()),
      );
      final unchanged = (await library.findById(item.id))!;
      expect(unchanged.markdownPath, oldPath);
      expect(unchanged.plainTextPreview, oldPreview);
      expect(await File(oldPath).readAsString(), oldContent);
      expect(filesIn('text'), beforeFiles);
      final tempLeftovers = Directory('${dir.path}/knowledge/text')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('${item.id}-'))
          .toList();
      expect(tempLeftovers, isEmpty);

      await db.execute('DROP TRIGGER reject_file_update');
      final refreshed = await library.refreshPdfMarkdown(unchanged);
      expect(refreshed.markdownPath, isNot(oldPath));
      expect(await File(refreshed.markdownPath).exists(), isTrue);
      expect(await File(oldPath).exists(), isFalse);
      expect(filesIn('text'), hasLength(1));
      expect(
        await refreshed.loadTextContent(includeMetadata: true),
        contains('Refreshable text 77'),
      );
    },
  );

  Future<void> installAfterInsertClearFailure(Database db) async {
    await db.execute(
      "CREATE TRIGGER seed_file_tombstone AFTER INSERT ON file_items BEGIN INSERT OR REPLACE INTO deleted_records(record_key, entity_type, entity_id, deleted_at) VALUES('file_item:' || NEW.id, 'file_item', NEW.id, '2026-01-01T00:00:00.000Z'); END",
    );
    await db.execute(
      "CREATE TRIGGER reject_clear_deletion BEFORE DELETE ON deleted_records BEGIN SELECT RAISE(ABORT, 'clear deletion failed'); END",
    );
  }

  test(
    'addText rolls back inserted row when clearDeletion fails and removes markdown',
    () async {
      final db = await LocalDatabase.instance.database;
      await installAfterInsertClearFailure(db);
      await expectLater(
        library.addText(title: 'atomic', content: 'body'),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query('file_items'), isEmpty);
      expect(await db.query('deleted_records'), isEmpty);
      expect(filesIn('text'), isEmpty);
    },
  );

  test(
    'addFile text/image/pdf rolls back row and removes copied/extracted files when clearDeletion fails',
    () async {
      final db = await LocalDatabase.instance.database;
      await installAfterInsertClearFailure(db);
      final textSource = File('${dir.path}/source.txt')
        ..writeAsStringSync('source text');
      await expectLater(
        library.addFile(textSource.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(filesIn('files'), isEmpty);
      expect(filesIn('text'), isEmpty);

      final png = img.encodePng(img.Image(width: 4, height: 4));
      final imageSource = File('${dir.path}/source.png')..writeAsBytesSync(png);
      await expectLater(
        library.addFile(imageSource.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(filesIn('files'), isEmpty);

      final pdf = await makePdf('source.pdf', 'PDF text 99');
      await expectLater(
        library.addFile(pdf.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(filesIn('files'), isEmpty);
      expect(filesIn('text'), isEmpty);
      expect(await db.query('file_items'), isEmpty);
      expect(await db.query('deleted_records'), isEmpty);
    },
  );

  test('publish exception after committed update preserves the referenced new markdown', () async {
    final pdf = await makePdf('commit.pdf', 'Committed text 88');
    final item = await library.addFile(pdf.path);
    final oldPath = item.markdownPath;
    FileLibraryService.debugOnAfterMarkdownPublishCommit = () async {
      throw StateError('post-commit failure');
    };
    try {
      await expectLater(
        library.refreshPdfMarkdown(item),
        throwsA(isA<StateError>()),
      );
    } finally {
      FileLibraryService.debugOnAfterMarkdownPublishCommit = null;
    }
    final current = (await library.findById(item.id))!;
    expect(current.markdownPath, isNot(oldPath));
    expect(await File(current.markdownPath).exists(), isTrue);
    expect(
      await current.loadTextContent(includeMetadata: true),
      contains('Committed text 88'),
    );
    final db = await LocalDatabase.instance.database;
    final row = (await db.query(
      'file_items',
      where: 'id = ?',
      whereArgs: [item.id],
    )).single;
    expect(row['markdown_path'], isNot(oldPath));
  });

  test(
    'publish failure before transaction removes unpublished markdown and keeps old file',
    () async {
      final pdf = await makePdf('before-tx.pdf', 'Before tx 11');
      final item = await library.addFile(pdf.path);
      final oldPath = item.markdownPath;
      FileLibraryService.debugOnBeforeMarkdownPublish = () async {
        throw StateError('before transaction');
      };
      try {
        await expectLater(
          library.refreshPdfMarkdown(item),
          throwsA(isA<StateError>()),
        );
      } finally {
        FileLibraryService.debugOnBeforeMarkdownPublish = null;
      }
      final current = (await library.findById(item.id))!;
      expect(current.markdownPath, oldPath);
      expect(await File(oldPath).exists(), isTrue);
      expect(filesIn('text'), [oldPath]);
    },
  );

  test(
    'publish failure preserves new markdown referenced via legacy absolute path',
    () async {
      final pdf = await makePdf('legacy-ref.pdf', 'Legacy ref 12');
      final item = await library.addFile(pdf.path);
      final other = await library.addText(title: 'other', content: 'other');
      final db = await LocalDatabase.instance.database;
      late File newFile;
      FileLibraryService.debugOnBeforeMarkdownPublish = () async {
        newFile = filesIn(
          'text',
        ).map(File.new).singleWhere(
          (f) => p.basename(f.path).startsWith('${item.id}-'),
        );
        final legacy =
            '/legacy/container/knowledge/text/${p.basename(newFile.path)}';
        await db.update(
          'file_items',
          {'local_path': legacy, 'markdown_path': legacy},
          where: 'id = ?',
          whereArgs: [other.id],
        );
        throw StateError('before transaction with legacy reference');
      };
      try {
        await expectLater(
          library.refreshPdfMarkdown(item),
          throwsA(isA<StateError>()),
        );
      } finally {
        FileLibraryService.debugOnBeforeMarkdownPublish = null;
      }
      expect(await newFile.exists(), isTrue);
      final row = (await db.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [other.id],
      )).single;
      expect(row['markdown_path'], startsWith('/legacy/container/knowledge/'));
    },
  );

  test('publish failure preserves symlink target outside knowledge', () async {
    final pdf = await makePdf('symlink.pdf', 'Symlink 13');
    final item = await library.addFile(pdf.path);
    final outside = File('${dir.path}/outside-target.txt')
      ..writeAsStringSync('outside');
    late String linkedPath;
    FileLibraryService.debugOnBeforeMarkdownPublish = () async {
      final candidate = filesIn('text').map(File.new).singleWhere(
        (f) => p.basename(f.path).startsWith('${item.id}-'),
      );
      linkedPath = candidate.path;
      await candidate.delete();
      await Link(linkedPath).create(outside.path);
      throw StateError('before transaction with symlink');
    };
    try {
      await expectLater(
        library.refreshPdfMarkdown(item),
        throwsA(isA<StateError>()),
      );
    } finally {
      FileLibraryService.debugOnBeforeMarkdownPublish = null;
    }
    expect(await outside.readAsString(), 'outside');
    expect(await FileSystemEntity.isLink(linkedPath), isTrue);
  });

  test(
    'symlinked preferred directory is skipped and cleanup does not delete outside target',
    () async {
      final pdf = await makePdf('link-dir.pdf', 'Link dir 14');
      final item = await library.addFile(pdf.path);
      final outside = Directory('${dir.path}/outside-dir')
        ..createSync(recursive: true);
      final outsideOld = File('${outside.path}/old.md')
        ..writeAsStringSync('outside old');
      final linkDir = Link('${dir.path}/knowledge/linkdir');
      await linkDir.create(outside.path);
      final db = await LocalDatabase.instance.database;
      await db.update(
        'file_items',
        {'markdown_path': 'knowledge/linkdir/old.md'},
        where: 'id = ?',
        whereArgs: [item.id],
      );
      final refreshed = await library.refreshPdfMarkdown(
        (await library.findById(item.id))!,
      );
      expect(
        p.isWithin('${dir.path}/knowledge/text', refreshed.markdownPath),
        isTrue,
      );
      expect(await File(refreshed.markdownPath).exists(), isTrue);
      expect(await outsideOld.readAsString(), 'outside old');
      expect(await linkDir.exists(), isTrue);
      final queued = await db.query('file_cleanup_queue');
      expect(queued, hasLength(1));
      expect(queued.single['path'], 'knowledge/linkdir/old.md');
      await linkDir.delete();
      final realDir = Directory('${dir.path}/knowledge/linkdir')
        ..createSync(recursive: true);
      final retriedOld = File('${realDir.path}/old.md')
        ..writeAsStringSync('safe old');
      await ManagedFileCleanup.drainWith(db, dir.path);
      expect(await retriedOld.exists(), isFalse);
      expect(await outsideOld.exists(), isTrue);
      expect(await db.query('file_cleanup_queue'), isEmpty);
    },
  );

  test(
    'symlinked default text directory is rejected before writing markdown',
    () async {
      final pdf = await makePdf('default-link.pdf', 'Default link 15');
      final item = await library.addFile(pdf.path);
      final textDir = Directory('${dir.path}/knowledge/text');
      await textDir.rename('${dir.path}/knowledge/text-original');
      final outside = Directory('${dir.path}/outside-default')
        ..createSync(recursive: true);
      await Link(textDir.path).create(outside.path);
      await expectLater(
        library.refreshPdfMarkdown(item),
        throwsA(isA<FileLibraryException>()),
      );
      expect(outside.listSync(), isEmpty);
      final current = (await library.findById(item.id))!;
      expect(current.markdownPath, contains('knowledge/text/'));
      expect(await Link(textDir.path).exists(), isTrue);
    },
  );

  test('cleanup drain preserves file referenced via legacy absolute path', () async {
    final shared = await library.addText(title: 'shared', content: 'body');
    final other = await library.addText(title: 'other', content: 'other');
    final db = await LocalDatabase.instance.database;
    final stored =
        (await db.query(
              'file_items',
              columns: ['markdown_path'],
              where: 'id = ?',
              whereArgs: [shared.id],
            )).single['markdown_path']
            as String;
    final legacy = '/legacy/container/$stored';
    await db.update(
      'file_items',
      {'local_path': legacy, 'markdown_path': legacy},
      where: 'id = ?',
      whereArgs: [other.id],
    );
    await db.delete('file_items', where: 'id = ?', whereArgs: [shared.id]);
    await ManagedFileCleanup.enqueue(
      db,
      [stored],
      timestamp: DateTime.now().toUtc().toIso8601String(),
    );
    await ManagedFileCleanup.drainWith(db, dir.path);
    expect(await File(shared.markdownPath).exists(), isTrue);
    expect(await db.query('file_cleanup_queue'), isEmpty);
  });

  test(
    'real commit exception preserves new markdown and recovers database connection',
    () async {
      final pdf = await makePdf('commit-fail.pdf', 'Commit fail 16');
      final item = await library.addFile(pdf.path);
      final oldPath = item.markdownPath;
      final db = await LocalDatabase.instance.database;
      await db.execute('PRAGMA foreign_keys = ON');
      await db.execute(
        'CREATE TABLE commit_parent(id INTEGER PRIMARY KEY)',
      );
      await db.execute(
        'CREATE TABLE commit_child(id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES commit_parent(id))',
      );
      await db.execute(
        "CREATE TRIGGER inject_commit_failure BEFORE UPDATE ON file_items BEGIN INSERT INTO commit_child(id, parent_id) VALUES (1, 999); END",
      );
      await db.execute('PRAGMA defer_foreign_keys = ON');
      Object? error;
      try {
        await library.refreshPdfMarkdown(item);
      } catch (e) {
        error = e;
      }
      expect(error, isNotNull);
      expect(error.toString(), contains('FOREIGN KEY constraint failed'));
      final current = (await library.findById(item.id))!;
      expect(current.markdownPath, oldPath);
      expect(await File(oldPath).exists(), isTrue);
      final generated = filesIn(
        'text',
      ).where((path) => p.basename(path).startsWith('${item.id}-')).toList();
      expect(generated, hasLength(1));
      expect(await File(generated.single).exists(), isTrue);
      final reopened = await LocalDatabase.instance.database;
      final row = (await reopened.query(
        'file_items',
        where: 'id = ?',
        whereArgs: [item.id],
      )).single;
      expect(row['markdown_path'], ManagedFilePaths.encode(oldPath, dir.path));
      await reopened.execute('DROP TRIGGER inject_commit_failure');
      expect(await reopened.rawQuery('SELECT 1'), isNotEmpty);
    },
  );

  test('cleanup drain follows legacy absolute queue entries', () async {
    final item = await library.addText(title: 'legacy queue', content: 'gone');
    final db = await LocalDatabase.instance.database;
    final stored =
        (await db.query(
              'file_items',
              columns: ['markdown_path'],
              where: 'id = ?',
              whereArgs: [item.id],
            )).single['markdown_path']
            as String;
    final file = File('${dir.path}/$stored');
    expect(await file.exists(), isTrue);
    await db.delete('file_items', where: 'id = ?', whereArgs: [item.id]);
    await db.insert('file_cleanup_queue', {
      'path': '/legacy/container/$stored',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await ManagedFileCleanup.drainWith(db, dir.path);
    expect(await file.exists(), isFalse);
    expect(await db.query('file_cleanup_queue'), isEmpty);
  });
}
