import 'package:shared_preferences/shared_preferences.dart';

/// Device-local. Android receivers read these same keys without a Flutter engine.
enum ReminderCategory {
  task('notifications_task'),
  planner('notifications_planner'),
  bedtime('notifications_bedtime');

  const ReminderCategory(this.key);
  final String key;

  bool enabled(SharedPreferences prefs) => prefs.getBool(key) ?? true;

  Future<bool> isEnabled() async =>
      enabled(await SharedPreferences.getInstance());
}
