import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/screens/note_editor_screen.dart';
import 'package:recordmytime/screens/note_version_screen.dart';
import 'package:recordmytime/utils/note_media.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/utils/note_paste.dart';
import 'package:recordmytime/widgets/mood_face.dart';

void main() {
  const reply = r'''```markdown
## 滤波器
**增益** $A_v$
| 参数 | 值 |
| --- | --- |
| R | 10 |
```''';
  test('插入 AI 片段只替换选区，一次撤销，保留表格和公式', () {
    final c = QuillController.basic();
    c.document.insert(0, '前旧后');
    c.updateSelection(
      const TextSelection(baseOffset: 2, extentOffset: 1),
      ChangeSource.local,
    );
    insertReply(c, reply);
    final d = c.document.toDelta();
    expect(noteLines(d).map((l) => l.attrs['header']), contains(2));
    expect(
      d.toList().any(
        (op) => op.data is Map && (op.data as Map).containsKey(noteTableKey),
      ),
      true,
    );
    expect(
      d.toList().any(
        (op) => op.data is Map && (op.data as Map).containsKey(inlineMathKey),
      ),
      true,
    );
    expect(c.document.toPlainText(), startsWith('前\n滤波器'));
    expect(c.document.toPlainText(), endsWith('后\n'));
    c.undo();
    expect(c.document.toPlainText(), '前旧后\n');
    c.dispose();
  });
  test('行内粘贴不强制分段，普通文本不触发自动排版', () {
    expect(looksLikeMarkdown('12 * 15 = 180'), false);
    expect(looksLikeMarkdown('**加粗**'), true);
    expect(looksLikeMarkdown('|a|b|\n|---|---|\n|1|2|'), true);
    final c = QuillController.basic();
    c.document.insert(0, '前后');
    c.updateSelection(
      const TextSelection.collapsed(offset: 1),
      ChangeSource.local,
    );
    insertReply(c, '**强调**');
    expect(c.document.toPlainText(), '前强调后\n');
    expect(c.selection.start, 3);
    c.dispose();
  });
  testWidgets('剪贴板粘贴自动排版，心情不依赖 emoji 字体', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? {'text': reply} : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.pumpWidget(
      const MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: NoteEditorScreen(),
      ),
    );
    await t.pump();
    expect(find.byType(MoodFace), findsNWidgets(6));
    final c = t.widget<QuillEditor>(find.byType(QuillEditor)).controller;
    // Exercise the same Quill hook used by keyboard and context-menu paste.
    // ignore: experimental_member_use
    await c.clipboardPaste();
    await t.pump();
    expect(find.byType(Table), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 400));
  });
  testWidgets('只读历史保留心情卡片与表格，不显示编辑入口', (t) async {
    final d = replyDelta(reply)
      ..insert({diaryCardKey: const DiaryCardData('mood', '开心').encode()})
      ..insert('\n');
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: NoteVersionScreen({
          'updated_at': '2026-12-17T10:20:00',
          'title': '旧版',
          'delta_json': jsonEncode(d.toJson()),
        }),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('旧版'), findsOneWidget);
    expect(find.byType(MoodFace), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(
      t.widget<QuillEditor>(find.byType(QuillEditor)).controller.readOnly,
      true,
    );
  });
}
