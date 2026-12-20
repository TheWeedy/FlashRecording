import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/features/files/data/ocr_engine.dart';

void main() {
  test('Latin pass only repairs a single aligned token', () {
    expect(fuseLatin('觉得被 A 淘汰', 'AI', .5), '觉得被 AI 淘汰');
    expect(fuseLatin('觉得被 A 淘汰', 'AI', .05), '觉得被 A 淘汰');
    expect(fuseLatin('型号 A 和 B', 'AI', .4), '型号 A 和 B');
  });
  test('Smart accepts strong single glyph recovery, rejects weak guesses', () {
    expect(chooseReading('界新闻', '界面新闻', .99, detailed: false), '界面新闻');
    expect(chooseReading('界新闻', '界面新闻', .76, detailed: false), '界新闻');
    expect(chooseReading('界新闻', '广告页', .99, detailed: false), '界新闻');
  });
  test('Both modes preserve differing prices and technical readings', () {
    for (final detailed in [true, false]) {
      expect(
        chooseReading('HT2810 1315', 'HT2810 1375', .99, detailed: detailed),
        'HT2810 1315',
      );
      expect(
        chooseReading('70MHz', '7.0MHz', .99, detailed: detailed),
        '70MHz',
      );
      expect(chooseReading('电流探头', '', 1, detailed: detailed), '电流探头');
    }
  });
}
