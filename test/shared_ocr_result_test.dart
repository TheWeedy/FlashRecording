import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/features/files/data/share_inbox.dart';
import 'package:recordmytime/models/file_item.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class MobileOcrLibrary extends FileLibraryService {
  @override
  bool get supportsImageOcr => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'shared images store engine text, distinguish failures and retry in place',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      final dir = await Directory.systemTemp.createTemp('shared-ocr-result-');
      await databaseFactory.setDatabasesPath(dir.path);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const ocr = MethodChannel('recordmytime/share_ocr');
      messenger.setMockMethodCallHandler(paths, (_) async => dir.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(ocr, null);
        await LocalDatabase.instance.close();
        await dir.delete(recursive: true);
      });
      final source = await File(
        '${dir.path}/staged.tmp',
      ).writeAsBytes(img.encodePng(img.Image(width: 16, height: 24)));

      final library = MobileOcrLibrary();
      final inbox = ShareInbox(library);
      final notices = <(int, int)>[];
      inbox.onAdded = (added, failed) => notices.add((added, failed));
      final updates = <String>[];
      final subscription = FileLibraryService.sharedOcrUpdates.listen(
        updates.add,
      );
      addTearDown(subscription.cancel);
      var recognitionCalls = 0;
      var resultMode = 'raw';
      messenger.setMockMethodCallHandler(ocr, (call) async {
        if (call.method == 'vision#closeTextRecognizer') return null;
        expect(call.method, 'vision#startTextRecognizer');
        recognitionCalls++;
        final path = (call.arguments['imageData'] as Map)['path'] as String;
        expect(await File(path).exists(), isTrue);
        final script = call.arguments['script'] as int;
        if (resultMode == 'failure') {
          throw PlatformException(code: 'test_detector_failure');
        }
        if (resultMode == 'blank') return {'text': '', 'blocks': []};
        if (resultMode == 'short' && script == 1) {
          return {'text': '', 'blocks': []};
        }
        if (resultMode == 'raw') return {'text': '记录 Alpha 42', 'blocks': []};
        final rect = {'left': 0.0, 'top': 0.0, 'right': 20.0, 'bottom': 10.0};
        final line = {
          'text': '7',
          'rect': rect,
          'points': <Object>[],
          'recognizedLanguages': <String>[],
          'elements': <Object>[],
          'confidence': 1.0,
          'angle': 0.0,
        };
        return {
          'text': '7',
          'blocks': [
            {
              ...line,
              'lines': [line],
            },
          ],
        };
      });

      Future<FileItem> share(String id) async {
        final batch = {
          'id': id,
          'files': [
            {
              'path': source.path,
              'name': 'no-extension',
              'mime': 'application/octet-stream',
            },
          ],
          'text': '',
          'failed': 0,
        };
        await Future.wait([inbox.receive(batch), inbox.receive(batch)]);
        await inbox.processing;
        return (await library.loadItems()).first;
      }

      final raw = await share('raw');
      expect(raw.kind, FileItemKind.image);
      expect(raw.plainTextPreview, '记录 Alpha 42');
      expect(
        await raw.loadTextContent(includeMetadata: true),
        contains('ocr_status: recognized'),
      );
      expect(updates, [raw.id]);
      expect(recognitionCalls, 2);

      resultMode = 'failure';
      final failed = await share('failure');
      expect(failed.markdownPath, isEmpty);
      expect(failed.plainTextPreview, FileLibraryService.sharedOcrFailure);
      expect(await File(failed.localPath).exists(), isTrue);

      resultMode = 'short';
      await library.processSharedFile(failed.id);
      final retried = (await library.findById(failed.id))!;
      expect(retried.plainTextPreview, '7');
      expect(retried.localPath, failed.localPath);

      resultMode = 'blank';
      final blank = await share('blank');
      expect(
        await blank.loadTextContent(includeMetadata: true),
        contains('ocr_status: empty'),
      );
      expect(await library.loadItems(), hasLength(3));
      expect(updates, [raw.id, failed.id, failed.id, blank.id]);
      expect(recognitionCalls, 8);
      expect(notices, [(1, 0), (1, 0), (1, 0)]);
    },
  );
}
