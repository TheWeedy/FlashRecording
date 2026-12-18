import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/utils/note_export.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader("NotoSerifSC")
          ..addFont(rootBundle.load("assets/fonts/NotoSerifCJKsc-Regular.otf")))
        .load();
  });
  final input = Delta()
    ..insert(r'''# 个人职业规划与行业现状深度梳理\
\
\> \*\*核心结论：\*\* 拒绝偏差。\
\
\---\
\
\## 一、 转博 vs 硕士毕业\
&#x20;真实资产负债表
''');
  test(
    'escaped clipboard markup becomes editable blocks and inline styles',
    () {
      final doc = formattedNote(input);
      expect(
        noteLines(
          doc,
        ).where((l) => l.attrs['header'] != null).map((l) => l.attrs['header']),
        [1, 2],
      );
      final quote = noteLines(
        doc,
      ).singleWhere((l) => l.attrs.containsKey('blockquote'));
      expect(quote.body.first.data, '核心结论：');
      expect(quote.body.first.attributes?['bold'], true);
      expect(formattedNote(doc).toJson(), doc.toJson());
    },
  );
  test('PNG decodes and larger PDF scale paginates the full note', () async {
    final doc = formattedNote(input),
        long = Delta.from(doc)
          ..insert(List.filled(64, 'Notes 个人规划 · Next steps\n').join());
    final png = await renderNoteExport('工作笔记', doc, pdf: false);
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 1000);
    frame.image.dispose();
    codec.dispose();
    final dir = Platform.environment['NOTE_EXPORT_QA'];
    Future<int> pages(double scale) async {
      final bytes = await renderNoteExport(
        '工作笔记',
        long,
        pdf: true,
        scale: scale,
      );
      if (dir != null) await File('$dir/scale-$scale.pdf').writeAsBytes(bytes);
      final pdf = PdfDocument(inputBytes: bytes);
      try {
        return pdf.pages.count;
      } finally {
        pdf.dispose();
      }
    }

    final small = await pages(.75), large = await pages(1.5);
    expect(large, greaterThan(small));
  });
}
