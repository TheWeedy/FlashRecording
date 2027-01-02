import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:recordmytime/features/files/data/file_library_service.dart';
import 'package:recordmytime/features/files/presentation/file_detail_screen.dart';
import 'package:recordmytime/main.dart' show parseSharedDocument;
import 'package:recordmytime/models/file_item.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

class _MobileLibrary extends FileLibraryService {
  @override
  bool get supportsImageOcr => true;
}

// Only the in-process loopback server below receives requests.
class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const provider = MethodChannel('plugins.flutter.io/path_provider');
  const worker = MethodChannel('recordmytime/document_parser');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory folder;
  final library = _MobileLibrary();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    folder = await Directory.systemTemp.createTemp('rmt-documents-');
    await databaseFactory.setDatabasesPath(folder.path);
    messenger.setMockMethodCallHandler(provider, (_) async => folder.path);
    parseSharedDocument();
  });
  tearDownAll(() async {
    worker.setMethodCallHandler(null);
    messenger.setMockMethodCallHandler(provider, null);
    await LocalDatabase.instance.close();
    await folder.delete(recursive: true);
  });

  Future<dynamic> parse(String kind, String source) async {
    final reply = await messenger.handlePlatformMessage(
      worker.name,
      worker.codec.encodeMethodCall(MethodCall(kind, source)),
      null,
    );
    return worker.codec.decodeEnvelope(reply!);
  }

  Future<File> pdf(String name, List<String> pages) async {
    final document = PdfDocument();
    for (final text in pages) {
      final page = document.pages.add();
      if (text.isNotEmpty) {
        page.graphics.drawString(
          text,
          PdfStandardFont(PdfFontFamily.helvetica, 12),
        );
      }
    }
    final bytes = await document.save();
    document.dispose();
    return File('${folder.path}/$name').writeAsBytes(bytes);
  }

  test(
    'PDF labelled PNG: preserve bytes, extract selectable text, retry on same row',
    () async {
      final source = await pdf('preview.png', [
        'First page 123',
        'Last page 456',
      ]);
      final input = await source.readAsBytes();
      final item = await library.addFile(
        source.path,
        mimeType: 'image/png',
        sharedName: 'preview.png',
      );
      expect(item.kind, FileItemKind.pdf);
      expect(item.title, 'preview.pdf');
      expect(item.mimeType, 'application/pdf');
      expect(item.localPath, endsWith('.pdf'));
      expect(await item.loadTextContent(), item.plainTextPreview);
      expect(await parse('pdf', item.localPath), [
        'First page 123',
        'Last page 456',
      ]);
      final before = (await library.loadItems()).length;
      await library.processSharedFile(item.id);
      final fresh = (await library.findById(item.id))!;
      final md = await fresh.loadTextContent(includeMetadata: true);
      expect(md, contains('pdf_capture_mode: selectable_text'));
      expect(md, contains('## Page 1\n\nFirst page 123'));
      expect(md, contains('## Page 2\n\nLast page 456'));
      expect(await File(fresh.localPath).readAsBytes(), input);
      await library.refreshPdfMarkdown(fresh);
      expect((await library.loadItems()).length, before);
      expect(await source.readAsBytes(), input);
      expect(
        Directory('${folder.path}/knowledge/pdf_pages').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'file picker with wrong extension and single-page PDF uses its text layer',
    () async {
      final source = await pdf('wrong.png', ['Single 42']);
      final item = await library.addFile(source.path);
      expect(item.kind, FileItemKind.pdf);
      expect(await item.loadTextContent(), contains('Single 42'));
      final original = await File(item.markdownPath).readAsString();
      await File(item.localPath).writeAsString('bad PDF in test folder');
      await expectLater(
        library.refreshPdfMarkdown(item),
        throwsA(isA<FileLibraryException>()),
      );
      expect(await File(item.markdownPath).readAsString(), original);
    },
  );

  test(
    'page positions retained for mixed PDFs, including empty first/last pages',
    () async {
      final source = await pdf('mixed.pdf', ['', 'Middle', '']);
      expect(await parse('pdf', source.path), ['', 'Middle', '']);
    },
  );

  test(
    'JPEG misreported as PNG and PNG named PDF stay images in original encoding',
    () async {
      final picture = img.Image(width: 12, height: 22);
      for (final (name, bytes, mime, ext) in [
        ('camera.png', img.encodeJpg(picture), 'image/jpeg', '.jpg'),
        ('paper.pdf', img.encodePng(picture), 'image/png', '.png'),
      ]) {
        final staged = await File('${folder.path}/$name').writeAsBytes(bytes);
        final item = await library.addFile(
          staged.path,
          sharedName: name,
          mimeType: 'image/png',
        );
        expect(item.mimeType, mime);
        expect(item.kind, FileItemKind.image);
        expect(item.localPath, endsWith(ext));
        expect(await File(item.localPath).readAsBytes(), bytes);
      }
    },
  );

  test(
    'web worker captures actual HTTP article, not a second file or image; refresh in place',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final url = 'http://127.0.0.1:${server.port}/article?q=27';
      var revision = 1;
      final body = '这是一篇用于本地回归测试的文章。网页正文应当提取到快照中，而不是识别为 PNG 图片。' * 4;
      server.listen((request) async {
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<html><head><title>Article</title></head><body>'
          '<article><h1>Article</h1><p>Revision $revision. $body</p></article></body></html>',
        );
        await request.response.close();
      });
      await HttpOverrides.runWithHttpOverrides(() async {
        final before = (await library.loadItems()).length;
        final data = await parse('web', url) as Map;
        expect(data['markdown'], contains('source: $url'));
        expect(data['markdown'], contains('Revision 1'));
        expect(data['preview'], contains('本地回归测试'));
        expect((await library.loadItems()).length, before);
        final item = await library.addSharedText('标题\n$url');
        expect(item.kind, FileItemKind.web);
        expect(item.originalUrl, url);
        expect(item.localPath, isEmpty);
        expect(item.title, '标题');
        revision = 2;
        final refreshed = await library.refreshWebpageMarkdownFromNetwork(item);
        expect(refreshed.id, item.id);
        expect(await refreshed.loadTextContent(), contains('Revision 2'));
        expect((await library.loadItems()).length, before + 1);
        final text = await library.addSharedText('普通文字 note');
        expect(text.kind, FileItemKind.text);
      }, _LocalHttp());
    },
  );
  test('local file URLs are never fetched as web pages', () async {
    await expectLater(
      library.parseDocument(const MethodCall('web', 'file:///tmp/tmp')),
      throwsA(isA<FileLibraryException>()),
    );
  });
  testWidgets(
    'failed webpage still has URL, Live Web and snapshot retry, not OCR controls',
    (tester) async {
      final now = DateTime.now();
      final item = FileItem(
        id: 'test',
        title: 'Title',
        kind: FileItemKind.web,
        mimeType: 'text/markdown',
        originalUrl: 'https://example.org/article',
        localPath: '',
        markdownPath: '',
        plainTextPreview: FileLibraryService.sharedWebFailure,
        sizeBytes: 0,
        createdAt: now,
        updatedAt: now,
        tags: const [],
      );
      await tester.pumpWidget(MaterialApp(home: FileDetailScreen(item: item)));
      await tester.pumpAndSettle();
      expect(find.textContaining('网页解析失败'), findsOneWidget);
      expect(find.byIcon(Icons.public), findsOneWidget);
      expect(find.byIcon(Icons.refresh), findsOneWidget);
      expect(find.textContaining('OCR'), findsNothing);
    },
  );
}
