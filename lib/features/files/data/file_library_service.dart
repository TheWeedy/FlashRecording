import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'ocr_input_policy.dart';
import 'ocr_layout.dart';
import 'ocr_engine.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:html/parser.dart' as html_parser;
import 'package:html2md/html2md.dart' as html2md;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:reader_mode/reader_mode.dart' as reader_mode;
import 'package:sqflite/sqflite.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as syncfusion_pdf;

import '../../../app_info.dart';
import '../../../models/file_item.dart';
import '../../../utils/ai_service.dart';
import '../../../utils/app_maintenance.dart';
import '../../../utils/cloud_sync_service.dart';
import '../../../utils/deleted_record_service.dart';
import '../../../utils/local_database.dart';
import '../../../utils/managed_file_cleanup.dart';
import '../../../utils/managed_file_paths.dart';

enum ImageOcrLanguageMode { chineseEnglish, japaneseEnglish, englishOnly }

class FileLibraryException implements Exception {
  const FileLibraryException(this.message);

  final String message;

  @override
  String toString() => message;
}

class FileTitleBatchResult {
  const FileTitleBatchResult({
    required this.updatedCount,
    required this.skippedCount,
  });

  final int updatedCount;
  final int skippedCount;
}

class FileLibraryService {
  final DeletedRecordService _deletedRecordService = DeletedRecordService();
  final AiService _aiService = AiService();

  static final _sharedOcrUpdates = StreamController<String>.broadcast();
  static Stream<String> get sharedOcrUpdates => _sharedOcrUpdates.stream;
  static void notifySharedOcrUpdate(String id) {
    if (!_sharedOcrUpdates.isClosed) _sharedOcrUpdates.add(id);
  }

  @visibleForTesting
  static Future<void> Function()? debugOnAddTextBeforeUpsert;

  @visibleForTesting
  static Future<void> Function()? debugOnBeforeMarkdownPublish;

  @visibleForTesting
  static Future<void> Function()? debugOnAfterMarkdownPublishCommit;

  static int _markdownFileSequence = 0;

  bool get supportsImageOcr => Platform.isAndroid || Platform.isIOS;

