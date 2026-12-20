import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/utils/note_paste.dart';
import 'package:recordmytime/widgets/note_style.dart';

const table = '''　　| region | 工作区 |
　　| ------ | ------------------ |
　　| 0 | 截止区（Cutoff） |
　　| 1 | 线性区（Triode） |
　　| 2 | 饱和区（Saturation） |
　　| 3 | 亚阈值区（Subthreshold） |
　　| 4 | 击穿区（Breakdown） |
''';

String? tableOf(Delta d) => d
    .toList()
    .map((op) => op.data)
    .whereType<Map>()
    .map((m) => m[noteTableKey])
    .whereType<String>()
    .firstOrNull;

void main() {
  test('旧笔记的全角缩进表格和转义标题，重复整理不变', () {
    final d = Delta()
      ..insert(r'　　1\. 查看所有管子的工作区', {'bold': true})
      ..insert('\n', {'header': 2})
      ..insert('常见 Spectre MOS 工作区编号如下：\n$table下一段。\n');
    final result = formattedNote(d);
    final first = noteLines(result).first;
    expect(lineText(first.body), '1. 查看所有管子的工作区');
    expect(first.attrs['header'], 2);
    expect(first.body.first.attributes?['bold'], true);
    expect(
      parseNoteTable(tableOf(result)!)!.textContent,
      contains('Breakdown'),
    );
    expect(lineText(result), contains('下一段。'));
    expect(formattedNote(result).toJson(), result.toJson());
  });
  test('自动粘贴和格式整理均支持转义序号、引用、全角分隔符', () {
    const text = r'''1\. 第一项
2\. 第二项
\> 引用
｜区域｜名称｜
｜：——｜－－：｜
｜1｜线性区｜
''';
    expect(looksLikeMarkdown(r'1\. 第一项'), isTrue);
    for (final d in [replyDelta(text), formattedNote(Delta()..insert(text))]) {
      final lines = noteLines(d).toList();
      expect(lines.take(2).map((l) => l.attrs['list']), ['ordered', 'ordered']);
      expect(lines[2].attrs['blockquote'], true);
      expect(parseNoteTable(tableOf(d)!)!.textContent, contains('线性区'));
    }
  });
  test('富文本表格保留粗体、行内代码和转义竖线，不吞掉正文', () {
    final d = Delta()
      ..insert('| ')
      ..insert('区域', {'bold': true})
      ..insert(' | 名称 |\n\u00a0|---|---|\u200b\n| ')
      ..insert('x', {'code': true})
      ..insert(
        r' | A\|B |'
        '\n正文 A | B 为例。\n',
      );
    final result = formattedNote(d);
    expect(tableOf(result), contains('**区域**'));
    expect(tableOf(result), contains('`x`'));
    expect(parseNoteTable(tableOf(result)!)!.textContent, contains('A|B'));
    expect(lineText(result), contains('正文'));
  });
  test('日期、小数、代码和正文引用编号不被误转', () {
    final d = formattedNote(
      Delta()..insert('4.11\n3.14\n参考 [1]。\n~~~\n$table~~~\n'),
    );
    expect(tableOf(d), isNull);
    expect(lineText(d), contains('[1]'));
    expect(noteLines(d).any((l) => l.attrs.containsKey('list')), false);
  });
  testWidgets('窄屏表格重开、恢复源码、重新排版和撤销', (t) async {
    t.view.physicalSize = const Size(340, 840);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final raw = Delta()..insert(table.replaceAll('\n', '\n\n'));
    final c = QuillController.basic();
    c.document = Document.fromDelta(raw);
    c.compose(noteFormatPatch(raw), c.selection, ChangeSource.local);
    final saved = c.document.toDelta().toJson();
    c.undo();
    expect(c.document.toPlainText(), lineText(raw));
    c.document = Document.fromJson(saved);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => QuillEditor.basic(
              controller: c,
              config: noteEditorConfig(context),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.widget<Table>(find.byType(Table)).children.length, 6);
    expect(t.takeException(), isNull);
    await t.tap(find.byIcon(Icons.edit_outlined));
    await t.pumpAndSettle();
    expect(c.document.toPlainText(), contains('Subthreshold'));
    c.compose(
      noteFormatPatch(c.document.toDelta()),
      c.selection,
      ChangeSource.local,
    );
    await t.pumpAndSettle();
    expect(find.byType(Table), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
  testWidgets('列表、序号、引用和正文随同一字号排版', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            final s = noteStyles(c);
            for (final heading in [s.h1, s.h2, s.h3, s.h4, s.h5, s.h6]) {
              expect(heading!.style.color, s.paragraph!.style.color);
            }
            expect(s.sizeSmall!.fontSize, s.paragraph!.style.fontSize);
            expect(s.h6!.style.fontSize, s.paragraph!.style.fontSize);
            for (final block in [s.lists, s.leading, s.quote]) {
              expect(block!.style.fontSize, s.paragraph!.style.fontSize);
              expect(block.style.fontFamily, s.paragraph!.style.fontFamily);
            }
            return const SizedBox();
          },
        ),
      ),
    );
  });
}
