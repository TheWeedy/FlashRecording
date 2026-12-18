import 'package:flutter/material.dart';

Duration planMotion(BuildContext context, int ms) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

const strikeMs = 270;
const exitMs = 170;

/// Keep the editable control intact: only the ink above it animates.
class TaskInk extends StatelessWidget {
  const TaskInk(
    this.text, {
    super.key,
    required this.done,
    this.style,
    this.maxLines,
    this.child,
  });
  final String text;
  final bool done;
  final TextStyle? style;
  final int? maxLines;
  final Widget? child;
  @override
  Widget build(BuildContext context) {
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final target = done ? 1.0 : 0.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: target, end: target),
      duration: planMotion(context, strikeMs),
      curve: Curves.easeInOutCubic,
      child:
          child ??
          Text(
            text,
            style: style,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
          ),
      builder: (c, t, body) => CustomPaint(
        foregroundPainter: t == 0
            ? null
            : _Strike(
                text,
                resolved,
                maxLines,
                Directionality.of(c),
                MediaQuery.textScalerOf(c),
                t,
              ),
        child: Opacity(opacity: 1 - .42 * t, child: body),
      ),
    );
  }
}

class _Strike extends CustomPainter {
  _Strike(
    this.text,
    this.style,
    this.lines,
    this.direction,
    this.scaler,
    this.progress,
  );
  final String text;
  final TextStyle style;
  final int? lines;
  final TextDirection direction;
  final TextScaler scaler;
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || text.isEmpty) return;
    final layout = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: lines,
      ellipsis: lines == null ? null : '…',
    )..layout(maxWidth: size.width);
    final rows = layout.computeLineMetrics();
    layout.dispose();
    final pen = Paint()
      ..color = style.color ?? Colors.grey
      ..strokeCap = StrokeCap.round
      ..strokeWidth = ((style.fontSize ?? 14) * .085).clamp(1.4, 2.6);
    // Use actual line lengths, not the width of the surrounding task card.
    var remaining =
        rows.fold<double>(0, (sum, row) => sum + row.width) * progress;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final row in rows) {
      if (remaining <= 0) break;
      final y = row.baseline - row.ascent * .4;
      canvas.drawLine(
        Offset(row.left, y),
        Offset(row.left + remaining.clamp(0.0, row.width), y),
        pen,
      );
      remaining -= row.width;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Strike old) =>
      old.progress != progress ||
      old.text != text ||
      old.style != style ||
      old.lines != lines ||
      old.direction != direction ||
      old.scaler != scaler;
}

class TaskExit extends StatelessWidget {
  const TaskExit({
    super.key,
    required this.pending,
    required this.exiting,
    required this.child,
  });
  final bool pending, exiting;
  final Widget child;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: pending,
    child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: exiting ? 0 : 1),
      duration: planMotion(context, exitMs),
      curve: Curves.easeInOut,
      child: child,
      builder: (_, v, body) => ClipRect(
        child: Align(
          alignment: Alignment.topLeft,
          heightFactor: v,
          child: Opacity(opacity: v, child: body),
        ),
      ),
    ),
  );
}

class PlanMetric extends StatelessWidget {
  const PlanMetric(this.value, {super.key, this.style});
  final String value;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: planMotion(context, 200),
    switchInCurve: Curves.easeOutCubic,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .24),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    child: Text(value, key: ValueKey(value), style: style),
  );
}
