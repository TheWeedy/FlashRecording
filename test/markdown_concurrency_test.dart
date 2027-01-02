import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
    dir = await Directory.systemTemp.createTemp('rmt-md-concurrency-');
    await databaseFactory.setDatabasesPath(dir.path);
    messenger.setMockMethodCallHandler(provider, (_) async => dir.path);
    library = FileLibraryService();
  });

  tearDown(() async {
    FileLibraryService.debugOnBeforeMarkdownPublish = null;
    messenger.setMockMethodCallHandler(provider, null);
    await LocalDatabase.instance.close();
    await dir.delete(recursive: true);
  });

  String page(String revision) =>
      '<html><head><title>Article</title></head><body><article>'
      '<h1>Article $revision</h1><p>${List.filled(12, 'content $revision ').join()}</p>'
      '</article></body></html>';

  test(
    'concurrent markdown publishes clean every replaced path and keep one live file',
    () async {
      final item = await library.addWebpageFromHtml(
        inputUrl: 'https://example.org/a',
        html: page('initial'),
        sourceUrl: 'https://example.org/a',
        title: 'Article',
      );
      final initialPath = item.markdownPath;
      expect(await File(initialPath).exists(), isTrue);
      final firstEntered = Completer<void>();
      final releaseFirst = Completer<void>();
      var calls = 0;
      FileLibraryService.debugOnBeforeMarkdownPublish = () async {
        calls++;
        if (calls == 1) {
          firstEntered.complete();
          await releaseFirst.future;
        }
      };
      final first = library.refreshWebpageMarkdownFromHtml(
        item: item,
        html: page('first'),
        sourceUrl: 'https://example.org/a',
        title: 'Article',
      );
      try {
        await firstEntered.future.timeout(const Duration(seconds: 5));
        final second = await library.refreshWebpageMarkdownFromHtml(
          item: item,
          html: page('second'),
          sourceUrl: 'https://example.org/a',
          title: 'Article',
        );
        expect(
          await second.loadTextContent(includeMetadata: true),
          contains('content second'),
        );
        releaseFirst.complete();
        final firstResult = await first;
        expect(
          await firstResult.loadTextContent(includeMetadata: true),
          contains('content first'),
        );
        final current = (await library.findById(item.id))!;
        expect(
          await current.loadTextContent(includeMetadata: true),
          contains('content first'),
        );
        expect(current.updatedAt.isAfter(second.updatedAt), isTrue);
        final liveFiles = Directory(
          '${dir.path}/knowledge/web_markdown',
        ).listSync().whereType<File>().toList();
        expect(liveFiles, hasLength(1));
        expect(liveFiles.single.path, current.markdownPath);
        expect(await File(initialPath).exists(), isFalse);
        final db = await LocalDatabase.instance.database;
        expect(await db.query('file_cleanup_queue'), isEmpty);
      } finally {
        if (!releaseFirst.isCompleted) releaseFirst.complete();
      }
    },
  );

  test(
    'successful and failing concurrent publishes leave only the committed file',
    () async {
      final item = await library.addWebpageFromHtml(
        inputUrl: 'https://example.org/fail-overlap',
        html: page('initial'),
        sourceUrl: 'https://example.org/fail-overlap',
        title: 'Article',
      );
      final initialPath = item.markdownPath;
      final firstEntered = Completer<void>();
      final releaseFirst = Completer<void>();
      var calls = 0;
      FileLibraryService.debugOnBeforeMarkdownPublish = () async {
        calls++;
        if (calls == 1) {
          firstEntered.complete();
          await releaseFirst.future;
        }
      };
      final first = library.refreshWebpageMarkdownFromHtml(
        item: item,
        html: page('first-fails'),
        sourceUrl: 'https://example.org/fail-overlap',
        title: 'Article',
      );
      try {
        await firstEntered.future.timeout(const Duration(seconds: 5));
        await library.refreshWebpageMarkdownFromHtml(
          item: item,
          html: page('second-succeeds'),
          sourceUrl: 'https://example.org/fail-overlap',
          title: 'Article',
        );
        final db = await LocalDatabase.instance.database;
        await db.execute(
          "CREATE TRIGGER reject_failing_publish BEFORE UPDATE ON file_items BEGIN SELECT RAISE(ABORT, 'inject'); END",
        );
        releaseFirst.complete();
        await expectLater(first, throwsA(isA<DatabaseException>()));
        final current = (await library.findById(item.id))!;
        expect(
          await current.loadTextContent(includeMetadata: true),
          contains('content second-succeeds'),
        );
        final liveFiles = Directory(
          '${dir.path}/knowledge/web_markdown',
        ).listSync().whereType<File>().toList();
        expect(liveFiles, hasLength(1));
        expect(liveFiles.single.path, current.markdownPath);
        expect(await File(initialPath).exists(), isFalse);
        expect(await db.query('file_cleanup_queue'), isEmpty);
      } finally {
        if (!releaseFirst.isCompleted) releaseFirst.complete();
      }
    },
  );
}
