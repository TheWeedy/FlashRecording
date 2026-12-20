import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/app_localizations.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';

void main() {
  for (final (mode, code, label, monday) in [
    (InterfaceLanguageMode.chinese, 'zh', '计划', '一'),
    (InterfaceLanguageMode.english, 'en', 'Planner', 'Mon'),
    (InterfaceLanguageMode.japanese, 'ja', 'プラン', '月'),
  ]) {
    test('Planner labels and calendar: $code', () {
      final l = AppLocalizations(AppPreferences(interfaceLanguageMode: mode));
      expect(l.locale.languageCode, code);
      expect(l.navPlan, label);
      expect(l.planWeekday(1), monday);
      expect(
        List.generate(7, (i) => l.planWeekday(i + 1)).toSet(),
        hasLength(7),
      );
      final titles = List.generate(4, (i) => l.planQuadrant(i));
      final dates = List.generate(5, l.planPeriod);
      expect(titles.toSet(), hasLength(4));
      expect(dates.toSet(), hasLength(5));
      if (l.isChinese) {
        expect(titles, quadrants);
        expect(dates, periods);
      } else {
        expect(titles, isNot(orderedEquals(quadrants)));
        expect(dates, isNot(orderedEquals(periods)));
      }
    });
  }
}
