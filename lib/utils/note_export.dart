import '../widgets/mood_face.dart';
import 'note_math_export.dart';
import 'package:markdown/markdown.dart' as md;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter/painting.dart';
import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'note_markup.dart';
import 'note_media.dart';

// Render with Flutter's text stack so CJK fallback and mixed style runs
// survive export on both platforms without relying on PDF reader fonts.
Future<Uint8List> renderNoteExport(
  String title,
  Delta doc, {
  required bool pdf,
  double scale = 1,
  Future<Uint8List> Function(DiaryCardData) readMedia = NoteMedia.read,
}) async {
  final width = pdf ? 1100 : 1000;
  final pageHeight = (width * 297 / 210).round();
  const margin = 52.0;
  final formulas = NoteMathExport();
  final layouts = <(TextPainter, double)>[];
  final moods = <TextPainter, int>{};
  final cards = <(Rect, Color, ui.Image?, TextPainter)>[];
  var y = margin;
  final breaks = <double>[0];
  void add(
    List<InlineSpan> runs,
    TextStyle style, {
    double after = 8,
    bool center = false,
  }) {
    final p = TextPainter(
      text: TextSpan(style: style, children: runs),
      textAlign: center ? TextAlign.center : TextAlign.start,
      textDirection: ui.TextDirection.ltr,
    );
    formulas.layout(
      p,
      runs,
      width - 2 * margin,
      minWidth: center ? width - 2 * margin : 0,
    );
    layouts.add((p, y));
    for (final m in p.computeLineMetrics()) {
      final lineTop = y + m.baseline - m.ascent;
      if (pdf &&
          lineTop + m.height - breaks.last > pageHeight - margin &&
          lineTop > breaks.last + margin) {
        breaks.add(lineTop - margin);
      }
    }
    y += p.height + after;
  }

  const ink = Color(0xff18212b);
  final base = TextStyle(
    fontFamily: "NotoSerifSC",
    fontSize: pdf ? 25 * scale : 25,
    height: 1.45,
    color: ink,
  );
  final cells = <(Rect, TextPainter, bool)>[];
  bool addTable(String source) {
    final table = parseNoteTable(source);
    if (table == null) return false;
    final rows = table.children!
        .whereType<md.Element>()
        .expand((section) => section.children!.whereType<md.Element>())
        .toList();
    if (rows.isEmpty || rows.first.children!.isEmpty) return false;
    final cellWidth = (width - 2 * margin) / rows.first.children!.length;
    // Preserve source for grids too wide to fit a single glyph per column.
    if (cellWidth < base.fontSize! + 20) return false;
    for (final row in rows) {
      final header = row == rows.first;
      final painters = <TextPainter>[];
      var height = 0.0;
      for (final cell in row.children!.whereType<md.Element>()) {
        final parts = <InlineSpan>[
          for (final node in cell.children ?? <md.Node>[])
            if (node is md.Element && node.tag == 'math')
              formulas.span(node.textContent, base)
            else
              TextSpan(text: node.textContent),
        ];
        final painter = TextPainter(
          text: TextSpan(
            children: parts,
            style: header ? base.copyWith(fontWeight: FontWeight.bold) : base,
          ),
          textDirection: ui.TextDirection.ltr,
          textAlign: switch (cell.attributes['align']) {
            'right' => TextAlign.right,
            'center' => TextAlign.center,
            _ => TextAlign.left,
          },
        );
        formulas.layout(
          painter,
          parts,
          cellWidth - 20,
          minWidth: cellWidth - 20,
        );
        height = math.max(height, painter.height + 20);
        painters.add(painter);
      }
      if (pdf &&
          y + height - breaks.last > pageHeight - margin &&
          y > breaks.last + margin) {
        breaks.add(y - margin);
      }
      for (var i = 0; i < painters.length; i++) {
        cells.add((
          Rect.fromLTWH(margin + i * cellWidth, y, cellWidth, height),
          painters[i],
          header,
        ));
      }
      if (pdf) {
        var top = y;
        while (y + height - top > pageHeight - 2 * margin) {
          top += pageHeight - 2 * margin;
          breaks.add(top - margin);
        }
      }
      y += height;
    }
    y += 12;
    return true;
  }

  try {
    if (title.trim().isNotEmpty) {
      add(
        [TextSpan(text: title.trim())],
        base.copyWith(
          fontSize: base.fontSize! * 1.6,
          fontWeight: FontWeight.bold,
        ),
        after: 24,
      );
    }
    var ordinal = 0;
    for (final line in noteLines(doc)) {
      final a = line.attrs, level = a['header'] as int?;
      ordinal = a['list'] == 'ordered' ? ordinal + 1 : 0;
      final prefix = ordinal > 0
          ? '$ordinal. '
          : a['list'] == 'checked'
          ? '[x] '
          : a['list'] == 'unchecked'
          ? '[ ] '
          : a['list'] != null
          ? '• '
          : a.containsKey('blockquote')
          ? '│  '
          : '';
      final runs = <InlineSpan>[if (prefix.isNotEmpty) TextSpan(text: prefix)];
      var hasCard = false, equation = false;
      for (final op in line.body.toList()) {
        if (op.data is! String) {
          final map = op.data;
          if (map is Map && map[noteTableKey] is String) {
            final source = map[noteTableKey] as String;
            if (!addTable(source)) {
              runs.add(TextSpan(text: source));
            } else {
              hasCard = true;
            }
            continue;
          }
          final source = noteSource(map);
          if (source != null) {
            equation = map is Map && map[equationKey] != null;
            runs.add(formulas.span(source, base, block: equation));
            continue;
          }
          if (map is! Map || map[diaryCardKey] is! String) {
            throw const FormatException('未知附件类型');
          }
          if (runs.isNotEmpty) {
            add(List.of(runs), base);
            runs.clear();
          }
          final d = DiaryCardData.decode(map[diaryCardKey] as String);
          ui.Image? thumb;
          if (d.kind == 'image') {
            final buf = await ui.ImmutableBuffer.fromUint8List(
              await readMedia(d),
            );
            try {
              final desc = await ui.ImageDescriptor.encoded(buf);
              try {
                final factor = math.min(
                  1.0,
                  math.min(840 / desc.width, 400 / desc.height),
                );
                final codec = await desc.instantiateCodec(
                  targetWidth: math.max(1, (desc.width * factor).round()),
                  targetHeight: math.max(1, (desc.height * factor).round()),
                );
                try {
                  thumb = (await codec.getNextFrame()).image;
                } finally {
                  codec.dispose();
                }
              } finally {
                desc.dispose();
              }
            } finally {
              buf.dispose();
            }
          }
          final label = d.kind == 'mood'
              ? moodLabels[d.mood]
              : d.kind == 'audio'
              ? '语音  ·  ${d.name}'
              : '图片  ·  ${d.name}';
          final caption = TextPainter(
            text: TextSpan(text: label, style: base),
            maxLines: 2,
            ellipsis: '…',
            textDirection: ui.TextDirection.ltr,
          )..layout(maxWidth: width - 2 * margin - 40);
          if (d.kind == 'mood') moods[caption] = d.mood;
          final height =
              caption.height + 32 + (thumb == null ? 0 : thumb.height + 12);
          if (pdf &&
              y + height - breaks.last > pageHeight - margin &&
              y - margin > breaks.last) {
            breaks.add(y - margin);
          }
          cards.add((
            Rect.fromLTWH(margin, y, width - 2 * margin, height),
            Color(
              d.kind == 'mood'
                  ? moodColors[d.mood]
                  : d.kind == 'audio'
                  ? 0xffcce2df
                  : 0xffdae0f6,
            ),
            thumb,
            caption,
          ));
          y += height + 10;
          hasCard = true;
          continue;
        }
        final attr = op.attributes ?? {};
        runs.add(
          TextSpan(
            text: op.data as String,
            style: TextStyle(
              fontWeight: attr['bold'] == true ? FontWeight.bold : null,
              fontStyle: attr['italic'] == true ? FontStyle.italic : null,
              decoration: attr['underline'] == true || attr['link'] != null
                  ? TextDecoration.underline
                  : attr['strike'] == true
                  ? TextDecoration.lineThrough
                  : null,
              backgroundColor: attr['background'] == '#FFE39A'
                  ? const Color(0xffffe39a)
                  : null,
              fontFamily: attr['code'] == true || a.containsKey('code-block')
                  ? 'monospace'
                  : null,
            ),
          ),
        );
      }
      if (hasCard && runs.isEmpty) continue;
      if (runs.isEmpty) runs.add(const TextSpan(text: ' '));
      add(
        runs,
        center: equation,
        level == null
            ? base
            : base.copyWith(
                fontWeight: FontWeight.bold,
                fontSize:
                    base.fontSize! *
                    (level == 1
                        ? 1.55
                        : level == 2
                        ? 1.32
                        : 1.15),
              ),
      );
    }
    Future<Uint8List> image(double top, int h, double end) async {
      final r = ui.PictureRecorder(), c = Canvas(r);
      c.drawColor(const Color(0xffffffff), ui.BlendMode.src);
      c.clipRect(
        Rect.fromLTRB(
          margin,
          margin,
          width - margin,
          math.min(h - margin, end - top),
        ),
      );
      for (final (p, y) in layouts) {
        if (y + p.height > top + margin && y < end) {
          formulas.paint(p, c, Offset(margin, y - top));
        }
      }
      for (final (rect, painter, header) in cells) {
        if (rect.bottom <= top + margin || rect.top >= end) continue;
        final box = rect.shift(Offset(0, -top));
        if (header) c.drawRect(box, Paint()..color = const Color(0xffedf2fa));
        c.drawRect(
          box,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = const Color(0xffc4cbd5),
        );
        formulas.paint(painter, c, box.topLeft + const Offset(10, 10));
      }
      for (final (rect, fill, thumb, label) in cards) {
        if (rect.bottom <= top + margin || rect.top >= end) continue;
        final box = rect.shift(Offset(0, -top));
        c.drawRRect(
          RRect.fromRectAndRadius(box, const Radius.circular(18)),
          Paint()..color = fill,
        );
        if (thumb != null) {
          c.drawImage(
            thumb,
            Offset(box.center.dx - thumb.width / 2, box.top + 16),
            Paint(),
          );
        }
        final mood = moods[label];
        if (mood != null) {
          c.save();
          c.translate(box.left + 18, box.center.dy - 21);
          MoodPainter(mood).paint(c, const Size.square(42));
          c.restore();
        }
        label.paint(
          c,
          Offset(
            box.left + (mood == null ? 20 : 72),
            box.bottom - 16 - label.height,
          ),
        );
      }
      final pic = r.endRecording();
      try {
        final im = await pic.toImage(width, h);
        try {
          final bytes = await im.toByteData(format: ui.ImageByteFormat.png);
          return bytes!.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
        } finally {
          im.dispose();
        }
      } finally {
        pic.dispose();
      }
    }

    if (!pdf) {
      final h = (y + margin).ceil();
      if (h > 16000) throw const FormatException('长图超过 16000 像素，请导出 PDF。');
      return await image(0, h, y);
    }
    final file = PdfDocument();
    try {
      file.pageSettings.size = PdfPageSize.a4;
      file.pageSettings.margins.all = 0;
      for (var i = 0; i < breaks.length; i++) {
        final page = file.pages.add(), size = page.getClientSize();
        final bytes = await image(
          breaks[i],
          pageHeight,
          i + 1 < breaks.length ? breaks[i + 1] + margin : y,
        );
        page.graphics.drawImage(
          PdfBitmap(bytes),
          Rect.fromLTWH(0, 0, size.width, size.height),
        );
      }
      return Uint8List.fromList(await file.save());
    } finally {
      file.dispose();
    }
  } finally {
    formulas.dispose();
    for (final (_, p, _) in cells) {
      p.dispose();
    }
    for (final (_, _, im, p) in cards) {
      im?.dispose();
      p.dispose();
    }
    for (final (p, _) in layouts) {
      p.dispose();
    }
  }
}
