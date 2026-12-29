import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/features/files/data/share_inbox.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

class PausedLibrary extends FileLibraryService {
  final gate = Completer<void>();
  final jobs = <String>[];
  @override
  Future<void> processSharedFile(String id) async {
    jobs.add(id);
    await gate.future;
    await super.processSharedFile(id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'initial plus live replay, repeated paths, same-name images and later shares',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      final dir = await Directory.systemTemp.createTemp('rmt-share-test');
      await databaseFactory.setDatabasesPath(dir.path);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const provider = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(provider, (_) async => dir.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(provider, null);
        messenger.setMockMethodCallHandler(ShareInbox.channel, null);
        ShareInbox.channel.setMethodCallHandler(null);
        await LocalDatabase.instance.close();
        await dir.delete(recursive: true);
      });
      final library = PausedLibrary();
      final inbox = ShareInbox(library);
      final notices = <(int, int)>[];
      inbox.onAdded = (n, failed) => notices.add((n, failed));
      final first = await File('${dir.path}/one').writeAsBytes([1]);
      final second = await File('${dir.path}/two').writeAsBytes([2]);
      final pdf = PdfDocument();
      pdf.pages.add().graphics.drawString(
        'Share OCR check',
        PdfStandardFont(PdfFontFamily.helvetica, 12),
      );
      final doc = await File('${dir.path}/pdf').writeAsBytes(await pdf.save());
      pdf.dispose();
      Map entry(File file, String name) => {
        'name': name,
        'path': file.path,
        'mime': '*/*',
      };
      final a = entry(first, 'photo.png');
      final batch = {
        'id': 'one',
        'files': [a, a, entry(second, 'photo.png'), entry(doc, 'paper.pdf')],
        'text': '',
        'failed': 0,
      };
      messenger.setMockMethodCallHandler(
        ShareInbox.channel,
        (_) async => [batch],
      );
      await inbox.start();
      await Future.wait([
        inbox.receive(batch),
        inbox.receive(batch),
        inbox.imports,
      ]);
      expect(notices, [(3, 0)]);
      await Future<void>.delayed(Duration.zero);
      expect(library.jobs.length, 1);
      expect(await library.loadItems(), hasLength(3));
      await inbox.receive({
        ...batch,
        'id': 'two',
        'files': [a],
      });
      await inbox.receive(batch);
      expect(notices, [(3, 0), (1, 0)]);
      final rows = await library.loadItems();
      expect(rows, hasLength(4));
      expect(rows.map((e) => e.localPath).toSet(), hasLength(4));
      expect(Directory('${dir.path}/knowledge/files').listSync(), hasLength(4));
      expect(rows.every((e) => e.markdownPath.isEmpty), isTrue);
      expect(
        await Future.wait(
          rows
              .where((e) => e.title == "photo.png")
              .map((e) => File(e.localPath).readAsBytes()),
        ),
        unorderedEquals([
          [1],
          [1],
          [2],
        ]),
      );
      library.gate.complete();
      await inbox.processing;
      expect(library.jobs.toSet(), hasLength(4));
      expect(library.jobs, hasLength(4));
      expect(await library.loadItems(), hasLength(4));
      expect(
        (await library.findById(
          rows.firstWhere((e) => e.title == 'paper.pdf').id,
        ))!.plainTextPreview,
        contains('Share OCR check'),
      );
      expect(notices, [(3, 0), (1, 0)]);
    },
  );
}
