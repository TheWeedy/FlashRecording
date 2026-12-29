import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/widgets/bedtime_settings.dart';

void main() {
  testWidgets(
    'bedtime settings: change either boundary, reject equality, keep overnight time after reopen',
    (t) async {
      const channel = MethodChannel('recordmytime/bedtime');
      final messenger = t.binding.defaultBinaryMessenger;
      var times = [1080, 1380];
      var saves = 0;
      var noteEdits = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'get') return times;
        if (call.method == 'editNote') {
          noteEdits++;
          return null;
        }
        expect(call.method, 'save');
        times = [
          call.arguments['offWork'] as int,
          call.arguments['bedtime'] as int,
        ];
        saves++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<void> show() async {
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(dark: true),
            home: const Scaffold(
              body: SingleChildScrollView(child: BedtimeSettings()),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Future<void> edit(String text, TimeOfDay? time) async {
        await t.tap(find.text(text));
        await t.pumpAndSettle();
        Navigator.of(t.element(find.byType(TimePickerDialog))).pop(time);
        await t.pumpAndSettle();
      }

      await show();
      expect(find.text('18:00'), findsOneWidget);
      await edit('23:00', null);
      await edit('23:00', const TimeOfDay(hour: 18, minute: 0));
      expect(saves, 0);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      await edit('18:00', const TimeOfDay(hour: 17, minute: 45));
      await edit('23:00', const TimeOfDay(hour: 0, minute: 30));
      expect(times, [1065, 30]);
      expect(saves, 2);
      await t.pumpWidget(const SizedBox());
      await show();
      expect(find.text('17:45'), findsOneWidget);
      expect(find.text('00:30'), findsOneWidget);
      expect(find.textContaining('睡觉时间为次日。'), findsOneWidget);
      await t.ensureVisible(find.text('睡前便签常驻通知'));
      await t.pumpAndSettle();
      await t.tap(find.text('睡前便签常驻通知'));
      await t.pumpAndSettle();
      expect(noteEdits, 1);
    },
  );
}
