import 'package:recordmytime/utils/note_export.dart';
import 'dart:convert';
import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/widgets/note_math.dart';
import 'package:recordmytime/widgets/note_table.dart';

void main() {
  const source = r'''# 传递函数
增益 $A_v=g_m r_o$ ，角频率 \(\omega_0\)。
$$
H(s)=\frac{1}{1+sRC}
$$
\[ E=mc^2 \]
| 信号 | 幅值 |
| :--- | ---: |
| 频率 | $f_0$ |
''';
  test('数学公式、表格重开后源码完整，一键排版可重复', () {
    final d = formattedNote(Delta()..insert(source));
    final embeds = d
        .toList()
        .map((op) => noteSource(op.data))
        .whereType<String>();
    expect(embeds.length, 5);
    expect(embeds.map(mathBody).take(4), [
      r'A_v=g_m r_o',
      r'\omega_0',
      r'H(s)=\frac{1}{1+sRC}',
      'E=mc^2',
    ]);
    expect(formattedNote(d).toJson(), d.toJson());
  });
  test('行内代码、转义、金额和围栏代码不被当成公式', () {
    final d = formattedNote(
      Delta()..insert(r'''行内 `$x$`，价格 $5 和 $10，转义 \$x\$。
~~~tex
$$x$$
~~~
'''),
    );
    expect(d.toList().every((o) => o.data is String), true);
    expect(d.toList().any((o) => o.attributes?['code-block'] == true), true);
  });
  test('任务列表、下划线标题、高亮和删除线', () {
    final d = formattedNote(
      Delta()..insert('笔记\n===\n- [ ] A\n  - [x] B\n~~old~~ ==new== _test_\n'),
    );
    final lines = noteLines(d).toList();
    expect(lines[0].attrs['header'], 1);
    expect(lines[1].attrs['list'], 'unchecked');
    expect(lines[2].attrs, {'indent': 1, 'list': 'checked'});
    for (final attr in ['italic', 'strike', 'background']) {
      expect(
        lines.last.body.toList().any(
          (op) => op.attributes?.containsKey(attr) == true,
        ),
        true,
        reason: attr,
      );
    }
  });
  test('公式和表格可导出 PNG、PDF', () async {
    final d = formattedNote(Delta()..insert(source));
    expect((await renderNoteExport('', d, pdf: false)).take(4), [
      137,
      80,
      78,
      71,
    ]);
    expect((await renderNoteExport('', d, pdf: true)).take(4), [
      37,
      80,
      68,
      70,
    ]);
  });
  testWidgets('Quill 实际排版、重开、公式渲染和恢复源码', (t) async {
    t.view.physicalSize = const Size(370, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = QuillController.basic();
    final raw = Delta()..insert(source);
    c.document = Document.fromDelta(raw);
    c.compose(raw.diff(formattedNote(raw)), c.selection, ChangeSource.local);
    final data = jsonDecode(jsonEncode(c.document.toDelta().toJson())) as List;
    c.document = Document.fromJson(data);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Scaffold(
          body: QuillEditor.basic(
            controller: c,
            config: const QuillEditorConfig(
              embedBuilders: [
                NoteMathBuilder(),
                NoteMathBuilder(block: true),
                NoteTableBuilder(),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(5));
    await t.tap(find.byType(Math).first);
    await t.pumpAndSettle();
    expect(c.document.toPlainText(), contains(r'$A_v=g_m r_o$'));
    final edited = c.document.toDelta();
    expect(
      formattedNote(edited).toList().where(
        (o) => o.data is Map && (o.data as Map).containsKey(inlineMathKey),
      ),
      hasLength(2),
    );
    await t.tap(find.byIcon(Icons.code_rounded).first);
    await t.pumpAndSettle();
    expect(c.document.toPlainText(), contains(r'H(s)=\frac{1}{1+sRC}'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}
