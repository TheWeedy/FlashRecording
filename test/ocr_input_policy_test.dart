import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/ocr_input_policy.dart';

void main() {
  test('tile duplicates overlap but repeated rows and columns do not', () {
    expect(sameOcrRegion(10, 100, 100, 120, 11, 102, 100, 122), isTrue);
    expect(sameOcrRegion(10, 100, 100, 120, 10, 123, 100, 143), isFalse);
    expect(sameOcrRegion(10, 100, 100, 120, 109, 100, 199, 120), isFalse);
  });
  test('single characters, times and storage sizes are meaningful', () {
    for (final s in ['甲', 'あ', '7', 'A', '09:41', '17.2MB']) {
      expect(meaningfulShortOcrText(s), isTrue);
    }
    expect(meaningfulShortOcrText('|'), isFalse);
  });
  test('render fine print at 4x on A4 and cap large pages', () {
    expect(pdfOcrScale(595, 842), 4);
    final s = pdfOcrScale(6000, 6000);
    expect(s * 6000, lessThanOrEqualTo(3600));
    expect(s * s * 6000 * 6000, lessThanOrEqualTo(9000000));
  });
}
