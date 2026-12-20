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
    const tau = math.pi * 2;
    final guide = Paint()
      ..color = ink.withValues(alpha: .36)
      ..strokeWidth = 1.4;
    for (var i = 0; i < 60; i++) {
      final a = i * tau / 60;
      c.drawLine(
        Offset.fromDirection(a, 112),
        Offset.fromDirection(a, i % 5 == 0 ? 118 : 114),
        guide,
      );
    }
    var start = 0.0;
    for (var i = 0; i < w.length; i++) {
      final span = w[i] * tau / 100;
      final sweep = math.min(span, t * tau - start);
      if (sweep <= 0) break;
      final gap = w.length == 1 ? 0.0 : math.min(.045, sweep * .2);
      final active = i == selected;
      c.drawArc(
        Rect.fromCircle(center: Offset.zero, radius: active ? 84 : 81),
        start - math.pi / 2 + gap / 2,
        sweep - gap,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = active ? 48 : 40
          ..color = colors[i].withValues(
            alpha: selected < 0 || active ? 1 : .45,
          ),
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
