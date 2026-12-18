import 'dart:convert';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:dart_quill_delta/dart_quill_delta.dart';

String encodeEditorHistory(Document doc) {
  final stack = doc.history.stack;
  return jsonEncode({'undo': stack.undo, 'redo': stack.redo});
}

void restoreEditorHistory(Document document, String? history) {
  if (history != null) {
    try {
      final data = jsonDecode(history) as Map;
      final undo = (data['undo'] as List)
          .map((d) => Delta.fromJson(d as List))
          .toList();
      final redo = (data['redo'] as List)
          .map((d) => Delta.fromJson(d as List))
          .toList();
      document.history.stack
        ..undo = undo
        ..redo = redo;
    } on Object {
      document.history.clear();
    }
  }
}
