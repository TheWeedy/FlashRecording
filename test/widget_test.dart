import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/app_maintenance.dart';
import 'package:recordmytime/main.dart';
import 'package:recordmytime/widgets/app_components.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('shows the English welcome screen on first launch', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'welcome_seen_v3': false,
      'interface_language_mode': 'english',
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(find.text('Record My Time'), findsOneWidget);
    expect(find.text('Start tracking'), findsOneWidget);
  });
  testWidgets(
    'startup failure shows diagnostics and a working retry instead of a spinner',
    (tester) async {
      await AppMaintenance.lockAndDrain();
      addTearDown(AppMaintenance.unlock);
      await tester.pumpWidget(
        const MaterialApp(home: MyHomePage(title: 'test')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(SelectableText), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'shared rename stays open on error, trims and returns exactly once',
    (tester) async {
      final calls = <String>[];
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await MiuixPrompt.rename(
                    context,
                    title: 'Rename',
                    label: 'Name',
                    initial: 'old',
                    save: (text) async {
                      calls.add(text);
                      if (calls.length == 1) throw StateError('duplicate');
                    },
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '  ');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.enterText(find.byType(TextFormField), 'first');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.textContaining('duplicate'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '  second  ');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(calls, ['first', 'second']);
      expect(result, isTrue);
      expect(find.text('open'), findsOneWidget);
    },
  );
}
