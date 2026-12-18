import 'dart:math' as math;

/// Aim for 288 dpi on typical PDF pages, but bound the raster even for
/// architectural drawings and non-standard page sizes (PDF units are points).
double pdfOcrScale(double width, double height) {
  if (width <= 0 || height <= 0) return 1;
  return math.min(
    4,
    math.min(
      3600 / math.max(width, height),
      math.sqrt(9000000 / (width * height)),
    ),
  );
}

bool sameOcrRegion(
  double l,
  double t,
  double r,
  double b,
  double l2,
  double t2,
  double r2,
  double b2,
) {
  final w = math.min(r - l, r2 - l2), h = math.min(b - t, b2 - t2);
  return w > 0 &&
      h > 0 &&
      math.min(r, r2) - math.max(l, l2) >= .65 * w &&
      math.min(b, b2) - math.max(t, t2) >= .6 * h;
}

/// Preserve legitimate brief labels, units and timestamps in primary OCR.
bool meaningfulShortOcrText(String s) =>
    RegExp(r'^[\u3400-\u9fff\u3040-\u30ffA-Za-z0-9]$').hasMatch(s) ||
    RegExp(r'^\d{1,2}[:：]\d{2}$').hasMatch(s) ||
    RegExp(
      r'^\d+(?:[.,]\d+)?(?:KB|MB|GB|TB)$',
      caseSensitive: false,
    ).hasMatch(s);
