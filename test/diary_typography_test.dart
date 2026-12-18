import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/diary_typography.dart';

void main() {
  test('indent and space across styles, preserve structure, run twice', () {
    final doc = Delta()
      ..insert(' 今天')
      ..insert('AI', {'bold': true})
      ..insert('写了3篇。\n\n')
      ..insert('标题A')
      ..insert('\n', {'header': 1})
      ..insert('网址https://example.org/中文\n');
    final formatted = doc.compose(diaryTypography(doc));
    expect(
      formatted.toList().map((op) => op.data).join(),
      '　　今天 AI 写了 3 篇。\n\n标题A\n网址https://example.org/中文\n',
    );
    expect(formatted.toList().firstWhere((op) => op.data == 'AI').attributes, {
      'bold': true,
    });
    expect(diaryTypography(formatted).isEmpty, isTrue);
  });
}
