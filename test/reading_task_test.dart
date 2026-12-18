import 'package:recordmytime/utils/insert_photos.dart';
import 'package:recordmytime/utils/note_media.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:recordmytime/screens/note_editor_screen.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_form.dart';
import 'package:recordmytime/theme/app_theme.dart';

void main() {
  test('多图分段插入，一次撤销恢复原文', () {
    final c = QuillController.basic();
    c.document.insert(0, '前文后文');
    c.updateSelection(
      const TextSelection.collapsed(offset: 2),
      ChangeSource.local,
    );
    insertPhotos(c, const [
      DiaryCardData('image', 'a'),
      DiaryCardData('image', 'b'),
    ]);
    final ops = c.document.toDelta().toJson();
    expect(ops.first['insert'], '前文\n');
    expect(ops.last['insert'], '\n后文\n');
    expect(c.selection.baseOffset, 7);
    c.undo();
    expect(c.document.toPlainText(), '前文后文\n');
    c.dispose();
  });

  testWidgets('编辑器拖过文末并回顶不改变正文', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: const NoteEditorScreen(),
      ),
    );
    await t.pumpAndSettle();
    final field = t.widget<QuillEditor>(find.byType(QuillEditor));
    final sc = field.scrollController;
    final max = sc.position.maxScrollExtent;
    for (var i = 0; i < 5; i++) {
      await t.drag(find.byType(QuillEditor), const Offset(0, -300));
      await t.pumpAndSettle();
    }
    expect(sc.offset, greaterThan(max));
    await t.tap(find.byTooltip('回到顶部'));
    await t.pumpAndSettle();
    expect(sc.offset, 0);
    expect(field.controller.document.toPlainText(), '\n');
  });
  testWidgets('同名子任务独立保存和追加', (t) async {
    final task = PlanEntry.fresh(false, 0, DateTime.now());
    task.data['title'] = '测试';
    task.data['steps'] = [
      {'text': '同名', 'done': true},
      {'text': '同名', 'done': false},
    ];
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => Navigator.push(
                c,
                MaterialPageRoute(
                  builder: (_) => PlanForm(task, fullscreen: true),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byTooltip('添加子任务'));
    await t.enterText(find.byType(TextField).last, '新步骤');
    await t.tap(find.byTooltip('保存'));
    await t.pumpAndSettle();
    expect(task.data['steps'], [
      {'text': '同名', 'done': true},
      {'text': '同名', 'done': false},
      {'text': '新步骤', 'done': false},
    ]);
  });
}
