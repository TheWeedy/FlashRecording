import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../models/file_item.dart';
import 'file_library_service.dart';

class ShareInbox {
  ShareInbox(this.library);
  final FileLibraryService library;
  static const channel = MethodChannel('recordmytime/share');
  final _seen = <String>{};
  Future<void> _imports = Future.value();
  Future<void> _ocr = Future.value();
  Future<void> get imports => _imports;
  Future<void> get processing => _ocr;
  void Function(int count, int failed)? onAdded;
  VoidCallback? onProcessed;

  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'share') unawaited(receive(call.arguments as Map));
    });
    final pending = await channel.invokeListMethod<Object?>('ready');
    for (final batch in pending ?? const []) {
      unawaited(receive(batch as Map));
    }
  }

  Future<void> receive(Map batch) {
    if (!_seen.add(batch['id'] as String)) return Future.value();
    return _imports = _imports
        .then((_) => _import(batch))
        .catchError(
          (Object error) => debugPrint('Share: ${error.runtimeType}'),
        );
  }

  Future<void> _import(Map batch) async {
    final added = <FileItem>[];
    var failed = batch['failed'] as int;
    final paths = <String>{};
    for (final entry in batch['files'] as List) {
      final path = entry['path'] as String;
      if (!paths.add(path)) continue;
      try {
        added.add(
          await library.addFile(
            path,
            sharedName: entry['name'] as String,
            mimeType: entry['mime'] as String,
          ),
        );
      } on Exception {
        failed++;
      } finally {
        if (entry['staged'] == 'yes') {
          try {
            await channel.invokeMethod<void>('release', path);
          } on PlatformException catch (error) {
            debugPrint('Share staging cleanup: ${error.code}');
          } on MissingPluginException {
            // Staging cleanup must not cancel OCR for an already saved file.
          }
        }
      }
    }
    final text = (batch['text'] as String).trim();
    if (text.isNotEmpty) {
      try {
        added.add(await library.addSharedText(text));
      } on Exception {
        failed++;
      }
    }
    if (added.isEmpty && failed == 0) return;
    onAdded?.call(added.length, failed);
    for (final item in added) {
      if (item.kind != FileItemKind.pdf && item.kind != FileItemKind.image) {
        continue;
      }
      _ocr = _ocr
          .then<void>((_) async {
            await library.processSharedFile(item.id);
            onProcessed?.call();
          })
          .catchError(
            (Object error) => debugPrint('Share OCR: ${error.runtimeType}'),
          );
    }
  }
}
