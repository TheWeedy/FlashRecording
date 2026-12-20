import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/screens/note_editor_screen.dart';

void main() {
  testWidgets('横屏收起目录释放宽度，再次展开保留编辑器状态', (t) async {
    await t.binding.setSurfaceSize(const Size(555, 385));
    await t.pumpWidget(
      const MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: NoteEditorScreen(),
      ),
    );
    await t.pump();
    final editor = find.byType(QuillEditor);
    double inset() => t
        .widget<QuillEditor>(editor)
        .config
        .padding
        .resolve(TextDirection.ltr)
        .left;
    expect(inset(), 24);
    final state = t.state(editor);
    final width = t.getSize(editor).width;
    await t.tap(find.byIcon(Icons.menu_open));
    await t.pump();
    expect(t.getSize(editor).width, greaterThan(width));
    expect(inset(), 32);
    expect(t.state(editor), same(state));
    await t.tap(find.byIcon(Icons.toc));
    await t.pump();
    expect(t.getSize(editor).width, width);
    expect(inset(), 24);
    expect(t.state(editor), same(state));
    await t.binding.setSurfaceSize(const Size(480, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pump();
    expect(find.byIcon(Icons.menu_open), findsNothing);
    expect(find.byIcon(Icons.toc), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 400));
  });
}
