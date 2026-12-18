import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/widgets/drafting_ring.dart';

void main() {
  testWidgets('single-sector sketch keeps its ink after the reveal', (
    tester,
  ) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox.square(
              dimension: 240,
              child: DraftingRing(
                weights: const [100],
                colors: const [Colors.blue],
                selected: -1,
                onPick: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<int> pixels() async {
      final image =
          await (key.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      var count = 0;
      for (var y = 52; y < 72; y++) {
        for (var x = 168; x < 188; x++) {
          if (bytes.getUint8((y * 240 + x) * 4 + 3) > 65) count++;
        }
      }
      image.dispose();
      return count;
    }

    await tester.runAsync(() async {
      expect(await pixels(), greaterThan(10));
    });
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(() async {
      expect(await pixels(), greaterThan(10));
    });
  });
}
