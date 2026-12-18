import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/widgets/app_components.dart';
import 'package:recordmytime/widgets/drafting_ring.dart';

void main() {
  testWidgets('prompt docks to bottom and moves above keyboard once', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            child: const Text('open'),
            onPressed: () => showDialog<void>(
              context: ctx,
              builder: (_) => const MiuixPrompt(
                title: Text('Title'),
                content: TextField(),
                actions: [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.byType(MiuixGlass)).dy, 800);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.byType(MiuixGlass)).dy, 520);
  });
  testWidgets('blueprint ring selects sector in still mode', (tester) async {
    var picked = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Center(
            child: SizedBox.square(
              dimension: 240,
              child: DraftingRing(
                weights: const [25, 75],
                colors: const [Colors.blue, Colors.red],
                selected: -1,
                onPick: (v) => picked = v,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tapAt(
      tester.getCenter(find.byType(DraftingRing)) + const Offset(64, -64),
    );
    expect(picked, 0);
  });
}
