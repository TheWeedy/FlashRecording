import 'package:recordmytime/utils/note_export.dart';
import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/planner/entry_views.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/widgets/note_table.dart';

void main() {
  const source = '| 名称 | 值 |\n| :--- | ---: |\n| **项目** | a\\|b |';
  test('排版保留表格源码，重复排版稳定，代码块不转换', () {
    final d = formattedNote(Delta()..insert('$source\n'));
    expect(d.first.data, {noteTableKey: source});
    expect(formattedNote(d).toJson(), d.toJson());
    final code = formattedNote(Delta()..insert('```\n$source\n```\n'));
    expect(code.toList().every((o) => o.data is String), isTrue);
  });
  test('表格导出长图和 PDF', () async {
    final d = formattedNote(Delta()..insert('$source\n'));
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
  testWidgets('表格重开后可还原 Markdown 编辑', (t) async {
    final controller = QuillController.basic();
    controller.document = Document.fromJson(
      formattedNote(Delta()..insert('$source\n')).toJson(),
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Scaffold(
          body: QuillEditor.basic(
            controller: controller,
            config: const QuillEditorConfig(
              embedBuilders: [NoteTableBuilder()],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(Table), findsOneWidget);
    await t.tap(find.byIcon(Icons.edit_outlined));
    await t.pump();
    expect(controller.document.toPlainText(), '$source\n');
    await t.pumpWidget(const SizedBox());
    controller.dispose();
  });
  testWidgets('详情就地编辑：失败保留草稿，返回保存标题和正文', (t) async {
    final e = PlanEntry.fresh(false, 0, DateTime.now())..data['title'] = '标题';
    PlanEntry? saved;
    var attempts = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => Navigator.push<void>(
              c,
              MaterialPageRoute(
                builder: (_) => TaskReadingPage(
                  e,
                  save: (n) async {
                    if (++attempts == 1) return false;
                    saved = n;
                    return true;
                  },
                  edit: (_) {},
                  menu: const SizedBox(),
                  tint: Colors.red,
                ),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '新标题');
    await t.enterText(find.byType(TextField).last, '内容\n第二行');
    await t.pump();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('新标题'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(saved?.title, '新标题');
    expect(saved?.data['memo'], '内容\n第二行');
    expect(find.byType(TaskReadingPage), findsNothing);
  });
}
