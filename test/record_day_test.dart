import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/utils/record_day.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'defaults to midnight; 04:00 switch persists and can be reversed',
    () async {
      SharedPreferences.setMockInitialValues({});
      final service = AppPreferencesService.instance;
      final initial = await service.load();
      final early = DateTime(2027, 1, 1, 3, 59, 59, 999);
      expect(RecordDay.of(early), DateTime(2027, 1, 1));
      await service.save(initial.copyWith(lateRollover: true));
      expect((await service.load()).lateRollover, isTrue);
      expect(RecordDay.of(early), DateTime(2026, 12, 31));
      expect(RecordDay.of(DateTime(2027, 1, 1)), DateTime(2026, 12, 31));
      expect(RecordDay.of(DateTime(2027, 1, 1, 4)), DateTime(2027, 1, 1));
      expect(RecordDay.of(DateTime(2028, 3, 1, 1)), DateTime(2028, 2, 29));
      await service.save(initial);
      expect(RecordDay.of(early), DateTime(2027, 1, 1));
    },
  );
}