  Future<List<FileItem>> loadItems({
    String query = '',
    String? tagId,
    bool archived = false,
  }) async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'file_items',
      where: archived ? 'archived_at IS NOT NULL' : 'archived_at IS NULL',
      orderBy: 'updated_at DESC',
    );
    final tagsByItemId = await _loadTagsByItemId(
      db,
      rows.map((row) => row['id'] as String),
    );
    final basePath = await ManagedFilePaths.basePath();
    final all = <FileItem>[];
    for (final row in rows) {
      final itemId = row['id'] as String;
      final item = _mapItem(row, tagsByItemId[itemId] ?? const [], basePath);
      if (tagId != null && !item.tags.any((tag) => tag.id == tagId)) {
        continue;
      }
      if (query.trim().isNotEmpty && !await _matchesQuery(item, query.trim())) {
        continue;
      }
      all.add(item);
    }
    return all;
  }

  Future<List<FileTag>> loadTags() async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'file_tags',
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    );
    return rows.map(_mapTag).toList();
  }

  Future<FileItem?> findById(String id) async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'file_items',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    final tagsByItemId = await _loadTagsByItemId(db, [id]);
    return _mapItem(
      rows.first,
      tagsByItemId[id] ?? const [],
      await ManagedFilePaths.basePath(),
    );
  }

  Future<List<FileItem>> loadAiTitlePendingItems() async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'file_items',
      // Title generation is one-shot; metadata updates must not requeue items.
      where: 'archived_at IS NULL AND ai_title_generated_at IS NULL',
      orderBy: 'updated_at DESC',
    );
    final tagsByItemId = await _loadTagsByItemId(
      db,
      rows.map((row) => row['id'] as String),
    );
    final basePath = await ManagedFilePaths.basePath();
    return rows.map((row) {
      final itemId = row['id'] as String;
      return _mapItem(row, tagsByItemId[itemId] ?? const [], basePath);
    }).toList();
  }

  Future<FileTitleBatchResult> generateAiTitlesForPendingFiles() {
    return AppMaintenance.guardWrite(() async {
      final items = await loadAiTitlePendingItems();
      if (items.isEmpty) {
        return const FileTitleBatchResult(updatedCount: 0, skippedCount: 0);
      }
      final titles = await _requestAiTitles(items);
      await _applyAiTitles(items, titles);
      return FileTitleBatchResult(updatedCount: items.length, skippedCount: 0);
    });
  }

  Future<FileItem> generateAiTitleForItem(FileItem item) {
    return AppMaintenance.guardWrite(() async {
      final titles = await _requestAiTitles([item]);
      await _applyAiTitles([item], titles);
      return await findById(item.id) ?? item;
    });
  }

  Future<FileItem> addText({required String title, required String content}) {
    return AppMaintenance.guardWrite(() async {
      final now = DateTime.now();
      final id = _newId();
      final directory = await _ensureDirectory('text');
      final file = File(p.join(directory.path, '$id.md'));
      final normalizedTitle = title.trim().isEmpty
          ? _firstLine(content, fallback: 'Untitled text')
          : title.trim();
      final markdown = '# $normalizedTitle\n\n$content';
      try {
        await file.writeAsString(markdown, flush: true);
        final item = FileItem(
          id: id,
          title: normalizedTitle,
          kind: FileItemKind.text,
          mimeType: 'text/markdown',
          originalUrl: '',
          localPath: file.path,
          markdownPath: file.path,
          plainTextPreview: _preview(content),
          sizeBytes: await file.length(),
          createdAt: now,
          updatedAt: now,
          tags: const [],
        );
        if (debugOnAddTextBeforeUpsert != null) {
          await debugOnAddTextBeforeUpsert!.call();
        }
        await _upsertItem(item);
        return item;
      } catch (_) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
        rethrow;
      }
    });
  }

  Future<FileItem> addSharedText(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FileLibraryException('Enter a webpage URL first.');
    }
    final sharedWebpage = _parseSharedWebpageText(trimmed);
    if (sharedWebpage != null) {
      return addWebpage(
        sharedWebpage.url,
        titleHint: sharedWebpage.title.isEmpty ? null : sharedWebpage.title,
      );
    }
    return addText(title: '', content: trimmed);
  }

  // Data only: the Android JobService owns the row and publishes the result
  // atomically. No UI, second insert, plugin registration or sync in this engine.
  Future<Object> parseDocument(MethodCall call) async {
    final source = call.arguments as String;
    switch (call.method) {
      case 'pdf':
        return readPdfPages(File(source));
      case 'web':
        final uri = Uri.tryParse(source);
        if (uri == null ||
            !uri.hasAuthority ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            !{'http', 'https'}.contains(uri.scheme)) {
          throw const FileLibraryException('The URL is not valid.');
        }
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 15);
        try {
          final html = await _downloadWebpage(
            client,
            source,
          ).timeout(const Duration(seconds: 40));
          final capture = await _captureMarkdown(html: html, url: source);
          if (capture.plainText.trim().isEmpty) {
            throw const FileLibraryException(
              'No readable text. Try Live Web capture.',
            );
          }
          return {
            'markdown': capture.markdown,
            'title': capture.title,
            'preview': _preview(capture.plainText),
          };
        } finally {
          client.close(force: true);
        }
      default:
        throw MissingPluginException();
    }
  }

  Future<FileItem> addWebpage(String inputUrl, {String? titleHint}) {
    return AppMaintenance.guardWrite(() async {
      final sharedWebpage = _parseSharedWebpageText(inputUrl.trim());
      final url = _normalizeUrl(sharedWebpage?.url ?? inputUrl);
      final effectiveTitleHint = (titleHint?.trim().isNotEmpty ?? false)
          ? titleHint!.trim()
          : sharedWebpage?.title;
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      try {
        final html = await _downloadWebpage(client, url);
        return _saveCapturedWebpage(
          url: url,
          captured: await _captureMarkdown(
            html: html,
            url: url,
            titleOverride: effectiveTitleHint,
          ),
        );
      } on SocketException {
        return _saveCapturedWebpage(
          url: url,
          captured: _fallbackWebpageCapture(
            url: url,
            titleOverride: effectiveTitleHint,
            reason: 'Could not reach this webpage.',
          ),
        );
      } on FormatException {
        throw const FileLibraryException('The URL is not valid.');
      } on FileLibraryException catch (error) {
        return _saveCapturedWebpage(
          url: url,
          captured: _fallbackWebpageCapture(
            url: url,
            titleOverride: effectiveTitleHint,
            reason: error.message,
          ),
        );
      } finally {
        client.close(force: true);
      }
    });
  }

  Future<FileItem> addWebpageFromHtml({
    required String inputUrl,
    required String html,
    required String sourceUrl,
    String? title,
  }) {
    return AppMaintenance.guardWrite(() async {
      final url = _normalizeUrl(
        sourceUrl.trim().isNotEmpty ? sourceUrl : inputUrl,
      );
      final captured = await _captureMarkdown(
        html: html,
        url: url,
        titleOverride: title,
        statusOverride: 'background_webview_dom',
      );
      if (!_hasEnoughCapturedText(captured)) {
        throw const FileLibraryException(
          'The background browser did not expose enough readable text yet.',
        );
      }
      return _saveCapturedWebpage(url: url, captured: captured);
    });
  }

  Future<FileItem> refreshWebpageMarkdownFromNetwork(FileItem item) {
    return AppMaintenance.guardWrite(() async {
      if (item.kind != FileItemKind.web || item.originalUrl.isEmpty) {
        throw const FileLibraryException('This item is not a webpage.');
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      try {
        final html = await _downloadWebpage(client, item.originalUrl);
        final captured = await _captureMarkdown(
          html: html,
          url: item.originalUrl,
          statusOverride: 'network_refresh',
        );
        if (!_hasEnoughCapturedText(captured)) {
          throw const FileLibraryException(
            'The refreshed page did not contain enough readable text. Try Live Web capture after the page finishes loading.',
          );
        }
        return _replaceWebpageMarkdown(item: item, captured: captured);
      } on SocketException {
        throw const FileLibraryException('Could not reach this webpage.');
      } finally {
        client.close(force: true);
      }
    });
  }

  Future<FileItem> refreshWebpageMarkdown(FileItem item) {
    return refreshWebpageMarkdownFromNetwork(item);
  }

  Future<FileItem> refreshWebpageMarkdownFromHtml({
    required FileItem item,
    required String html,
    required String sourceUrl,
    String? title,
  }) {
    return AppMaintenance.guardWrite(() async {
      if (item.kind != FileItemKind.web) {
        throw const FileLibraryException('This item is not a webpage.');
      }
      final captured = await _captureMarkdown(
        html: html,
        url: sourceUrl,
        titleOverride: title,
        statusOverride: 'live_web_dom',
      );
      if (!_hasEnoughCapturedText(captured)) {
        throw const FileLibraryException(
          'The live page did not expose enough readable text yet. Wait for the article to finish loading, scroll once if needed, then try again.',
        );
      }
      return _replaceWebpageMarkdown(item: item, captured: captured);
    });
  }

  Future<String> _downloadWebpage(HttpClient client, String url) async {
    final attempts = [
      _WebRequestProfile(
        userAgent: 'RecordMyTime/$appVersion',
        referer: Uri.parse(url).origin,
      ),
      _WebRequestProfile(
        userAgent:
            'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Version/4.0 Chrome/120.0.0.0 Mobile Safari/537.36 '
            'MicroMessenger/8.0.47',
        referer: 'https://mp.weixin.qq.com/',
      ),
    ];
    FileLibraryException? lastError;
    for (final profile in attempts) {
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set(HttpHeaders.userAgentHeader, profile.userAgent);
        request.headers.set(
          HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml',
        );
        request.headers.set(
          HttpHeaders.acceptLanguageHeader,
          'zh-CN,zh;q=0.9,en;q=0.7',
        );
        request.headers.set(HttpHeaders.refererHeader, profile.referer);
        final response = await request.close();
        if (response.headers.contentType?.mimeType == 'application/pdf' ||
            response.headers.contentType?.primaryType == 'image') {
          throw const FileLibraryException(
            'This link points to a file, not an HTML page.',
          );
        }
        final html = await response.transform(utf8.decoder).join();
        if (response.statusCode >= 200 && response.statusCode < 300) {
          if (_looksBlockedPage(html)) {
            lastError = const FileLibraryException(
              'The webpage appears to be blocked by anti-bot protection.',
            );
            continue;
          }
          return html;
        }
        lastError = FileLibraryException(
          'Webpage download failed with status ${response.statusCode}.',
        );
      } on SocketException {
        lastError = const FileLibraryException('Could not reach this webpage.');
      }
    }
    throw lastError ?? const FileLibraryException('Webpage download failed.');
  }

  Future<FileItem> addFile(
    String sourcePath, {
    String? mimeType,
    String? sharedName,
  }) {
    return AppMaintenance.guardWrite(() async {
      final source = File(sourcePath);
      if (!await source.exists()) {
        throw const FileLibraryException('The selected file no longer exists.');
      }
      final now = DateTime.now();
      final id = _newId();
      var name = p.basename(sharedName ?? sourcePath);
      final reported = (mimeType ?? '').split(';').first.trim().toLowerCase();
      final typeFromName = lookupMimeType(name);
      final header = await source.open();
      late final String? signature;
      try {
        final bytes = await header.read(1024);
        final sniffed = lookupMimeType('', headerBytes: bytes);
        signature = String.fromCharCodes(bytes).trimLeft().startsWith('%PDF-')
            ? 'application/pdf'
            : sniffed != null && sniffed.startsWith('image/')
            ? sniffed
            : null;
      } finally {
        await header.close();
      }
      final detectedMime =
          signature ??
          (reported.isEmpty ||
                  reported.endsWith('/*') ||
                  reported == 'application/octet-stream' ||
                  typeFromName == 'application/pdf'
              ? typeFromName ?? reported
              : reported);
      if (signature != null && signature != typeFromName) {
        final extension = extensionFromMime(signature);
        if (extension != null) {
          name = '${p.basenameWithoutExtension(name)}.$extension';
        }
      }
      final kind = _kindForMime(detectedMime, name);
      final ext = p.extension(name);
      final directory = await _ensureDirectory('files');
      final safeName = _safeFilename(
        '${id}_${p.basenameWithoutExtension(name)}$ext',
      );
      final copied = await source.copy(p.join(directory.path, safeName));
      try {
        if (kind == FileItemKind.pdf && sharedName == null) {
          return await _addCopiedPdf(
            id: id,
            copied: copied,
            originalName: name,
            mimeType: detectedMime.isEmpty ? 'application/pdf' : detectedMime,
            createdAt: now,
          );
        }
        if (kind == FileItemKind.image) {
          final originalName = name;
          if (supportsImageOcr && sharedName == null) {
            return await _addCopiedImage(
              id: id,
              copied: copied,
              originalName: originalName,
              mimeType: detectedMime,
              createdAt: now,
            );
          }
          return await _addCopiedImageWithoutOcr(
            id: id,
            copied: copied,
            originalName: originalName,
            mimeType: detectedMime,
            createdAt: now,
          );
        }
        final textContent = kind == FileItemKind.text
            ? await copied.readAsString().catchError((_) => '')
            : '';
        final item = FileItem(
          id: id,
          title: name,
          kind: kind,
          mimeType: detectedMime,
          originalUrl: '',
          localPath: copied.path,
          markdownPath: kind == FileItemKind.text ? copied.path : '',
          plainTextPreview: kind == FileItemKind.text
              ? _preview(textContent)
              : '${kind.label} file',
          sizeBytes: await copied.length(),
          createdAt: now,
          updatedAt: now,
          tags: const [],
        );
        await _upsertItem(item);
        return item;
      } catch (_) {
        try {
          if (await copied.exists()) await copied.delete();
        } catch (_) {}
        rethrow;
      }
    });
  }

  Future<FileItem> _addCopiedImage({
    required String id,
    required File copied,
    required String originalName,
    required String mimeType,
    required DateTime createdAt,
  }) async {
    final extracted = await _extractImageOcrMarkdown(
      copied,
      originalName,
      languageMode: ImageOcrLanguageMode.chineseEnglish,
    );
    final directory = await _ensureDirectory('text');
    final markdownFile = File(p.join(directory.path, '$id.md'));
    final ocrTitle = extracted.suggestedTitle;
    try {
      await markdownFile.writeAsString(extracted.markdown, flush: true);
      final item = FileItem(
        id: id,
        title: ocrTitle,
        kind: FileItemKind.image,
        mimeType: mimeType,
        originalUrl: '',
        localPath: copied.path,
        markdownPath: markdownFile.path,
        plainTextPreview: _preview(extracted.plainText),
        sizeBytes: await copied.length(),
        createdAt: createdAt,
        updatedAt: createdAt,
        tags: const [],
      );
      await _upsertItem(item);
      return item;
    } catch (_) {
      try {
        if (await markdownFile.exists()) await markdownFile.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<FileItem> _addCopiedImageWithoutOcr({
    required String id,
    required File copied,
    required String originalName,
    required String mimeType,
    required DateTime createdAt,
  }) async {
    final item = FileItem(
      id: id,
      title: originalName,
      kind: FileItemKind.image,
      mimeType: mimeType,
      originalUrl: '',
      localPath: copied.path,
      markdownPath: '',
      plainTextPreview: '${FileItemKind.image.label} file',
      sizeBytes: await copied.length(),
      createdAt: createdAt,
      updatedAt: createdAt,
      tags: const [],
    );
    await _upsertItem(item);
    return item;
  }

  Future<FileItem> _addCopiedPdf({
    required String id,
    required File copied,
    required String originalName,
    required String mimeType,
    required DateTime createdAt,
  }) async {
    final extracted = await _extractPdfMarkdown(copied, originalName);
    final directory = await _ensureDirectory('text');
    final markdownFile = File(p.join(directory.path, '$id.md'));
    try {
      await markdownFile.writeAsString(extracted.markdown, flush: true);
      final item = FileItem(
        id: id,
        title: originalName,
        kind: FileItemKind.pdf,
        mimeType: mimeType,
        originalUrl: '',
        localPath: copied.path,
        markdownPath: markdownFile.path,
        plainTextPreview: _preview(extracted.plainText),
        sizeBytes: await copied.length(),
        createdAt: createdAt,
        updatedAt: createdAt,
        tags: const [],
      );
      await _upsertItem(item);
      return item;
    } catch (_) {
      try {
        if (await markdownFile.exists()) await markdownFile.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> processSharedFile(String id) {
    return AppMaintenance.guardWrite(() async {
      final item = await findById(id);
      if (item == null || item.isArchived || item.markdownPath.isNotEmpty) {
        return;
      }
      try {
        if (item.kind == FileItemKind.image && supportsImageOcr) {
          await _refreshImageOcrMarkdownUnsafe(item, shared: true);
        } else if (item.kind == FileItemKind.pdf) {
          await _refreshPdfMarkdownUnsafe(item, shared: true);
        } else {
          return;
        }
        _sharedOcrUpdates.add(id);
      } on Exception {
        // Keep the original and allow the detail action to retry the same record.
        // Do not mark an interrupted job as an empty, successful OCR result.
        final db = await LocalDatabase.instance.database;
        await db.update(
          'file_items',
          {
            'plain_text_preview': sharedOcrFailure,
            'updated_at': DateTime.now().toIso8601String(),
          },
          where: "id = ? AND COALESCE(markdown_path, '') = ''",
          whereArgs: [id],
        );
        _sharedOcrUpdates.add(id);
        CloudSyncService.instance.scheduleSync();
      }
    });
  }

  static const sharedWebFailure =
      'Webpage capture failed. Retry or open Live Web.';
  static const sharedOcrFailure = 'Background OCR failed. Try updating OCR.';

  Future<FileItem> refreshPdfMarkdown(FileItem item, {bool shared = false}) {
    return AppMaintenance.guardWrite(
      () => _refreshPdfMarkdownUnsafe(item, shared: shared),
    );
  }

  Future<FileItem> _refreshPdfMarkdownUnsafe(
    FileItem item, {
    bool shared = false,
  }) async {
    if (item.kind != FileItemKind.pdf || item.localPath.isEmpty) {
      throw const FileLibraryException('This item is not a PDF.');
    }
    final file = File(item.localPath);
    if (!await file.exists()) {
      throw const FileLibraryException('The stored PDF file is missing.');
    }
    final extracted = await _extractPdfMarkdown(
      file,
      item.title,
      shared: shared,
    );
    if (extracted.failed ||
        (!extracted.hasText && item.markdownPath.isNotEmpty)) {
      throw const FileLibraryException('Could not extract text from this PDF.');
    }
    final markdownFile = await _writeUniqueMarkdown(
      itemId: item.id,
      preferredPath: item.markdownPath,
      directoryName: 'text',
      content: extracted.markdown,
    );
    return _publishMarkdownForItem(
      item: item,
      newFile: markdownFile,
      plainTextPreview: _preview(extracted.plainText),
      sizeBytes: null,
      updatedAt: DateTime.now().toIso8601String(),
    );
  }

  Future<_ExtractedPdf> _extractPdfMarkdown(
    File file,
    String title, {
    bool shared = false,
  }) async {
    final pages = await Isolate.run(() => readPdfPages(file));
    final selectable = _selectableMarkdown(file, title, pages);
    if (!supportsImageOcr ||
        pages.isNotEmpty && pages.every((s) => s.isNotEmpty)) {
      if (shared && selectable.failed) {
        throw const FileLibraryException(sharedOcrFailure);
      }
      return selectable;
    }

    final capturedAt = DateTime.now().toIso8601String();
    pdfx.PdfDocument? document;
    final pageSections = <String>[];
    final plainTextParts = <String>[];
    final failures = <String>[];
    try {
      document = await pdfx.PdfDocument.openFile(file.path);
      final directory = await _ensureDirectory('pdf_pages');
      for (
        var pageNumber = 1;
        pageNumber <= document.pagesCount;
        pageNumber++
      ) {
        final text = pages.elementAtOrNull(pageNumber - 1) ?? '';
        if (text.isNotEmpty) {
          pageSections.add('## Page $pageNumber\n\n$text');
          plainTextParts.add(text);
          continue;
        }
        pdfx.PdfPage? page;
        File? pageImageFile;
        try {
          page = await document.getPage(pageNumber);
          final renderScale = pdfOcrScale(page.width, page.height);
          final rendered = await page.render(
            width: page.width * renderScale,
            height: page.height * renderScale,
            format: pdfx.PdfPageImageFormat.jpeg,
            quality: 95,
          );
          if (rendered == null) {
            throw const FileLibraryException('Render returned empty image');
          }
          pageImageFile = File(
            p.join(
              directory.path,
              '${p.basenameWithoutExtension(file.path)}_page_$pageNumber.jpg',
            ),
          );
          await pageImageFile.writeAsBytes(rendered.bytes, flush: true);
          final extracted = await _extractImageOcrMarkdown(
            pageImageFile,
            '$title - page $pageNumber',
            screenshot: false,
            shared: shared,
            languageMode: ImageOcrLanguageMode.chineseEnglish,
          );
          final pageText = extracted.hasText ? extracted.plainText.trim() : '';
          final body = pageText.isEmpty
              ? 'No text was recognized on this page.'
              : pageText;
          pageSections.add('## Page $pageNumber\n\n$body');
          if (pageText.isNotEmpty) plainTextParts.add(pageText);
        } catch (error) {
          failures.add('page $pageNumber: $error');
          pageSections.add(
            '## Page $pageNumber\n\nText recognition failed on this page.',
          );
        } finally {
          await page?.close().catchError((_) {});
          if (pageImageFile != null) {
            await _deleteIfExists(pageImageFile.path);
          }
        }
      }

      if (shared && plainTextParts.isEmpty) {
        final fallback = selectable;
        if (fallback.hasText) return fallback;
        if (failures.isNotEmpty || fallback.failed) {
          throw const FileLibraryException(sharedOcrFailure);
        }
      }
      final pageCount = document.pagesCount;
      final body = pageSections.isEmpty
          ? 'No text was recognized in this PDF.'
          : pageSections.join('\n\n');
      final failureBlock = failures.isEmpty
          ? ''
          : '\n\n> OCR warnings: ${failures.join(' | ')}';
      return _ExtractedPdf(
        hasText: plainTextParts.isNotEmpty,
        plainText: plainTextParts.isEmpty ? body : plainTextParts.join('\n\n'),
        markdown:
            '''
---
title: ${_yamlValue(title)}
source_file: ${_yamlValue(file.path)}
captured_at: $capturedAt
page_count: $pageCount
pdf_capture_mode: ${selectable.hasText ? 'mixed' : 'page_image_ocr'}
ocr_status: ${plainTextParts.isEmpty ? 'empty' : 'recognized'}
scripts: [chinese, latin]
tags: []
---

# $title

$body$failureBlock
''',
      );
    } on FileLibraryException {
      rethrow;
    } catch (error) {
      final fallback = selectable;
      if (shared && !fallback.hasText) {
        throw const FileLibraryException(sharedOcrFailure);
      }
      return _ExtractedPdf(
        failed: fallback.failed,
        hasText: fallback.hasText,
        plainText: fallback.plainText,
        markdown: fallback.markdown.replaceFirst(
          'tags: []',
          'pdf_image_ocr_error: ${_yamlValue('$error')}\ntags: []',
        ),
      );
    } finally {
      await document?.close().catchError((_) {});
    }
  }

  /// A position is retained for every page, including scans. Page indices in
  /// Syncfusion start at zero; pdfx and the user-facing headings start at one.
  static Future<List<String>> readPdfPages(File file) async {
    syncfusion_pdf.PdfDocument? document;
    try {
      document = syncfusion_pdf.PdfDocument(
        inputBytes: await file.readAsBytes(),
      );
      final extractor = syncfusion_pdf.PdfTextExtractor(document);
      return List.generate(document.pages.count, (index) {
        try {
          final text = extractor
              .extractText(
                startPageIndex: index,
                endPageIndex: index,
                layoutText: true,
              )
              .replaceAll('\u0000', '')
              .trim();
          return RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)
              ? text
              : '';
        } catch (_) {
          return '';
        }
      });
    } catch (_) {
      return const [];
    } finally {
      document?.dispose();
    }
  }

  _ExtractedPdf _selectableMarkdown(
    File file,
    String title,
    List<String> pages,
  ) {
    final text = pages.where((s) => s.isNotEmpty).join('\n\n');
    final body = pages.isEmpty
        ? 'Could not extract text from this PDF.'
        : [
            for (final (index, value) in pages.indexed)
              '## Page ${index + 1}\n\n${value.isEmpty ? 'No selectable text was found on this page.' : value}',
          ].join('\n\n');
    return _ExtractedPdf(
      failed: pages.isEmpty,
      hasText: text.isNotEmpty,
      plainText: text.isEmpty ? body : text,
      markdown:
          '''---
title: ${_yamlValue(title)}
source_file: ${_yamlValue(file.path)}
captured_at: ${DateTime.now().toIso8601String()}
page_count: ${pages.isEmpty ? 'unknown' : pages.length}
pdf_capture_mode: ${pages.isEmpty ? 'failed' : 'selectable_text'}
tags: []
---

# $title

$body
''',
    );
  }

  Future<FileItem> refreshImageOcrMarkdown(
    FileItem item, {
    bool shared = false,
    OcrReview? review,
    ImageOcrLanguageMode languageMode = ImageOcrLanguageMode.chineseEnglish,
  }) {
    return AppMaintenance.guardWrite(
      () => _refreshImageOcrMarkdownUnsafe(
        item,
        shared: shared,
        review: review,
        languageMode: languageMode,
      ),
    );
  }

  Future<FileItem> _refreshImageOcrMarkdownUnsafe(
    FileItem item, {
    bool shared = false,
    OcrReview? review,
    ImageOcrLanguageMode languageMode = ImageOcrLanguageMode.chineseEnglish,
  }) async {
    if (!supportsImageOcr) {
      throw const FileLibraryException(
        'Image OCR is not available on this platform.',
      );
    }
    if (item.kind != FileItemKind.image || item.localPath.isEmpty) {
      throw const FileLibraryException('This item is not an image.');
    }
    final file = File(item.localPath);
    if (!await file.exists()) {
      throw const FileLibraryException('The stored image file is missing.');
    }
    final extracted = await _extractImageOcrMarkdown(
      file,
      item.title,
      review: review,
      shared: shared,
      preserveTitle: item.aiTitleGeneratedAt != null,
      languageMode: languageMode,
    );
    final markdownFile = await _writeUniqueMarkdown(
      itemId: item.id,
      preferredPath: item.markdownPath,
      directoryName: 'text',
      content: extracted.markdown,
    );
    return _publishMarkdownForItem(
      item: item,
      newFile: markdownFile,
      plainTextPreview: _preview(extracted.plainText),
      sizeBytes: null,
      updatedAt: DateTime.now().toIso8601String(),
      conditionalTitle: extracted.suggestedTitle,
    );
  }

  Future<_ExtractedOcr> _extractImageOcrMarkdown(
    File file,
    String title, {
    required ImageOcrLanguageMode languageMode,
    bool screenshot = true,
    bool preserveTitle = false,
    bool shared = false,
    OcrReview? review,
  }) async {
    final worker = shared || Platform.isAndroid
        ? const MethodChannel('recordmytime/share_ocr')
        : null;
    final timer = Stopwatch()..start();
    final engine = screenshot ? await loadOcrEngine() : OcrEngine.fast;
    final capturedAt = DateTime.now().toIso8601String();
    final directory = await _ensureDirectory('ocr_tiles');
    final (decoded, tiles) = await _prepareOcrTiles(file, directory);
    final imageWidth = decoded?.width;
    final imageHeight = decoded?.height;
    final usingTiles = tiles.length > 1 || tiles.first.file.path != file.path;
    final scripts = switch (languageMode) {
      ImageOcrLanguageMode.chineseEnglish => <TextRecognitionScript>[
        TextRecognitionScript.chinese,
        TextRecognitionScript.latin,
      ],
      ImageOcrLanguageMode.japaneseEnglish => <TextRecognitionScript>[
        TextRecognitionScript.japanese,
        TextRecognitionScript.latin,
      ],
      ImageOcrLanguageMode.englishOnly => <TextRecognitionScript>[
        TextRecognitionScript.latin,
      ],
    };
    final scriptNames = scripts.map((script) => script.name).toList();
    final lines = <OcrLine>[];
    final latinFixes = <int, String>{};
    final failures = <String>[];
    // Keep a last-resort copy of engine output when layout data is missing
    // or the screenshot filter removes every line. Use only one script per tile.
    final rawByTile = <int, String>{};
    var recognizedTiles = 0;
    var blockSerial = 0;
    try {
      for (var scriptIndex = 0; scriptIndex < scripts.length; scriptIndex++) {
        final script = scripts[scriptIndex];
        final isPrimaryScript = scriptIndex == 0;
        final recognizer = TextRecognizer(script: script);
        try {
          for (final tile in tiles) {
            late final RecognizedText recognized;
            try {
              final input = InputImage.fromFilePath(tile.file.path);
              if (worker == null) {
                recognized = await recognizer.processImage(input);
              } else {
                final result = await worker
                    .invokeMapMethod<dynamic, dynamic>(
                      'vision#startTextRecognizer',
                      {
                        'id': recognizer.id,
                        'imageData': input.toJson(),
                        'script': script.index,
                      },
                    )
                    .timeout(const Duration(seconds: 45));
                final raw = result?['text'];
                if (raw is String && _hasOcrText(raw)) {
                  rawByTile.putIfAbsent(tile.top, () => raw.trim());
                }
                recognized = RecognizedText.fromJson(result!);
              }
            } catch (error) {
              failures.add('${script.name} at y=${tile.top}: $error');
              continue;
            }
            recognizedTiles++;
            if (shared && _hasOcrText(recognized.text)) {
              rawByTile.putIfAbsent(tile.top, () => recognized.text.trim());
            }
            for (final block in recognized.blocks) {
              final currentBlock = blockSerial++;
              for (final line in block.lines) {
                final cleaned = _cleanOcrLine(
                  spaceOcrElements(
                    line.text,
                    line.elements.map(
                      (element) => (
                        text: element.text,
                        left: element.boundingBox.left,
                        right: element.boundingBox.right,
                      ),
                    ),
                    line.boundingBox.height,
                  ),
                );
                if (cleaned.isEmpty || _isLikelyOcrNoiseLine(cleaned)) {
                  continue;
                }
                final left = line.boundingBox.left / tile.scale;
                final top = tile.top + line.boundingBox.top / tile.scale;
                final right = line.boundingBox.right / tile.scale;
                final bottom = tile.top + line.boundingBox.bottom / tile.scale;
                if (!isPrimaryScript) {
                  final overlap = _overlappingOcrLine(
                    lines,
                    left: left,
                    top: top,
                    right: right,
                    bottom: bottom,
                  );
                  if (overlap != null) {
                    if (engine != OcrEngine.fast) {
                      final primary = lines[overlap];
                      final corrected = fuseLatin(
                        primary.text,
                        cleaned,
                        ((left + right) / 2 - primary.left) /
                            math.max(1.0, primary.right - primary.left),
                      );
                      if (corrected != primary.text) {
                        latinFixes[overlap] = corrected;
                      }
                    }
                    continue;
                  }
                  if (!_isUsefulSupplementalOcrLine(cleaned)) continue;
                }
                lines.add(
                  OcrLine(
                    text: cleaned,
                    left: left,
                    top: top,
                    right: right,
                    bottom: bottom,
                    blockIndex: currentBlock,
                  ),
                );
              }
            }
          }
        } catch (error) {
          failures.add('${script.name}: $error');
        } finally {
          final close = worker == null
              ? recognizer.close()
              : worker.invokeMethod<void>('vision#closeTextRecognizer', {
                  'id': recognizer.id,
                });
          await close.timeout(const Duration(seconds: 5)).catchError((_) {});
        }
      }
    } finally {
      if (usingTiles) {
        for (final tile in tiles) {
          await _deleteIfExists(tile.file.path);
        }
      }
    }
    List<String> paragraphs(List<OcrLine> source) => _reconstructOcrParagraphs(
      source,
      imageWidth: imageWidth,
      screenshot: screenshot,
    );
    final original = review == null ? null : paragraphs(lines);
    for (final entry in latinFixes.entries) {
      final line = lines[entry.key];
      lines[entry.key] = OcrLine(
        text: entry.value,
        left: line.left,
        top: line.top,
        right: line.right,
        bottom: line.bottom,
        blockIndex: line.blockIndex,
      );
    }
    var engines = await refineOcr(file, lines, engine);
    var parts = await _layoutOcrInWorker(lines, imageWidth, screenshot);
    if (parts.isEmpty && rawByTile.isNotEmpty) {
      final orderedTiles = rawByTile.keys.toList()..sort();
      parts = {for (final top in orderedTiles) rawByTile[top]!}.toList();
    }
    if (shared &&
        parts.isEmpty &&
        (recognizedTiles == 0 || failures.isNotEmpty)) {
      throw const FileLibraryException(sharedOcrFailure);
    }
    timer.stop();
    if (review != null && original != null) {
      if (parts.isEmpty) {
        throw const FileLibraryException(
          'No text was recognized in this image.',
        );
      }
      final useEnhanced = await review(
        original.join('\n\n'),
        parts.join('\n\n'),
        engines,
        timer.elapsedMilliseconds,
      );
      if (useEnhanced == null) throw const OcrCancelled();
      if (!useEnhanced) {
        parts = original;
        engines = 'ML Kit';
      }
    }
    final heading = preserveTitle || parts.isEmpty
        ? title
        : _titleFromOcr(ocrHeadline(parts, ''), title);
    final body = parts.isEmpty
        ? 'No text was recognized in this image.'
        : parts.join('\n\n');
    final status = parts.isEmpty ? 'empty' : 'recognized';
    final failureBlock = failures.isEmpty
        ? ''
        : '\n\n> OCR warnings: ${failures.join(' | ')}';
    return _ExtractedOcr(
      hasText: parts.isNotEmpty,
      suggestedTitle: heading,
      plainText: body,
      markdown:
          '''
---
title: ${_yamlValue(heading)}
source_file: ${_yamlValue(file.path)}
captured_at: $capturedAt
image_size: ${imageWidth == null || imageHeight == null ? 'unknown' : '${imageWidth}x$imageHeight'}
ocr_tiles: ${tiles.length}
ocr_engine: $engines
ocr_ms: ${timer.elapsedMilliseconds}
ocr_status: $status
scripts: [${scriptNames.join(', ')}]
tags: []
---

# $heading

${parts.isEmpty ? body : ocrMarkdownBody(parts, heading)}$failureBlock
''',
    );
  }

  Future<void> renameItem({required String id, required String title}) {
    return AppMaintenance.guardWrite(() async {
      final normalized = title.trim();
      if (normalized.isEmpty) {
        throw const FileLibraryException('File name cannot be empty.');
      }
      final db = await LocalDatabase.instance.database;
      final now = DateTime.now().toIso8601String();
      await db.update(
        'file_items',
        {'title': normalized, 'updated_at': now, 'ai_title_generated_at': now},
        where: 'id = ?',
        whereArgs: [id],
      );
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> renameTag({required String id, required String name}) {
    return AppMaintenance.guardWrite(() async {
      final normalized = name.trim();
      if (normalized.isEmpty) {
        throw const FileLibraryException('Tag name cannot be empty.');
      }
      final db = await LocalDatabase.instance.database;
      final existing = await db.query(
        'file_tags',
        where: 'LOWER(name) = LOWER(?) AND id <> ?',
        whereArgs: [normalized, id],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        throw const FileLibraryException(
          'A tag with this name already exists.',
        );
      }
      final now = DateTime.now().toIso8601String();
      await db.update(
        'file_tags',
        {'name': normalized, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _touchItemsWithTag(db, id, now);
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> deleteTag(String id) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final now = DateTime.now().toIso8601String();
      await db.transaction((txn) async {
        await _touchItemsWithTag(txn, id, now);
        await txn.delete(
          'file_item_tags',
          where: 'tag_id = ?',
          whereArgs: [id],
        );
        await txn.delete('file_tags', where: 'id = ?', whereArgs: [id]);
        await _deletedRecordService.recordDeletion(
          entityType: DeletedRecordService.entityFileTag,
          entityId: id,
          executor: txn,
        );
      });
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> archiveItems(Iterable<String> ids) {
    return AppMaintenance.guardWrite(() async {
      if (ids.isEmpty) {
        return;
      }
      final db = await LocalDatabase.instance.database;
      final placeholders = List.filled(ids.length, '?').join(',');
      await db.update(
        'file_items',
        {
          'archived_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id IN ($placeholders)',
        whereArgs: ids.toList(),
      );
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> restoreItems(Iterable<String> ids) {
    return AppMaintenance.guardWrite(() async {
      if (ids.isEmpty) {
        return;
      }
      final db = await LocalDatabase.instance.database;
      final placeholders = List.filled(ids.length, '?').join(',');
      await db.update(
        'file_items',
        {'archived_at': null, 'updated_at': DateTime.now().toIso8601String()},
        where: 'id IN ($placeholders)',
        whereArgs: ids.toList(),
      );
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> deleteItems(Iterable<String> ids) {
    return AppMaintenance.guardWrite(() async {
      if (ids.isEmpty) {
        return;
      }
      final idList = ids.toSet().toList(growable: false);
      final db = await LocalDatabase.instance.database;
      final placeholders = List.filled(idList.length, '?').join(',');
      await db.transaction((txn) async {
        final rows = await txn.query(
          'file_items',
          columns: ['local_path', 'markdown_path'],
          where: 'id IN ($placeholders)',
          whereArgs: idList,
        );
        final paths = <String>[];
        for (final row in rows) {
          final local = '${row['local_path'] ?? ''}';
          final markdown = '${row['markdown_path'] ?? ''}';
          if (local.isNotEmpty) paths.add(local);
          if (markdown.isNotEmpty && markdown != local) paths.add(markdown);
        }
        await txn.delete(
          'file_item_tags',
          where: 'file_item_id IN ($placeholders)',
          whereArgs: idList,
        );
        await txn.delete(
          'file_items',
          where: 'id IN ($placeholders)',
          whereArgs: idList,
        );
        for (final id in idList) {
          await _deletedRecordService.recordDeletion(
            entityType: DeletedRecordService.entityFileItem,
            entityId: id,
            executor: txn,
          );
        }
        await ManagedFileCleanup.enqueue(
          txn,
          paths,
          timestamp: DateTime.now().toUtc().toIso8601String(),
        );
      });
      CloudSyncService.instance.scheduleSync();
      try {
        await ManagedFileCleanup.drainUnsafe();
      } catch (_) {
        // Queue entries remain for startup/export retry; deletion is committed.
      }
    });
  }

  Future<FileTag> ensureTag(String name) {
    return AppMaintenance.guardWrite(() => _ensureTagUnsafe(name));
  }

  Future<FileTag> _ensureTagUnsafe(String name) async {
    final normalized = name.trim();
    if (normalized.isEmpty) {
      throw const FileLibraryException('Tag name cannot be empty.');
    }
    final db = await LocalDatabase.instance.database;
    final existing = await db.query(
      'file_tags',
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [normalized],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return _mapTag(existing.first);
    }
    final nextSortOrder =
        Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COALESCE(MAX(sort_order), -1) + 1 FROM file_tags',
          ),
        ) ??
        0;
    final tag = FileTag(
      id: _newId(),
      name: normalized,
      createdAt: DateTime.now(),
      sortOrder: nextSortOrder,
    );
    await db.insert('file_tags', {
      'id': tag.id,
      'name': tag.name,
      'created_at': tag.createdAt.toIso8601String(),
      'updated_at': tag.createdAt.toIso8601String(),
      'sort_order': tag.sortOrder,
    });
    CloudSyncService.instance.scheduleSync();
    return tag;
  }

  Future<void> reorderTags(List<String> orderedIds) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final now = DateTime.now().toIso8601String();
      final batch = db.batch();
      for (var index = 0; index < orderedIds.length; index++) {
        batch.update(
          'file_tags',
          {'sort_order': index, 'updated_at': now},
          where: 'id = ?',
          whereArgs: [orderedIds[index]],
        );
      }
      await batch.commit(noResult: true);
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> addTagToItems({
    required Iterable<String> itemIds,
    required String tagName,
  }) {
    return AppMaintenance.guardWrite(() async {
      final tag = await _ensureTagUnsafe(tagName);
      final db = await LocalDatabase.instance.database;
      final batch = db.batch();
      for (final itemId in itemIds) {
        batch.insert('file_item_tags', {
          'file_item_id': itemId,
          'tag_id': tag.id,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        batch.update(
          'file_items',
          {'updated_at': DateTime.now().toIso8601String()},
          where: 'id = ?',
          whereArgs: [itemId],
        );
      }
      await batch.commit(noResult: true);
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> setTagsForItem({
    required String itemId,
    required Iterable<String> tagIds,
  }) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final batch = db.batch();
      final now = DateTime.now().toIso8601String();
      batch.delete(
        'file_item_tags',
        where: 'file_item_id = ?',
        whereArgs: [itemId],
      );
      for (final tagId in tagIds) {
        batch.insert('file_item_tags', {
          'file_item_id': itemId,
          'tag_id': tagId,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      batch.update(
        'file_items',
        {'updated_at': now},
        where: 'id = ?',
        whereArgs: [itemId],
      );
      await batch.commit(noResult: true);
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<void> removeTagFromItems({
    required Iterable<String> itemIds,
    required String tagId,
  }) {
    return AppMaintenance.guardWrite(() async {
      if (itemIds.isEmpty) {
        return;
      }
      final db = await LocalDatabase.instance.database;
      final placeholders = List.filled(itemIds.length, '?').join(',');
      final ids = itemIds.toList();
      final now = DateTime.now().toIso8601String();
      await db.transaction((txn) async {
        await txn.delete(
          'file_item_tags',
          where: 'tag_id = ? AND file_item_id IN ($placeholders)',
          whereArgs: [tagId, ...ids],
        );
        final batch = txn.batch();
        for (final itemId in ids) {
          batch.update(
            'file_items',
            {'updated_at': now},
            where: 'id = ?',
            whereArgs: [itemId],
          );
        }
        await batch.commit(noResult: true);
      });
      CloudSyncService.instance.scheduleSync();
    });
  }

  Future<_CapturedWebpage> _captureMarkdown({
    required String html,
    required String url,
    String? titleOverride,
    String? statusOverride,
  }) async {
    reader_mode.Article? article;
    try {
      article = reader_mode.parse(html, baseUri: url);
    } catch (_) {
      article = null;
    }

    final document = html_parser.parse(html);
    final fallbackTitle = document.querySelector('title')?.text.trim();
    final title = (titleOverride?.trim().isNotEmpty ?? false)
        ? titleOverride!.trim()
        : (article?.title.trim().isNotEmpty ?? false)
        ? article!.title.trim()
        : (fallbackTitle?.isNotEmpty ?? false)
        ? fallbackTitle!
        : Uri.parse(url).host;
    final contentHtml = (article?.content.trim().isNotEmpty ?? false)
        ? article!.content
        : html;
    final markdownBody = html2md.convert(
      contentHtml,
      styleOptions: {
        'headingStyle': 'atx',
        'bulletListMarker': '-',
        'codeBlockStyle': 'fenced',
        'linkStyle': 'inlined',
      },
      ignore: const ['script', 'style', 'nav', 'footer'],
    );
    final plainText = (article?.textContent.trim().isNotEmpty ?? false)
        ? article!.textContent
        : html_parser.parse(contentHtml).body?.text.trim() ??
              document.body?.text.trim() ??
              '';
    final excerpt = article?.excerpt?.trim() ?? '';
    final capturedAt = DateTime.now().toIso8601String();
    final status =
        statusOverride ?? (article == null ? 'fallback' : 'readability');
    final markdown =
        '''
---
title: ${_yamlValue(title)}
source: $url
captured_at: $capturedAt
capture_status: $status
tags: []
---

# $title

${excerpt.isEmpty ? '' : '> $excerpt\n\n'}
$markdownBody
''';
    return _CapturedWebpage(
      title: title,
      markdown: markdown,
      plainText: plainText,
    );
  }

  Future<FileItem> _saveCapturedWebpage({
    required String url,
    required _CapturedWebpage captured,
  }) async {
    final id = _newId();
    final directory = await _ensureDirectory('web_markdown');
    final file = File(p.join(directory.path, '$id.md'));
    try {
      await file.writeAsString(captured.markdown, flush: true);
      final now = DateTime.now();
      final item = FileItem(
        id: id,
        title: captured.title,
        kind: FileItemKind.web,
        mimeType: 'text/markdown',
        originalUrl: url,
        localPath: '',
        markdownPath: file.path,
        plainTextPreview: _preview(captured.plainText),
        sizeBytes: await file.length(),
        createdAt: now,
        updatedAt: now,
        tags: const [],
      );
      await _upsertItem(item);
      return item;
    } catch (_) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<FileItem> _replaceWebpageMarkdown({
    required FileItem item,
    required _CapturedWebpage captured,
  }) async {
    final file = await _writeUniqueMarkdown(
      itemId: item.id,
      preferredPath: item.markdownPath,
      directoryName: 'web_markdown',
      content: captured.markdown,
    );
    return _publishMarkdownForItem(
      item: item,
      newFile: file,
      plainTextPreview: _preview(captured.plainText),
      sizeBytes: await file.length(),
      updatedAt: DateTime.now().toIso8601String(),
    );
  }

  _CapturedWebpage _fallbackWebpageCapture({
    required String url,
    required String reason,
    String? titleOverride,
  }) {
    final host = Uri.tryParse(url)?.host ?? url;
    final title = (titleOverride?.trim().isNotEmpty ?? false)
        ? titleOverride!.trim()
        : host;
    final capturedAt = DateTime.now().toIso8601String();
    final body =
        'This webpage could not be downloaded as Markdown.\n\n'
        'Reason: $reason\n\n'
        'You can still keep the source URL here, or copy the article text from the original app and add it as text.';
    return _CapturedWebpage(
      title: title,
      plainText: body,
      markdown:
          '''
---
title: ${_yamlValue(title)}
source: $url
captured_at: $capturedAt
capture_status: failed
tags: []
---

# $title

$body
''',
    );
  }

  Future<Map<String, List<FileTag>>> _loadTagsByItemId(
    DatabaseExecutor db,
    Iterable<String> itemIds,
  ) async {
    final ids = itemIds.toSet().toList(growable: false);
    if (ids.isEmpty) {
      return const {};
    }
    final placeholders = List.filled(ids.length, '?').join(', ');
    final tagRows = await db.rawQuery('''
      SELECT it.file_item_id, t.id, t.name, t.created_at, t.sort_order
      FROM file_tags t
      INNER JOIN file_item_tags it ON it.tag_id = t.id
      WHERE it.file_item_id IN ($placeholders)
      ORDER BY it.file_item_id ASC, t.sort_order ASC, t.name COLLATE NOCASE ASC
      ''', ids);
    final tagsByItemId = <String, List<FileTag>>{
      for (final id in ids) id: <FileTag>[],
    };
    for (final row in tagRows) {
      final itemId = row['file_item_id'] as String;
      tagsByItemId[itemId]?.add(_mapTag(row));
    }
    return tagsByItemId;
  }

  FileItem _mapItem(
    Map<String, Object?> row,
    List<FileTag> tags,
    String basePath,
  ) {
    return FileItem(
      id: row['id'] as String,
      title: row['title'] as String,
      kind: FileItemKind.values.firstWhere(
        (kind) => kind.name == row['kind'],
        orElse: () => FileItemKind.file,
      ),
      mimeType: row['mime_type'] as String? ?? '',
      originalUrl: row['original_url'] as String? ?? '',
      localPath: ManagedFilePaths.resolve(
        row['local_path'] as String? ?? '',
        basePath,
      ),
      markdownPath: ManagedFilePaths.resolve(
        row['markdown_path'] as String? ?? '',
        basePath,
      ),
      plainTextPreview: row['plain_text_preview'] as String? ?? '',
      sizeBytes: _asInt(row['size_bytes']),
      createdAt: DateTime.parse(row['created_at'] as String),
      updatedAt: DateTime.parse(row['updated_at'] as String),
      aiTitleGeneratedAt: row['ai_title_generated_at'] == null
          ? null
          : DateTime.parse(row['ai_title_generated_at'] as String),
      archivedAt: row['archived_at'] == null
          ? null
          : DateTime.parse(row['archived_at'] as String),
      tags: tags,
    );
  }

  FileTag _mapTag(Map<String, Object?> row) {
    return FileTag(
      id: row['id'] as String,
      name: row['name'] as String,
      createdAt: DateTime.parse(row['created_at'] as String),
      sortOrder: _asInt(row['sort_order']),
    );
  }

  Future<File> _writeUniqueMarkdown({
    required String itemId,
    required String preferredPath,
    required String directoryName,
    required String content,
  }) async {
    final basePath = await ManagedFilePaths.basePath();
    final root = p.normalize(
      p.join(basePath, ManagedFilePaths.knowledgeDirName),
    );
    String? directoryPath;
    if (preferredPath.trim().isNotEmpty) {
      final absolute = ManagedFilePaths.resolve(preferredPath.trim(), basePath);
      final candidate = p.dirname(absolute);
      if (p.isWithin(root, p.normalize(absolute)) &&
          await ManagedFilePaths.isControlledKnowledgeDirectory(
            candidate,
            basePath,
          )) {
        directoryPath = candidate;
      }
    }
    directoryPath ??= (await _ensureDirectory(directoryName)).path;
    final directory = Directory(directoryPath);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    if (!await ManagedFilePaths.isControlledKnowledgeDirectory(
      directory.path,
      basePath,
    )) {
      throw const FileLibraryException('The markdown directory is not safe.');
    }
    late File file;
    while (true) {
      final unique =
          '${DateTime.now().microsecondsSinceEpoch}-${_markdownFileSequence++}';
      file = File(p.join(directory.path, '$itemId-$unique.md'));
      if (!await file.exists()) break;
    }
    await file.writeAsString(content, flush: true);
    return file;
  }

  Future<FileItem> _publishMarkdownForItem({
    required FileItem item,
    required File newFile,
    required String plainTextPreview,
    required int? sizeBytes,
    required String updatedAt,
    String? conditionalTitle,
  }) async {
    String? basePath;
    String? storedNew;
    var transactionBodyCompleted = false;
    var committed = false;
    try {
      basePath = await ManagedFilePaths.basePath();
      storedNew = ManagedFilePaths.encode(newFile.path, basePath);
      final hook = debugOnBeforeMarkdownPublish;
      if (hook != null) await hook();
      final db = await LocalDatabase.instance.database;
      await db.transaction((txn) async {
        final rows = await txn.query(
          'file_items',
          columns: ['local_path', 'markdown_path', 'title'],
          where: 'id = ?',
          whereArgs: [item.id],
          limit: 1,
        );
        if (rows.isEmpty) {
          throw const FileLibraryException('This item no longer exists.');
        }
        final currentLocal = '${rows.first['local_path'] ?? ''}'.trim();
        final currentMarkdown = '${rows.first['markdown_path'] ?? ''}'.trim();
        final currentTitle = '${rows.first['title'] ?? ''}';
        final values = <String, Object?>{
          'markdown_path': storedNew,
          'plain_text_preview': plainTextPreview,
          'size_bytes': ?sizeBytes,
          'updated_at': updatedAt,
        };
        // Text rows may share local_path and markdown_path; switch both so
        // cleanup of the old path cannot delete a still-referenced local_path.
        if (currentLocal.isNotEmpty && currentLocal == currentMarkdown) {
          values['local_path'] = storedNew;
        }
        final changed = await txn.update(
          'file_items',
          values,
          where: 'id = ?',
          whereArgs: [item.id],
        );
        if (changed != 1) {
          throw const FileLibraryException('This item no longer exists.');
        }
        if (conditionalTitle != null) {
          await txn.update(
            'file_items',
            {'title': conditionalTitle},
            where: 'id = ? AND title = ? AND ai_title_generated_at IS NULL',
            whereArgs: [item.id, currentTitle],
          );
        }
        final toCleanup = <String>{
          if (currentMarkdown.isNotEmpty && currentMarkdown != storedNew)
            currentMarkdown,
        };
        if (toCleanup.isNotEmpty) {
          await ManagedFileCleanup.enqueue(txn, toCleanup, timestamp: updatedAt);
        }
        transactionBodyCompleted = true;
      });
      committed = true;
      final afterCommitHook = debugOnAfterMarkdownPublishCommit;
      if (afterCommitHook != null) await afterCommitHook();
    } catch (_) {
      // A completed transaction body that throws during commit has an unknown
      // outcome; preserve the file. Only failures before completion can be
      // cleaned, and only after confirming ownership and no references.
      if (!committed && !transactionBodyCompleted) {
        await _cleanupUnpublishedMarkdown(
          newFile,
          basePath: basePath,
          storedNew: storedNew,
        );
      } else if (transactionBodyCompleted && !committed) {
        // A real COMMIT failure leaves sqflite's transaction lock pending.
        // Preserve the file and reset the connection so later work can reopen.
        try {
          await LocalDatabase.instance.close();
        } catch (_) {}
      }
      rethrow;
    }
    CloudSyncService.instance.scheduleSync();
    try {
      await ManagedFileCleanup.drainUnsafe();
    } catch (_) {
      // Leave cleanup queued for retry; the publish transaction committed.
    }
    return await findById(item.id) ?? item;
  }

  Future<void> _cleanupUnpublishedMarkdown(
    File newFile, {
    String? basePath,
    String? storedNew,
  }) async {
    try {
      final resolvedBase = basePath ?? await ManagedFilePaths.basePath();
      final targetStored =
          storedNew ?? ManagedFilePaths.encode(newFile.path, resolvedBase);
      if (!ManagedFilePaths.isSafeKnowledgeRelative(targetStored) ||
          !ManagedFilePaths.referencesManagedPath(
            newFile.path,
            targetStored,
          ) ||
          !await ManagedFilePaths.isControlledKnowledgeFile(
            newFile.path,
            resolvedBase,
          )) {
        return;
      }
      final db = await LocalDatabase.instance.database;
      if (await ManagedFileCleanup.hasReferences(
        db,
        targetStored,
        includeQueue: true,
      )) {
        return;
      }
      if (!await ManagedFilePaths.isControlledKnowledgeFile(
        newFile.path,
        resolvedBase,
      )) {
        return;
      }
      await newFile.delete();
    } catch (_) {
      // Keep the file when ownership, path or reference state is unknown.
    }
  }

  Future<void> _upsertItem(FileItem item) async {
    final db = await LocalDatabase.instance.database;
    final basePath = await ManagedFilePaths.basePath();
    await db.transaction((txn) async {
      await txn.insert('file_items', {
        'id': item.id,
        'title': item.title,
        'kind': item.kind.name,
        'mime_type': item.mimeType,
        'original_url': item.originalUrl,
        'local_path': ManagedFilePaths.encode(item.localPath, basePath),
        'markdown_path': ManagedFilePaths.encode(item.markdownPath, basePath),
        'plain_text_preview': item.plainTextPreview,
        'size_bytes': item.sizeBytes,
        'created_at': item.createdAt.toIso8601String(),
        'updated_at': item.updatedAt.toIso8601String(),
        'ai_title_generated_at': item.aiTitleGeneratedAt?.toIso8601String(),
        'archived_at': item.archivedAt?.toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _deletedRecordService.clearDeletion(
        entityType: DeletedRecordService.entityFileItem,
        entityId: item.id,
        executor: txn,
      );
    });
    CloudSyncService.instance.scheduleSync();
  }

  Future<void> _touchItemsWithTag(
    DatabaseExecutor db,
    String tagId,
    String updatedAt,
  ) async {
    await db.rawUpdate(
      '''
      UPDATE file_items
      SET updated_at = ?
      WHERE id IN (
        SELECT file_item_id FROM file_item_tags WHERE tag_id = ?
      )
      ''',
      [updatedAt, tagId],
    );
  }

  Future<bool> _matchesQuery(FileItem item, String query) async {
    final needle = query.toLowerCase();
    final fields = [
      item.title,
      item.originalUrl,
      item.mimeType,
      item.plainTextPreview,
      ...item.tags.map((tag) => tag.name),
    ];
    if (fields.any((field) => field.toLowerCase().contains(needle))) {
      return true;
    }
    if (item.canAnswerWithAi) {
      final content = await item.loadTextContent().catchError((_) => '');
      return content.toLowerCase().contains(needle);
    }
    return false;
  }

  Future<Directory> _ensureDirectory(String child) async {
    final basePath = await ManagedFilePaths.basePath();
    final root = Directory(
      p.join(basePath, ManagedFilePaths.knowledgeDirName),
    );
    if (await root.exists() &&
        !await ManagedFilePaths.isControlledKnowledgeRoot(basePath)) {
      throw const FileLibraryException('The file library directory is not safe.');
    }
    final directory = Directory(p.join(root.path, child));
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    if (!await ManagedFilePaths.isControlledKnowledgeDirectory(
      directory.path,
      basePath,
    )) {
      throw const FileLibraryException('The file library directory is not safe.');
    }
    return directory;
  }

  FileItemKind _kindForMime(String mimeType, String path) {
    final lower = mimeType.toLowerCase();
    final ext = p.extension(path).toLowerCase();
    if (lower == 'application/pdf' || ext == '.pdf') {
      return FileItemKind.pdf;
    }
    if (lower.startsWith('image/')) {
      return FileItemKind.image;
    }
    if (lower.startsWith('video/')) {
      return FileItemKind.video;
    }
    if (lower.startsWith('text/') ||
        const [
          '.md',
          '.markdown',
          '.txt',
          '.csv',
          '.json',
          '.xml',
        ].contains(ext)) {
      return FileItemKind.text;
    }
    return FileItemKind.file;
  }

  String _normalizeUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw const FileLibraryException('Enter a webpage URL first.');
    }
    final candidate =
        trimmed.startsWith(RegExp('https?://', caseSensitive: false))
        ? trimmed
        : 'https://$trimmed';
    final uri = Uri.parse(candidate);
    if (!uri.hasScheme || uri.host.isEmpty) {
      throw const FileLibraryException('Enter a valid webpage URL.');
    }
    return uri.toString();
  }

  _SharedWebpageText? _parseSharedWebpageText(String value) {
    final match = RegExp(
      r'(?:https?://|www\.)[^\s<>"，。！？、]+',
      caseSensitive: false,
    ).firstMatch(value);
    if (match == null) {
      return null;
    }
    var url = match.group(0)!.trim();
    while (url.isNotEmpty &&
        RegExp(r'[，。！？；、,.!?;\]}>》」』]').hasMatch(url[url.length - 1])) {
      url = url.substring(0, url.length - 1);
    }
    if (url.endsWith(')') &&
        ')'.allMatches(url).length > '('.allMatches(url).length) {
      url = url.substring(0, url.length - 1);
    }
    if (url.isEmpty) {
      return null;
    }
    final title = [
      value.substring(0, match.start),
      value.substring(match.end).replaceFirst(RegExp(r'^[，。！？；、》」』\s]+'), ''),
    ].join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (url.toLowerCase().startsWith('www.')) url = 'https://$url';
    return _SharedWebpageText(url: url, title: title);
  }

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  String _preview(String value) {
    final compact = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= 180) {
      return compact;
    }
    return '${compact.substring(0, 180)}...';
  }

  static Future<(({int width, int height})?, List<_OcrTile>)> _prepareOcrTiles(
    File file,
    Directory directory,
  ) => Isolate.run(() async {
    final image = await _decodeImageInfo(file);
    final result = image == null
        ? [_OcrTile(file: file, top: 0, height: 0, scale: 1.0)]
        : await _buildOcrTileFiles(file, image, directory);
    return (
      image == null ? null : (width: image.width, height: image.height),
      result,
    );
  });

  static Future<List<String>> _layoutOcrInWorker(
    List<OcrLine> lines,
    int? width,
    bool screenshot,
  ) => Isolate.run(
    () => _reconstructOcrParagraphs(
      lines,
      imageWidth: width,
      screenshot: screenshot,
    ),
  );

  static Future<img.Image?> _decodeImageInfo(File file) async {
    try {
      return img.decodeImage(await file.readAsBytes());
    } catch (_) {
      return null;
    }
  }

  static Future<List<_OcrTile>> _buildOcrTileFiles(
    File file,
    img.Image image,
    Directory directory,
  ) async {
    const longImageHeightThreshold = 4096;
    const longImageRatioThreshold = 4.0;
    const tileHeight = 2560;
    const tileOverlap = 240;
    final scale = ocrImageScale(image.width, image.height);
    final sourceTileHeight = (tileHeight / scale).floor();
    final sourceTileOverlap = (tileOverlap / scale).ceil();
    final isLongImage =
        image.height > longImageHeightThreshold ||
        image.height / image.width > longImageRatioThreshold;
    if (!isLongImage && scale == 1.0) {
      return [_OcrTile(file: file, top: 0, height: image.height, scale: 1.0)];
    }

    final tiles = <_OcrTile>[];
    var top = 0;
    final runId = DateTime.now().microsecondsSinceEpoch;
    var index = 0;
    while (top < image.height) {
      final height = (image.height - top).clamp(1, sourceTileHeight).toInt();
      var tile = img.copyCrop(
        image,
        x: 0,
        y: top,
        width: image.width,
        height: height,
      );
      if (scale > 1) {
        tile = img.copyResize(
          tile,
          width: (tile.width * scale).round(),
          height: (height * scale).round(),
          interpolation: img.Interpolation.linear,
        );
      }
      final tileFile = File(
        p.join(
          directory.path,
          '${p.basenameWithoutExtension(file.path)}_${runId}_${index++}.png',
        ),
      );
      await tileFile.writeAsBytes(img.encodePng(tile));
      tiles.add(
        _OcrTile(file: tileFile, top: top, height: height, scale: scale),
      );
      if (top + sourceTileHeight >= image.height) {
        break;
      }
      top += sourceTileHeight - sourceTileOverlap;
    }
    return tiles;
  }

  static bool _hasOcrText(String value) =>
      RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(value);

  String _cleanOcrLine(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();

  static List<String> _reconstructOcrParagraphs(
    List<OcrLine> rawLines, {
    required int? imageWidth,
    required bool screenshot,
  }) {
    final lines = rawLines.toList()
      ..sort((a, b) {
        final topCompare = a.top.compareTo(b.top);
        if (topCompare != 0) {
          return topCompare;
        }
        return a.left.compareTo(b.left);
      });
    final deduped = <OcrLine>[];
    for (final line in lines) {
      if (deduped.any(
        (existing) =>
            sameOcrRegion(
              existing.left,
              existing.top,
              existing.right,
              existing.bottom,
              line.left,
              line.top,
              line.right,
              line.bottom,
            ) &&
            (_ocrDedupeKey(existing.text) == _ocrDedupeKey(line.text) ||
                _isSimilarOcrText(existing.text, line.text)),
      )) {
        continue;
      }
      deduped.add(line);
    }
    if (deduped.isEmpty) {
      return const [];
    }

    final rows = orderedOcrRows(deduped, screenshot: screenshot);
    final heights =
        rows.map((line) => math.max(1.0, line.bottom - line.top)).toList()
          ..sort();
    final medianHeight = heights[heights.length ~/ 2];
    final paragraphs = <String>[];
    var current = rows.first.text;
    var previous = rows.first;
    for (final line in rows.skip(1)) {
      final header =
          screenshot &&
          (ocrSourceRow(previous.text) || ocrSourceRow(line.text));
      final lead =
          screenshot &&
          !ocrSourceRow(previous.text) &&
          (paragraphs.isEmpty ||
              (paragraphs.length == 1 && ocrSourceRow(paragraphs.first))) &&
          current == previous.text &&
          previous.text.runes.length >= 5 &&
          previous.text.runes.length <= 42 &&
          !_startsStructuredLine(previous.text) &&
          (previous.height > line.height * 1.1 ||
              (imageWidth != null &&
                  previous.right - previous.left < imageWidth * .81 &&
                  line.right - line.left > imageWidth * .82));
      if (header ||
          lead ||
          _shouldStartOcrParagraph(
            previous,
            line,
            medianHeight: medianHeight,
            imageWidth: imageWidth,
          )) {
        paragraphs.add(current.trim());
        current = line.text;
      } else {
        current = _joinOcrLines(current, line.text);
      }
      previous = line;
    }
    paragraphs.add(current.trim());
    return paragraphs
        .where((part) => part.isNotEmpty)
        .map(formatOcrParagraph)
        .toList();
  }

  static bool _shouldStartOcrParagraph(
    OcrLine previous,
    OcrLine current, {
    required double medianHeight,
    required int? imageWidth,
  }) {
    final verticalGap = current.top - previous.bottom;
    final previousEnds = _endsSentence(previous.text);
    if (verticalGap < -medianHeight * .5 ||
        verticalGap > medianHeight * 2.0 + 12) {
      return true;
    }
    if (_startsStructuredLine(current.text)) {
      return true;
    }
    final width = imageWidth?.toDouble() ?? 0;
    final indentDelta = current.left - previous.left;
    if (width > 0 &&
        indentDelta > math.max(36, width * 0.045) &&
        (previousEnds || verticalGap > medianHeight * 1.5)) {
      return true;
    }
    if (previous.blockIndex != current.blockIndex &&
        previousEnds &&
        verticalGap > medianHeight * 0.85) {
      return true;
    }
    if (_looksLikeStandaloneHeading(previous.text) &&
        verticalGap > medianHeight * 1.2 &&
        current.left <=
            previous.left + math.max(28, (imageWidth ?? 0) * 0.035)) {
      return true;
    }
    return false;
  }

  static bool _startsStructuredLine(String value) {
    final trimmed = value.trim();
    return RegExp(
      r'^([\-•●▪▫*]|\d+[.．、)](?!\d)|[一二三四五六七八九十]+[、.])',
    ).hasMatch(trimmed);
  }

  static bool _endsSentence(String value) =>
      RegExp(r'''[。！？!?；;：:]["'”’」』）)]?$''').hasMatch(value.trim());

  static bool _looksLikeStandaloneHeading(String value) {
    final compact = value.trim();
    return compact.length <= 18 &&
        !RegExp(r'[，,。.!！？?；;：:]$').hasMatch(compact) &&
        RegExp(r'[\u4e00-\u9fffA-Za-z]').hasMatch(compact);
  }

  static String _joinOcrLines(String previous, String current) {
    final left = previous.trimRight();
    final right = current.trimLeft();
    if (left.isEmpty) {
      return right;
    }
    if (right.isEmpty) {
      return left;
    }
    if (left.endsWith('-') && _isLatinTextBoundary(left, right)) {
      return '${left.substring(0, left.length - 1)}$right';
    }
    if (_isCjkTextBoundary(left, right)) {
      return '$left$right';
    }
    if (RegExp(r'[\s\(（「『《]$').hasMatch(left) ||
        RegExp(r'^[，。！？；：,.!?;:)\]）】》」』]').hasMatch(right)) {
      return '$left$right';
    }
    return '$left $right';
  }

  static bool _isCjkTextBoundary(String left, String right) {
    final leftChar = _lastRune(left);
    final rightChar = _firstRune(right);
    return RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').hasMatch(leftChar) ||
        RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').hasMatch(rightChar);
  }

  static bool _isLatinTextBoundary(String left, String right) {
    final leftChar = _lastRune(left);
    final rightChar = _firstRune(right);
    return RegExp(r'[A-Za-z]').hasMatch(leftChar) &&
        RegExp(r'[A-Za-z]').hasMatch(rightChar);
  }

  static String _firstRune(String value) =>
      String.fromCharCode(value.runes.first);

  static String _lastRune(String value) =>
      String.fromCharCode(value.runes.last);

  bool _isUsefulSupplementalOcrLine(String line) {
    final compact = line.replaceAll(RegExp(r'\s+'), '');
    if (RegExp(r'https?://|www\.|@[A-Za-z0-9._-]+').hasMatch(line)) {
      return true;
    }
    final cjkCount = RegExp(
      r'[\u4e00-\u9fff\u3040-\u30ff]',
    ).allMatches(compact).length;
    if (cjkCount > 0) {
      return false;
    }
    final latinCount = RegExp(r'[A-Za-z]').allMatches(compact).length;
    final digitCount = RegExp(r'\d').allMatches(compact).length;
    final validCount = latinCount + digitCount;
    // Recover standalone model identifiers and measurements missed by
    // the primary recognizer, still subject to spatial overlap checks.
    if (RegExp(
      r'^(?:[A-Za-z]{1,6}[-_]?\d{3,}[A-Za-z]{0,3}|\d+(?:[.]\d+)?(?:[kMG]?Hz|[mk]?W|m?V|m?A))$',
      caseSensitive: false,
    ).hasMatch(compact)) {
      return true;
    }
    if (validCount < 4) {
      return false;
    }
    final punctuationCount = RegExp(
      r'''[^A-Za-z0-9\s]''',
    ).allMatches(compact).length;
    final length = math.max(1, compact.runes.length);
    return latinCount / validCount >= 0.55 && punctuationCount / length < 0.28;
  }

  int? _overlappingOcrLine(
    List<OcrLine> lines, {
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    final width = math.max(1.0, right - left);
    final height = math.max(1.0, bottom - top);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final overlapLeft = math.max(left, line.left);
      final overlapRight = math.min(right, line.right);
      final overlapTop = math.max(top, line.top);
      final overlapBottom = math.min(bottom, line.bottom);
      final overlapWidth = overlapRight - overlapLeft;
      final overlapHeight = overlapBottom - overlapTop;
      if (overlapWidth <= 0 || overlapHeight <= 0) {
        continue;
      }
      final lineWidth = math.max(1.0, line.right - line.left);
      final lineHeight = math.max(1.0, line.bottom - line.top);
      final horizontalRatio = overlapWidth / math.min(width, lineWidth);
      final verticalRatio = overlapHeight / math.min(height, lineHeight);
      if (horizontalRatio > 0.45 && verticalRatio > 0.55) {
        return i;
      }
    }
    return null;
  }

  bool _isLikelyOcrNoiseLine(String line) {
    final compact = line.replaceAll(' ', '');
    if (meaningfulShortOcrText(compact)) return false;
    if (compact.isEmpty) {
      return true;
    }
    if (compact.length <= 2 &&
        !RegExp(r'[\u4e00-\u9fffA-Za-z0-9]').hasMatch(compact)) {
      return true;
    }
    if (compact.runes.length == 1) {
      return true;
    }
    if (RegExp(r'^\d{1,2}[:：]\d{2}[oO0Il1|]{1,8}$').hasMatch(compact)) {
      return true;
    }
    final lower = compact.toLowerCase();
    final fileUiHits = [
      'kb',
      'mb',
      'pdf',
      'jpg',
      'jpeg',
      'png',
      'app',
      'com.tencent',
      'screenshot',
    ].where(lower.contains).length;
    final hasTime = RegExp(r'^\<?\d{1,2}[:：]\d{2}').hasMatch(compact);
    if (hasTime && fileUiHits >= 1) {
      return true;
    }
    if (fileUiHits >= 3 && compact.length < 120) {
      return true;
    }

    final validMatches = RegExp(
      r'[\u4e00-\u9fff\u3040-\u30ffA-Za-z0-9]',
    ).allMatches(compact).length;
    final punctuationMatches = RegExp(
      r'''[^\u4e00-\u9fff\u3040-\u30ffA-Za-z0-9\s]''',
    ).allMatches(compact).length;
    final length = compact.runes.length;
    final validRatio = validMatches / length;
    final punctuationRatio = punctuationMatches / length;
    if (hasTime && (fileUiHits >= 1 || punctuationRatio > 0.22)) {
      return true;
    }
    if (RegExp(r'\d+(\.\d+)?(kb|mb|gb)').hasMatch(lower) && fileUiHits >= 1) {
      return true;
    }
    if (length >= 24 && validRatio < 0.42 && punctuationRatio > 0.32) {
      return true;
    }

    final mojibakeHits = RegExp(
      r'[ÅÄÃÕÊËÆØÐÞðþŁłŽžİı]',
    ).allMatches(compact).length;
    if (length >= 18 && mojibakeHits >= 2 && punctuationRatio > 0.18) {
      return true;
    }
    return false;
  }

  static String _ocrDedupeKey(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(
          RegExp(r'''[，。、“”‘’：:；;,.!?！？()\[\]{}<>《》\-_/\\|"'`~·]'''),
          '',
        )
        .trim();
  }

  static bool _isSimilarOcrText(String a, String b) {
    final left = _ocrDedupeKey(a);
    final right = _ocrDedupeKey(b);
    if (left.length < 12 || right.length < 12) {
      return false;
    }
    final longer = math.max(left.runes.length, right.runes.length);
    if ((left.runes.length - right.runes.length).abs() >
        math.max(2, longer * 0.18)) {
      return false;
    }
    return _boundedEditDistance(left, right, 2) <= 2;
  }

  static int _boundedEditDistance(String a, String b, int maxDistance) {
    final left = a.runes.toList();
    final right = b.runes.toList();
    if ((left.length - right.length).abs() > maxDistance) {
      return maxDistance + 1;
    }
    var previous = List<int>.generate(right.length + 1, (index) => index);
    for (var i = 1; i <= left.length; i++) {
      final current = List<int>.filled(right.length + 1, 0);
      current[0] = i;
      var rowMin = current[0];
      for (var j = 1; j <= right.length; j++) {
        final substitution =
            previous[j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1);
        final insertion = current[j - 1] + 1;
        final deletion = previous[j] + 1;
        current[j] = math.min(substitution, math.min(insertion, deletion));
        rowMin = math.min(rowMin, current[j]);
      }
      if (rowMin > maxDistance) {
        return maxDistance + 1;
      }
      previous = current;
    }
    return previous.last;
  }

  bool _hasEnoughCapturedText(_CapturedWebpage captured) {
    final compact = captured.plainText.replaceAll(RegExp(r'\s+'), '').trim();
    if (compact.length >= 60) {
      return true;
    }
    final markdownText = captured.markdown
        .replaceAll(RegExp(r'---[\s\S]*?---'), '')
        .replaceAll(RegExp(r'[#>*`\-\[\]()]'), '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();
    return markdownText.length >= 60;
  }

  String _firstLine(String value, {required String fallback}) {
    for (final line in value.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;
      }
    }
    return fallback;
  }

  Future<Map<String, String>> _requestAiTitles(List<FileItem> items) async {
    const perFileLimit = 1800;
    final payload = <Map<String, String>>[];
    for (final item in items) {
      final content = await item.loadTextContent().catchError(
        (_) => item.plainTextPreview,
      );
      final trimmed = content.trim().isEmpty ? item.plainTextPreview : content;
      payload.add({
        'id': item.id,
        'current_title': item.title,
        'kind': item.kind.label,
        'source': item.originalUrl.isNotEmpty
            ? item.originalUrl
            : p.basename(item.localPath),
        'content': trimmed.length > perFileLimit
            ? trimmed.substring(0, perFileLimit)
            : trimmed,
      });
    }
    final response = await _aiService.complete(
      systemPrompt: '你是文件管理助手。请为每个文件生成简短、清晰、可检索的中文标题。只返回 JSON，不要解释。',
      userPrompt:
          '''
请读取下面所有文件，为每个文件生成一个标题。
要求：
- 标题不超过 28 个中文字符或 60 个英文字符。
- 不要使用引号、Markdown、编号前缀。
- 如果内容不足，基于当前标题和来源生成一个合理标题。
- 严格返回 JSON 数组，格式为 [{"id":"文件 id","title":"标题"}]。

文件：
${jsonEncode(payload)}
''',
    );
    final decoded = _decodeJsonArray(response);
    final titles = <String, String>{};
    for (final entry in decoded.whereType<Map>()) {
      final id = '${entry['id'] ?? ''}';
      final title = _cleanAiTitle('${entry['title'] ?? ''}');
      if (id.isNotEmpty && title.isNotEmpty) {
        titles[id] = title;
      }
    }
    return titles;
  }

  Future<void> _applyAiTitles(
    List<FileItem> items,
    Map<String, String> titles,
  ) async {
    final db = await LocalDatabase.instance.database;
    final now = DateTime.now().toIso8601String();
    final batch = db.batch();
    for (final item in items) {
      batch.update(
        'file_items',
        {
          'title': titles[item.id] ?? item.title,
          'updated_at': now,
          'ai_title_generated_at': now,
        },
        where: 'id = ?',
        whereArgs: [item.id],
      );
    }
    await batch.commit(noResult: true);
    CloudSyncService.instance.scheduleSync();
  }

  List<dynamic> _decodeJsonArray(String value) {
    final trimmed = value.trim();
    final fenced = RegExp(
      r'```(?:json)?\s*([\s\S]*?)\s*```',
    ).firstMatch(trimmed);
    final raw = fenced?.group(1) ?? trimmed;
    final start = raw.indexOf('[');
    final end = raw.lastIndexOf(']');
    if (start < 0 || end < start) {
      throw const AiServiceException('AI service returned invalid data.');
    }
    final decoded = jsonDecode(raw.substring(start, end + 1));
    if (decoded is! List) {
      throw const AiServiceException('AI service returned invalid data.');
    }
    return decoded;
  }

  String _cleanAiTitle(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'^[\s#\-*•\d.、:：]+'), '')
        .replaceAll(RegExp(r'["“”‘’`]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.length < 2) {
      return '';
    }
    return cleaned.runes.length > 60
        ? String.fromCharCodes(cleaned.runes.take(60)).trim()
        : cleaned;
  }

  String _titleFromOcr(String candidate, String fallback) {
    final cleaned = _cleanOcrTitle(candidate);
    return cleaned.isEmpty ? fallback : cleaned;
  }

  String _cleanOcrTitle(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^[\-•●▪▫*#]+'), '')
        .trim();
    if (cleaned.length < 2) {
      return '';
    }
    if (_isLikelyOcrNoiseLine(cleaned)) {
      return '';
    }
    return cleaned.runes.length > 42
        ? String.fromCharCodes(cleaned.runes.take(42)).trim()
        : cleaned;
  }

  String _safeFilename(String value) {
    return value.replaceAll(RegExp(r'[\\/:*?"<>|#\[\]^]'), '_');
  }

  bool _looksBlockedPage(String html) {
    final lower = html.toLowerCase();
    return lower.contains('环境异常') ||
        lower.contains('访问过于频繁') ||
        lower.contains('verify') && lower.contains('wechat') ||
        lower.contains('当前环境异常') ||
        lower.contains('请在微信客户端打开');
  }

  static String _yamlValue(String value) {
    return jsonEncode(value);
  }

  int _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    return int.tryParse('$value') ?? 0;
  }

  Future<void> _deleteIfExists(String path) async {
    if (path.isEmpty) {
      return;
    }
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class _CapturedWebpage {
  const _CapturedWebpage({
    required this.title,
    required this.markdown,
    required this.plainText,
  });

  final String title;
  final String markdown;
  final String plainText;
}

class _ExtractedPdf {
  const _ExtractedPdf({
    required this.markdown,
    required this.plainText,
    this.hasText = false,
    this.failed = false,
  });

  final bool hasText;
  final bool failed;

  final String markdown;
  final String plainText;
}

class _ExtractedOcr {
  const _ExtractedOcr({
    required this.hasText,
    required this.suggestedTitle,
    required this.markdown,
    required this.plainText,
  });

  final bool hasText;
  final String suggestedTitle;
  final String markdown;
  final String plainText;
}

class _OcrTile {
  const _OcrTile({
    required this.file,
    required this.top,
    required this.height,
    required this.scale,
  });

  final File file;
  final int top;
  final int height;
  final double scale;
}

class _SharedWebpageText {
  const _SharedWebpageText({required this.url, required this.title});

  final String url;
  final String title;
}

class _WebRequestProfile {
  const _WebRequestProfile({required this.userAgent, required this.referer});

  final String userAgent;
  final String referer;
}
