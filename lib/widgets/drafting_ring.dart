import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class DraftingRing extends StatelessWidget {
  const DraftingRing({
    super.key,
    required this.weights,
    required this.colors,
    required this.selected,
    required this.onPick,
  });
  final List<double> weights;
  final List<Color> colors;
  final int selected;
  final ValueChanged<int> onPick;
  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffadc4ff)
        : const Color(0xff294a9f);
    final still = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        void pick(Offset p) {
          final v =
              (p - box.biggest.center(Offset.zero)) /
              (box.biggest.shortestSide / 2);
          if (v.distance < .48 || v.distance > .91) {
            onPick(-1);
            return;
          }
          final turn =
              ((v.direction + math.pi / 2) % (2 * math.pi)) / (2 * math.pi);
          var end = 0.0;
          for (var i = 0; i < weights.length; i++) {
            end += weights[i] / 100;
            if (turn < end) {
              onPick(i);
              return;
            }
          }
        }

        Widget draw(double t) => CustomPaint(
          size: box.biggest,
          painter: _Ring(weights, colors, ink, selected, t),
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (e) => pick(e.localPosition),
          child: still
              ? draw(1)
              : TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 650),
                  curve: Curves.easeOutCubic,
                  builder: (c, t, _) => draw(t),
                ),
        );
      },
    );
  }
}

class _Ring extends CustomPainter {
  _Ring(this.w, this.colors, this.ink, this.selected, this.t);
  final List<double> w;
  final List<Color> colors;
  final Color ink;
  final int selected;
  final double t;
  @override
  void paint(Canvas c, Size s) {
    final r = s.shortestSide / 2;
    c.translate(s.width / 2, s.height / 2);
    c.scale(r / 120);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink
      ..strokeWidth = 1.25;
    const tau = math.pi * 2;
    final guide = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink.withValues(alpha: .4)
      ..strokeWidth = .75;
    for (var i = 0; i < 72; i++) {
      final a = i * tau / 72;
      c.drawArc(
        Rect.fromCircle(center: Offset.zero, radius: 113),
        a,
        .045,
        false,
        guide,
      );
      if (i % 6 == 0) {
        c.drawLine(
          Offset.fromDirection(a, 110),
          Offset.fromDirection(a, 118),
          guide,
        );
      }
    }
    for (final d in [-1, 1]) {
      c.drawLine(Offset(0, d * 52.0), Offset(0, d * 120.0), guide);
      c.drawLine(Offset(d * 52.0, 0), Offset(d * 120.0, 0), guide);
    }
    final hatch = Paint()
      ..color = ink.withValues(alpha: .14)
      ..strokeWidth = .75;
    var start = 0.0;
    for (var i = 0; i < w.length; i++) {
      final span = w[i] * tau / 100, sweep = math.min(span, t * tau - start);
      if (sweep <= 0) break;
      final a = start - math.pi / 2, outer = i == selected ? 109.0 : 104.0;
      final path = sweep >= tau - 1e-8
          ? (Path()
              ..fillType = PathFillType.evenOdd
              ..addOval(Rect.fromCircle(center: Offset.zero, radius: outer))
              ..addOval(Rect.fromCircle(center: Offset.zero, radius: 58)))
          : (Path()
              ..arcTo(
                Rect.fromCircle(center: Offset.zero, radius: outer),
                a,
                sweep,
                true,
              )
              ..arcTo(
                Rect.fromCircle(center: Offset.zero, radius: 58),
                a + sweep,
                -sweep,
                false,
              )
              ..close());
      c.drawPath(
        path,
        Paint()..color = colors[i].withValues(alpha: i == selected ? 1 : .84),
      );
      c.save();
      c.clipPath(path);
      c.rotate((i % 4) * .35);
      for (var x = -220.0; x < 220; x += i == selected ? 5 : 8) {
        c.drawLine(Offset(x, -110), Offset(x + 100, 110), hatch);
      }
      c.restore();
      c.drawPath(path, pen);
      c.drawArc(
        Rect.fromCircle(center: Offset.zero, radius: outer - 3),
        a,
        sweep,
        false,
        guide,
      );
      c.drawCircle(
        Offset.fromDirection(a, outer),
        2,
        Paint()..color = i == selected ? const Color(0xffe45393) : ink,
      );
      start += span;
    }
  }

  @override
  bool shouldRepaint(_Ring old) =>
      old.t != t ||
      old.selected != selected ||
      old.ink != ink ||
      !listEquals(w, old.w) ||
      !listEquals(colors, old.colors);
}
