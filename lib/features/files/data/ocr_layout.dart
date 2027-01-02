import 'dart:math' as math;

/// Bound enlargement to small portrait captures. Larger inputs stay native.
double ocrImageScale(int width, int height) {
  if (width <= 0 || width >= 800 || height < width || height > width * 5) {
    return 1;
  }
  return math.min(2.0, 1080 / width);
}

typedef OcrSpan = ({String text, double left, double right});

/// Insert separators only where ML Kit supplies supporting geometry. Never
/// guess how many digits belong to a model number or a price.
String spaceOcrElements(String text, Iterable<OcrSpan> spans, double height) {
  if (height <= 0) return text;
  final out = StringBuffer();
  var cursor = 0;
  double? lastRight;
  for (final span in spans) {
    final word = span.text.trim();
    if (word.isEmpty) continue;
    final start = text.indexOf(word, cursor);
    if (start < 0) return text;
    out.write(text.substring(cursor, start));
    if (lastRight != null &&
        start == cursor &&
        span.left - lastRight > height * .38 &&
        !RegExp(r'^[，。、：；,.;:!?）)]').hasMatch(word)) {
      out.write(' ');
    }
    out.write(word);
    cursor = start + word.length;
    lastRight = span.right;
  }
  out.write(text.substring(cursor));
  return out.toString();
}

class OcrLine {
  const OcrLine({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.blockIndex,
  });
  final String text;
  final double left, top, right, bottom;
  final int blockIndex;
  double get height => bottom - top;
}

final _clock = RegExp(r'\d{1,2}[:：]\d{2}');
final _signal = RegExp(r'\d[%％]|[345]G|LTE|Wi-?Fi', caseSensitive: false);
final _source = RegExp(
  r'^(?:.{0,22}\s*(?:已?关注|フォロー中?|Follow(?:ing)?)|.{0,20}\d{1,3}\s*(?:秒|分钟|小时|天|分|時間|日)前|.{0,25}\d+\s*(?:min|hour|day)s? ago)$',
  caseSensitive: false,
);

bool ocrSourceRow(String text) => _source.hasMatch(text.trim());

bool _statusRow(String text) {
  final compact = text.replaceAll(RegExp(r'\s+'), '');
  return compact.length <= 32 &&
      _clock.hasMatch(compact) &&
      _signal.hasMatch(compact) &&
      !RegExp(r'[\u3400-\u9fff]{4}|[a-zA-Z]{6}').hasMatch(compact);
}

/// Group fragments by baseline before reading left to right. Keep separate
/// columns separate; a large gap is expected in author/time and status rows.
List<OcrLine> orderedOcrRows(List<OcrLine> sorted, {required bool screenshot}) {
  final result = <OcrLine>[];
  var i = 0;
  while (i < sorted.length) {
    final anchor = sorted[i++];
    final row = [anchor];
    while (i < sorted.length) {
      final next = sorted[i];
      final overlap = math.min(anchor.bottom, next.bottom) - next.top;
      if (overlap <= 0 ||
          overlap < .58 * math.max(anchor.height, next.height)) {
        break;
      }
      row.add(next);
      i++;
    }
    row.sort((a, b) => a.left.compareTo(b.left));
    final text = row.map((e) => e.text).join(' ');
    if (screenshot &&
        result.isEmpty &&
        anchor.top < anchor.height * 3 &&
        i < sorted.length &&
        _statusRow(text)) {
      continue;
    }
    final source = screenshot && ocrSourceRow(text);
    var current = row.first;
    for (final next in row.skip(1)) {
      final gap = next.left - current.right;
      if (!source &&
          (gap > current.height * 2.6 || gap < -current.height * .3)) {
        result.add(current);
        current = next;
        continue;
      }
      final space =
          gap > current.height * .32 ||
          (RegExp(r'[a-zA-Z0-9]$').hasMatch(current.text) &&
              RegExp(r'^[a-zA-Z0-9]').hasMatch(next.text) &&
              gap > .14 * current.height);
      current = OcrLine(
        text: '${current.text}${space ? " " : ""}${next.text}',
        left: current.left,
        right: math.max(current.right, next.right),
        top: math.min(current.top, next.top),
        bottom: math.max(current.bottom, next.bottom),
        blockIndex: current.blockIndex,
      );
    }
    result.add(current);
  }
  return result;
}

String ocrHeadline(List<String> parts, String fallback) {
  String? short;
  for (final part in parts.take(8)) {
    final text = part.trim();
    if (text.isEmpty ||
        ocrSourceRow(text) ||
        _statusRow(text) ||
        RegExp(r'^\d{1,2}[:：]\d{2}$').hasMatch(text) ||
        !RegExp(r'[\u3400-\u9fff\u3040-\u30ffA-Za-z]').hasMatch(text)) {
      continue;
    }
    // Short logos preceding the first news caption are weak candidates.
    if (short == null &&
        text.runes.length < 6 &&
        parts.isNotEmpty &&
        ocrSourceRow(parts.first)) {
      short = text;
      continue;
    }
    return text;
  }
  return short ?? fallback;
}

String formatOcrParagraph(String text) => text.replaceFirstMapped(
  RegExp(r'^(\d{1,3})[.．、]\s*(?=[\u3400-\u9fff\u3040-\u30ffA-Za-z])'),
  (m) => '${m[1]}. ',
);

/// Removing the heading from the displayed body must not remove it from
/// searchable plain text, or drop the rest of a truncated paragraph.
String ocrMarkdownBody(List<String> parts, String heading) {
  final index = parts.indexOf(heading);
  return [
    for (var i = 0; i < parts.length; i++)
      if (i != index) parts[i],
  ].join('\n\n');
}
