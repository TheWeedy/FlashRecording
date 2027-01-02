import 'dart:io';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ocr_layout.dart';

enum OcrEngine { smart, fast, detailed }

const _engineKey = 'image_ocr_engine_v1';
Future<OcrEngine> loadOcrEngine() async {
  if (!Platform.isAndroid) return OcrEngine.fast;
  final name = (await SharedPreferences.getInstance()).getString(_engineKey);
  return OcrEngine.values.where((e) => e.name == name).firstOrNull ??
      OcrEngine.smart;
}

Future<bool> saveOcrEngine(OcrEngine value) async =>
    (await SharedPreferences.getInstance()).setString(_engineKey, value.name);

typedef OcrReview =
    Future<bool?> Function(
      String original,
      String enhanced,
      String engines,
      int elapsedMs,
    );

final _technical = RegExp(
  r'[A-Za-z]+\d|\d[A-Za-z]|\d{4,}|[�□]|[一-鿿]\s*[A-Za-z]',
);
final _digits = RegExp(r'\d+');
final _han = RegExp(r'[一-鿿ぁ-ヿ]');
String _numbers(String s) => _digits.allMatches(s).map((m) => m[0]).join('|');

OcrLine _replace(OcrLine line, String text) => OcrLine(
  text: text,
  left: line.left,
  top: line.top,
  right: line.right,
  bottom: line.bottom,
  blockIndex: line.blockIndex,
);

/// Only extend an unambiguous Latin token when its location agrees. Never
/// replace a mixed Chinese line with the Latin recognizer's whole line.
String fuseLatin(String primary, String latin, double relativeX) {
  if (!RegExp(r'^[A-Z]{2,6}$').hasMatch(latin) || !_han.hasMatch(primary)) {
    return primary;
  }
  final tokens = RegExp(r'[A-Za-z0-9]+').allMatches(primary).toList();
  if (tokens.length != 1) return primary;
  final token = tokens.single;
  final old = token[0]!;
  if (latin.length != old.length + 1 ||
      !latin.startsWith(old) ||
      ((token.start + old.length / 2) / primary.length - relativeX).abs() >
          .16) {
    return primary;
  }
  return primary.replaceRange(token.start, token.end, latin);
}

String chooseReading(
  String base,
  String candidate,
  double score, {
  required bool detailed,
}) {
  final alt = candidate.trim();
  if (!score.isFinite ||
      score < (detailed ? .91 : .96) ||
      alt.isEmpty ||
      alt == base ||
      _numbers(base) != _numbers(alt) ||
      (base.length - alt.length).abs() > base.length * .22 + 1 ||
      (_han.hasMatch(base) && !_han.hasMatch(alt)) ||
      RegExp(r'[�□]').hasMatch(alt)) {
    return base;
  }
  if (base.replaceAll(' ', '') == alt.replaceAll(' ', '')) {
    return alt.length > base.length ? alt : base;
  }
  // Smart mode accepts a single missing character or a repaired unknown glyph.
  if (!detailed && !RegExp(r'[�□]').hasMatch(base)) {
    final a = base.replaceAll(' ', ''), b = alt.replaceAll(' ', '');
    if (b.length != a.length + 1) return base;
    var i = 0;
    while (i < a.length && a[i] == b[i]) {
      i++;
    }
    if (b.replaceRange(i, i + 1, '') != a) return base;
  }
  return alt;
}

Future<String> refineOcr(
  File file,
  List<OcrLine> lines,
  OcrEngine engine,
) async {
  if (!Platform.isAndroid || engine == OcrEngine.fast) return 'ML Kit';
  final detailed = engine == OcrEngine.detailed;
  final ids = <int>[
    for (var i = 0; i < lines.length; i++)
      if (lines[i].height > 0 &&
          lines[i].right > lines[i].left &&
          (detailed || _technical.hasMatch(lines[i].text)))
        i,
  ].take(detailed ? 128 : 12).toList();
  if (ids.isEmpty) return 'ML Kit';
  try {
    final results = await const MethodChannel('recordmytime/ocr')
        .invokeListMethod<dynamic>('read', {
          'path': file.path,
          'boxes': [
            for (final i in ids)
              [
                lines[i].left.floor(),
                lines[i].top.floor(),
                lines[i].right.ceil(),
                lines[i].bottom.ceil(),
              ],
          ],
        });
    if (results == null || results.length != ids.length) {
      return 'ML Kit (fallback)';
    }
    var checked = 0;
    for (var j = 0; j < ids.length; j++) {
      final result = results[j];
      if (result is! Map ||
          result['text'] is! String ||
          result['score'] is! num) {
        continue;
      }
      final i = ids[j], line = lines[i];
      final text = chooseReading(
        line.text,
        result['text'] as String,
        (result['score'] as num).toDouble(),
        detailed: detailed,
      );
      if (text != line.text) lines[i] = _replace(line, text);
      checked++;
    }
    return checked == 0
        ? 'ML Kit (fallback)'
        : 'ML Kit + PP-OCRv5 ($checked/${lines.length})';
  } on Exception {
    return 'ML Kit (fallback)';
  }
}

class OcrCancelled implements Exception {
  const OcrCancelled();
}
