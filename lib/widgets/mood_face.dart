import 'package:flutter/material.dart';
import '../utils/note_media.dart';

class MoodFace extends StatelessWidget {
  const MoodFace(this.index, {super.key, this.size = 32});
  final int index;
  final double size;
  @override
  Widget build(BuildContext context) => Semantics(
    label: moodLabels[index],
    child: CustomPaint(size: Size.square(size), painter: MoodPainter(index)),
  );
}

// Vector faces remain legible when a platform's emoji font is unavailable.
class MoodPainter extends CustomPainter {
  const MoodPainter(this.index);
  final int index;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 40, size.height / 40);
    final ink = Paint()
      ..color = const Color(0xff3a3034)
      ..strokeWidth = 2.1
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(
      const Offset(20, 20),
      19,
      Paint()..color = Color(moodColors[index]),
    );
    void curve(double x, double y, double width, double depth) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + width / 2, y + depth, x + width, y),
        ink..style = PaintingStyle.stroke,
      );
    }

    for (final x in [13.0, 27.0]) {
      ink.style = PaintingStyle.fill;
      switch (index) {
        case 0:
          curve(x - 3, 17, 6, -5);
        case 1:
          curve(x - 3, 16, 6, 3.5);
        case 2:
          canvas.drawCircle(Offset(x, 18), 1.7, ink);
          canvas.drawLine(
            Offset(x - 3, x == 13 ? 12 : 15),
            Offset(x + 3, x == 13 ? 15 : 12),
            ink,
          );
        case 3:
          canvas.drawPath(
            Path()
              ..moveTo(x, 10)
              ..lineTo(x + 1.5, 14)
              ..lineTo(x + 5, 16)
              ..lineTo(x + 1.5, 17.5)
              ..lineTo(x, 22)
              ..lineTo(x - 1.5, 17.5)
              ..lineTo(x - 5, 16)
              ..lineTo(x - 1.5, 14)
              ..close(),
            ink,
          );
        case 4:
          canvas.drawLine(Offset(x - 3, 17), Offset(x + 3, 17), ink);
        default:
          canvas.drawOval(
            Rect.fromCenter(center: Offset(x, 17), width: 3.4, height: 5),
            ink,
          );
      }
    }
    if (index == 4) {
      canvas.drawOval(
        Rect.fromCenter(center: const Offset(20, 26), width: 5, height: 6),
        ink..style = PaintingStyle.fill,
      );
    } else if (index == 2 || index == 5) {
      curve(14, 28, 12, -6);
    } else {
      curve(13, 24, 14, index == 1 ? 4 : 9);
    }
    if (index == 5) {
      canvas.drawCircle(
        const Offset(28, 23),
        2,
        Paint()..color = const Color(0xff498dd4),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(MoodPainter old) => index != old.index;
}
