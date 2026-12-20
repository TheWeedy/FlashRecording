import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'new and existing installs get smaller corners; zero survives reload',
    () async {
      SharedPreferences.setMockInitialValues({});
      final service = AppPreferencesService.instance;
      final initial = await service.load();
      expect(initial.cardRadiusPercent, 60);
      await service.save(initial.copyWith(cardRadiusPercent: 0));
      expect((await service.load()).cardRadiusPercent, 0);
    },
  );
  testWidgets('both themes resolve the same card radius and pin notices', (
    tester,
  ) async {
    for (final dark in [true, false]) {
      for (final (percent, radius) in const [
        (0, 0.0),
        (60, 13.2),
        (80, 24.2),
        (90, 29.7),
        (100, 35.2),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(dark: dark, cardRadiusPercent: percent),
            home: Builder(
              builder: (context) {
                expect(AppTheme.cardRadius(context), closeTo(radius, .001));
                expect(
                  Theme.of(context).snackBarTheme.behavior,
                  SnackBarBehavior.fixed,
                );
                return const SizedBox();
              },
            ),
            themeAnimationDuration: Duration.zero,
          ),
        );
      }
    }
  });
}
