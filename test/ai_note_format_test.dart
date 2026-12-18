import 'dart:convert';
import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/models/note_item.dart';
import 'package:recordmytime/screens/note_editor_screen.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/utils/note_paste.dart';

const answer = r'''
```markdown
模拟电路学习笔记


一、低通滤波器

增益由RC决定   ，   测量时保持输入稳定。


（二）实验步骤
• 获取数据

• 对比结果

＃＃待办
☑ 整理公式
☐ 验证结果
```
''';
void main() {
  test('中文标题、AI 包装、空行、项目符号和任务状态', () {
    final result = formattedNote(Delta()..insert(answer));
    final lines = noteLines(result).toList();
    expect(lines.map((l) => l.attrs['header']).whereType<int>(), [1, 2, 3, 2]);
    expect(lines.map((l) => l.attrs['list']).whereType<String>(), [
      'bullet',
      'bullet',
      'checked',
      'unchecked',
    ]);
    expect(
      lines.map((l) => lineText(l.body)),
      contains('　　增益由 RC 决定，测量时保持输入稳定。'),
    );
    expect(lines.length, 9);
    expect(formattedNote(result).toJson(), result.toJson());
  });
  test('粘贴后再整理能保留原有富文本、附件及代码内部空行', () {
    final d = replyDelta('**核心结论**\n\n说明\n\n\n\n下一段')
      ..insert('## ')
      ..insert('参数表', {'bold': true})
      ..insert('\n')
      ..insert({'diaryCard': 'opaque'})
      ..insert('\n')
      ..insert('~~~text\n•   literal\n\n\n##title\n~~~\n');
    final result = formattedNote(d);
    final lines = noteLines(result).toList();
    expect(lines.first.attrs['header'], 2);
    expect(lines[2].body.isEmpty, true);
    expect(lines[4].body.first.attributes?['bold'], true);
    expect(lines[5].body.first.data, {'diaryCard': 'opaque'});
    expect(lines.skip(6).map((l) => lineText(l.body)), [
      '•   literal',
      '',
      '',
      '##title',
    ]);
    expect(formattedNote(result).toJson(), result.toJson());
  });
  test('弱标记和普通句子不升级为标题，HTML 断行和强调可识别', () {
    final d = formattedNote(
      Delta()..insert(
        '今天学习了新知识。\n\n\n<h2>技巧</h2>\n<strong>要点</strong>：稳定。<br>再试一次。\n',
      ),
    );
    expect(noteLines(d).where((l) => l.attrs['header'] != null).length, 1);
    expect(d.toList().any((op) => op.attributes?['bold'] == true), true);
    expect(lineText(d), contains('再试一次。'));
  });
  test('整理空文档和末行标题，保留末尾换行并支持撤销', () {
    for (final text in ['\n', '\n\n\n', '## 标题\n', '正文。\n\n### 结论\n\n']) {
      final source = Delta()..insert(text);
      final patch = noteFormatPatch(source);
      final result = source.compose(patch);
      expect(result.toJson(), formattedNote(source).toJson());
      expect(result.compose(patch.invert(source)).toJson(), source.toJson());
    }
  });
  testWidgets('点格式整理可直接整理已有笔记，单步撤销恢复原文', (t) async {
    final raw = Delta()..insert(answer);
    final note = NoteItem(
      id: '1',
      title: '测试',
      deltaJson: jsonEncode(raw.toJson()),
      plainTextPreview: answer,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: NoteEditorScreen(initialNote: note),
      ),
    );
    await t.pump();
    final controller = t
        .widget<QuillEditor>(find.byType(QuillEditor))
        .controller;
    await t.tap(find.byIcon(Icons.format_indent_increase));
    await t.pump(const Duration(milliseconds: 300));
    expect(noteLines(controller.document.toDelta()).first.attrs['header'], 1);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.byType(SnackBarAction));
    await t.pump();
    expect(controller.document.toPlainText(), answer);
    await t.pumpWidget(const SizedBox());
  });
}
