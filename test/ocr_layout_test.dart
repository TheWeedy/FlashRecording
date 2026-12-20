import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/ocr_layout.dart';

OcrLine line(String text, double left, double top, double right) => OcrLine(
  text: text,
  left: left,
  top: top,
  right: right,
  bottom: top + 30,
  blockIndex: 0,
);

void main() {
  test('clock and battery are chrome only together at the top', () {
    final lines = [
      line('冷八1%1O81%.', 820, 20, 1080),
      line('9:06', 40, 23, 130),
      line('作者', 100, 120, 250),
      line('关注', 920, 121, 1020),
      line('在家建一个电源实验室要花多少钱', 45, 210, 970),
    ];
    final rows = orderedOcrRows(lines, screenshot: true);
    expect(rows.first.text, '作者 关注');
    expect(ocrHeadline(rows.map((r) => r.text).toList(), ''), lines.last.text);
    expect(orderedOcrRows(lines, screenshot: false).first.text, '9:06');
    expect(
      orderedOcrRows(lines.skip(1).toList(), screenshot: true).first.text,
      '9:06',
    );
  });

  test('news caption outranks channel and relative time; keep numbers', () {
    const parts = [
      ')界新闻12小时前',
      '字节跳动组织架构调整：梁汝波兼任大模型负责人',
      '回)界面新闻13小时前',
      '43 道题重合！',
    ];
    expect(ocrHeadline(parts, ''), parts[1]);
    expect(ocrHeadline(parts.skip(2).toList(), ''), parts.last);
    expect(
      ocrMarkdownBody(parts, parts[1]),
      [parts.first, ...parts.skip(2)].join('\n\n'),
    );
    expect(ocrMarkdownBody(parts, '字节跳动'), parts.join('\n\n'));
  });

  test('model and price require evidence of a gap', () {
    const text = 'DRK10020824';
    const model = (text: 'DRK10020', left: 0.0, right: 160.0);
    expect(
      spaceOcrElements(text, [
        model,
        (text: '824', left: 210.0, right: 265.0),
      ], 40),
      'DRK10020 824',
    );
    expect(
      spaceOcrElements(text, [
        model,
        (text: '824', left: 162.0, right: 218.0),
      ], 40),
      text,
    );
    expect(spaceOcrElements(text, [], 40), text);
    expect(
      spaceOcrElements(text, [
        model,
        (text: '825', left: 210.0, right: 265.0),
      ], 40),
      text,
    );
    expect(
      orderedOcrRows([
        line('824', 210, 5, 260),
        line('DRK10020', 0, 7, 160),
      ], screenshot: true).single.text,
      'DRK10020 824',
    );
  });

  test('list numbers are not decimal measurements', () {
    expect(formatOcrParagraph('3.直流源'), '3. 直流源');
    expect(formatOcrParagraph('3.14 MHz'), '3.14 MHz');
    expect(ocrImageScale(540, 1200), 2);
    expect(ocrImageScale(1440, 3200), 1);
    expect(ocrImageScale(540, 12000), 1);
  });
}
