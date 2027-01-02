import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../../models/file_item.dart';
import '../../../utils/ai_service.dart';
import '../../../utils/app_maintenance.dart';
import '../../../utils/cloud_sync_service.dart';
import '../../../utils/deleted_record_service.dart';
import '../../../utils/local_database.dart';
import '../../../utils/managed_file_cleanup.dart';
import '../../../utils/managed_file_paths.dart';
import '../../../utils/storage/knowledge_files.dart';
import 'document_extractor.dart' as documents;
import 'ocr_engine.dart' show OcrReview;
import 'web_capture.dart' as web;

export '../../../utils/storage/knowledge_files.dart' show FileLibraryException;
export 'document_extractor.dart' show ImageOcrLanguageMode;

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

  bool get supportsImageOcr => documents.supportsImageOcr;
  static Future<List<String>> readPdfPages(File file) =>
      documents.readPdfPages(file);

  Future<List<FileItem>> loadItems({
    String query = '',
    String? tagId,
    bool archived = false,
  }) async {
    final all = <FileItem>[];
    final items = await _itemsWhere(
      archived ? 'archived_at IS NOT NULL' : 'archived_at IS NULL',
    );
    for (final item in items) {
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

  Future<FileItem?> findById(String id) async =>
      (await _itemsWhere('id=?', [id])).firstOrNull;

  Future<List<FileItem>> loadAiTitlePendingItems() =>
      _itemsWhere('archived_at IS NULL AND ai_title_generated_at IS NULL');

  Future<List<FileItem>> _itemsWhere(
    String where, [
    List<Object?>? args,
  ]) async {
    final db = await LocalDatabase.instance.database;
    final rows = await db.query(
      'file_items',
      where: where,
      whereArgs: args,
      orderBy: 'updated_at DESC',
    );
    if (rows.isEmpty) return [];
    final tags = await _loadTagsByItemId(
      db,
      rows.map((row) => row['id'] as String),
    );
    final base = await ManagedFilePaths.basePath();
    return [
      for (final row in rows) _mapItem(row, tags[row['id']] ?? const [], base),
    ];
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
      final normalizedTitle = title.trim().isEmpty
          ? _firstLine(content, fallback: 'Untitled text')
          : title.trim();
      final markdown = '# $normalizedTitle\n\n$content';
      return _createItem(
        id: id,
        kind: FileItemKind.text,
        title: normalizedTitle,
        mimeType: 'text/markdown',
        created: now,
        markdown: markdown,
        text: content,
      );
    });
  }

  // One publication and cleanup path for typed text, captures, and imports.
  Future<FileItem> _createItem({
    required String id,
    required FileItemKind kind,
    required String title,
    required String mimeType,
    required DateTime created,
    File? original,
    String? markdown,
    String? text,
    String url = '',
  }) async {
    File? written;
    try {
      if (markdown != null) {
        final dir = await KnowledgeFiles.directory(
          kind == FileItemKind.web ? 'web_markdown' : 'text',
        );
        final file = File(p.join(dir.path, '$id.md'));
        await file.create(exclusive: true);
        written = file;
        await file.writeAsString(markdown, flush: true);
      }
      final local = original ?? (kind == FileItemKind.text ? written : null);
      final item = FileItem(
        id: id,
        title: title,
        kind: kind,
        mimeType: mimeType,
        originalUrl: url,
        localPath: local?.path ?? '',
        markdownPath:
            written?.path ?? (kind == FileItemKind.text ? original!.path : ''),
        plainTextPreview: text == null ? '${kind.label} file' : _preview(text),
        sizeBytes: await (original ?? written!).length(),
        createdAt: created,
        updatedAt: created,
        tags: const [],
      );
      if (original == null && kind == FileItemKind.text) {
        await debugOnAddTextBeforeUpsert?.call();
      }
      await _upsertItem(item);
      return item;
    } catch (_) {
      if (written != null) await _cleanupUnpublishedFile(written);
      rethrow;
    }
  }

  Future<FileItem> addSharedText(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FileLibraryException('Enter a webpage URL first.');
    }
    final sharedWebpage = web.parseShared(trimmed);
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
          final html = await web
              .download(client, source)
              .timeout(const Duration(seconds: 40));
          final capture = await web.capture(html: html, url: source);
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
      final sharedWebpage = web.parseShared(inputUrl.trim());
      final url = web.normalizeUrl(sharedWebpage?.url ?? inputUrl);
      final effectiveTitleHint = (titleHint?.trim().isNotEmpty ?? false)
          ? titleHint!.trim()
          : sharedWebpage?.title;
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      try {
        final html = await web.download(client, url);
        return _saveCapturedWebpage(
          url: url,
          captured: await web.capture(
            html: html,
            url: url,
            titleOverride: effectiveTitleHint,
          ),
        );
      } on SocketException {
        return _saveCapturedWebpage(
          url: url,
          captured: web.fallback(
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
          captured: web.fallback(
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
      final url = web.normalizeUrl(
        sourceUrl.trim().isNotEmpty ? sourceUrl : inputUrl,
      );
      final captured = await web.capture(
        html: html,
        url: url,
        titleOverride: title,
        statusOverride: 'background_webview_dom',
      );
      if (!web.hasEnoughText(captured)) {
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
        final html = await web.download(client, item.originalUrl);
        final captured = await web.capture(
          html: html,
          url: item.originalUrl,
          statusOverride: 'network_refresh',
        );
        if (!web.hasEnoughText(captured)) {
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
      final captured = await web.capture(
        html: html,
        url: sourceUrl,
        titleOverride: title,
        statusOverride: 'live_web_dom',
      );
      if (!web.hasEnoughText(captured)) {
        throw const FileLibraryException(
          'The live page did not expose enough readable text yet. Wait for the article to finish loading, scroll once if needed, then try again.',
        );
      }
      return _replaceWebpageMarkdown(item: item, captured: captured);
    });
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
      final directory = await KnowledgeFiles.directory('files');
      final safeName = _safeFilename(
        '${id}_${p.basenameWithoutExtension(name)}$ext',
      );
      final copied = await source.copy(p.join(directory.path, safeName));
      try {
        String? text, markdown;
        var title = name;
        if (kind == FileItemKind.pdf && sharedName == null) {
          final pdf = await documents.extractPdf(copied, name);
          text = pdf.plainText;
          markdown = pdf.markdown;
        } else if (kind == FileItemKind.image &&
            supportsImageOcr &&
            sharedName == null) {
          final ocr = await documents.extractImage(
            copied,
            name,
            languageMode: documents.ImageOcrLanguageMode.chineseEnglish,
          );
          title = ocr.suggestedTitle;
          text = ocr.plainText;
          markdown = ocr.markdown;
        } else if (kind == FileItemKind.text) {
          text = await copied.readAsString().catchError((_) => '');
        }
        return await _createItem(
          id: id,
          title: title,
          kind: kind,
          mimeType: kind == FileItemKind.pdf && detectedMime.isEmpty
              ? 'application/pdf'
              : detectedMime,
          original: copied,
          created: now,
          markdown: markdown,
          text: text,
        );
      } catch (_) {
        await _cleanupUnpublishedFile(copied);
        rethrow;
      }
    });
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
  static const sharedOcrFailure = documents.sharedOcrFailure;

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
    final extracted = await documents.extractPdf(
      file,
      item.title,
      shared: shared,
    );
    if (extracted.failed ||
        (!extracted.hasText && item.markdownPath.isNotEmpty)) {
      throw const FileLibraryException('Could not extract text from this PDF.');
    }
    final markdownFile = await KnowledgeFiles.markdown(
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
    );
  }

  Future<FileItem> refreshImageOcrMarkdown(
    FileItem item, {
    bool shared = false,
    OcrReview? review,
    documents.ImageOcrLanguageMode languageMode =
        documents.ImageOcrLanguageMode.chineseEnglish,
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
    documents.ImageOcrLanguageMode languageMode =
        documents.ImageOcrLanguageMode.chineseEnglish,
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
    final extracted = await documents.extractImage(
      file,
      item.title,
      review: review,
      shared: shared,
      preserveTitle: item.aiTitleGeneratedAt != null,
      languageMode: languageMode,
    );
    final markdownFile = await KnowledgeFiles.markdown(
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
      conditionalTitle: extracted.suggestedTitle,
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

  Future<void> archiveItems(Iterable<String> ids) => _archive(ids, true);
  Future<void> restoreItems(Iterable<String> ids) => _archive(ids, false);

  Future<void> _archive(Iterable<String> ids, bool archived) {
    return AppMaintenance.guardWrite(() async {
      final keys = ids.toSet();
      if (keys.isEmpty) return;
      final db = await LocalDatabase.instance.database;
      final stamp = DateTime.now().toIso8601String();
      final placeholders = List.filled(keys.length, '?').join(',');
      await db.update(
        'file_items',
        {'archived_at': archived ? stamp : null, 'updated_at': stamp},
        where: 'id IN ($placeholders)',
        whereArgs: keys.toList(),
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

  Future<FileItem> _saveCapturedWebpage({
    required String url,
    required web.CapturedWebpage captured,
  }) => _createItem(
    id: _newId(),
    title: captured.title,
    created: DateTime.now(),
    kind: FileItemKind.web,
    mimeType: 'text/markdown',
    url: url,
    markdown: captured.markdown,
    text: captured.plainText,
  );

  Future<FileItem> _replaceWebpageMarkdown({
    required FileItem item,
    required web.CapturedWebpage captured,
  }) async {
    final file = await KnowledgeFiles.markdown(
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

  Future<FileItem> _publishMarkdownForItem({
    required FileItem item,
    required File newFile,
    required String plainTextPreview,
    required int? sizeBytes,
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
          columns: ['local_path', 'markdown_path', 'title', 'updated_at'],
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
        // Publish in commit order even when OCR/HTTP requests finish out of order.
        final previous = DateTime.tryParse('${rows.first['updated_at']}');
        final now = DateTime.now();
        final updatedAt =
            (previous != null && !now.isAfter(previous)
                    ? previous.add(const Duration(microseconds: 1))
                    : now)
                .toIso8601String();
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
          await ManagedFileCleanup.enqueue(
            txn,
            toCleanup,
            timestamp: updatedAt,
          );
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
        await _cleanupUnpublishedFile(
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

  Future<void> _cleanupUnpublishedFile(
    File newFile, {
    String? basePath,
    String? storedNew,
  }) async {
    try {
      final resolvedBase = basePath ?? await ManagedFilePaths.basePath();
      final targetStored =
          storedNew ?? ManagedFilePaths.encode(newFile.path, resolvedBase);
      if (!ManagedFilePaths.isSafeKnowledgeRelative(targetStored) ||
          !ManagedFilePaths.referencesManagedPath(newFile.path, targetStored) ||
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

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  String _preview(String value) {
    final compact = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= 180) {
      return compact;
    }
    return '${compact.substring(0, 180)}...';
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

  String _safeFilename(String value) {
    return value.replaceAll(RegExp(r'[\\/:*?"<>|#\[\]^]'), '_');
  }

  int _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    return int.tryParse('$value') ?? 0;
  }
}
