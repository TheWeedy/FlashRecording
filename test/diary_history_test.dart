import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:recordmytime/utils/editor_history.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:flutter/material.dart';

void main() {
  test('reopened document keeps undo and redo, branching invalidates redo', () {
    final doc = Document()..insert(0, 'A');
    doc.history.lastRecorded = 0;
    doc.insert(1, 'B');
    doc.undo();
    final reopened = Document.fromJson(
      jsonDecode(jsonEncode(doc.toDelta().toJson())) as List,
    );
    restoreEditorHistory(reopened, encodeEditorHistory(doc));
    expect(reopened.hasUndo, isTrue);
    expect(reopened.hasRedo, isTrue);
    reopened.redo();
    expect(reopened.toPlainText(), 'AB\n');
    reopened.undo();
    expect(reopened.toPlainText(), 'A\n');
    reopened.insert(1, 'C');
    expect(reopened.hasRedo, isFalse);
    doc.close();
    reopened.close();
  });
  test('both palettes use fixed navigation with legible inactive items', () {
    for (final dark in [false, true]) {
      final nav = AppTheme.light(dark: dark).bottomNavigationBarTheme;
      expect(nav.type, BottomNavigationBarType.fixed);
      final a = nav.backgroundColor!.computeLuminance(),
          b = nav.unselectedItemColor!.computeLuminance();
      expect(
        ((a > b ? a : b) + .05) / ((a < b ? a : b) + .05),
        greaterThan(4.5),
      );
    }
  });
}
