import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum InterfaceLanguageMode { chinese, english, japanese }

class AppPreferences {
  const AppPreferences({
    required this.interfaceLanguageMode,
    this.noteFontSize = 18,
    this.darkMode,
    this.stillMode = false,
    this.lateRollover = false,
    this.uiPercent = 100,
    this.cardRadiusPercent = 60,
  });

  final bool stillMode;
  final bool lateRollover;
  final int uiPercent;
  final int cardRadiusPercent;
  final bool? darkMode; // null follows the system until explicitly selected.
  final int noteFontSize;
  final InterfaceLanguageMode interfaceLanguageMode;

  AppPreferences copyWith({
    InterfaceLanguageMode? interfaceLanguageMode,
    int? noteFontSize,
    bool? darkMode,
    bool? stillMode,
    bool? lateRollover,
    int? uiPercent,
    int? cardRadiusPercent,
  }) {
    return AppPreferences(
      lateRollover: lateRollover ?? this.lateRollover,
      stillMode: stillMode ?? this.stillMode,
      cardRadiusPercent: cardRadiusPercent ?? this.cardRadiusPercent,
      uiPercent: uiPercent ?? this.uiPercent,
      darkMode: darkMode ?? this.darkMode,
      noteFontSize: noteFontSize ?? this.noteFontSize,
      interfaceLanguageMode:
          interfaceLanguageMode ?? this.interfaceLanguageMode,
    );
  }
}

class AppPreferencesService {
  AppPreferencesService._();

  static final AppPreferencesService instance = AppPreferencesService._();

  static const _fontSizeKey = 'note_editor_font_size';
  static const _languageKey = 'interface_language_mode';

  final ValueNotifier<AppPreferences> notifier = ValueNotifier<AppPreferences>(
    const AppPreferences(interfaceLanguageMode: InterfaceLanguageMode.chinese),
  );

  Future<AppPreferences> load() async {
    final prefs = await SharedPreferences.getInstance();
    final rawLanguage = prefs.getString(_languageKey);
    final loaded = AppPreferences(
      lateRollover: prefs.getBool("late_rollover") ?? false,
      stillMode: prefs.getBool("still_mode") ?? false,
      cardRadiusPercent: (prefs.getInt("card_radius_percent") ?? 60).clamp(
        0,
        100,
      ),
      uiPercent: (prefs.getInt("ui_percent") ?? 100).clamp(90, 140),
      darkMode: prefs.getBool("app_dark") ?? prefs.getBool("diaryNight"),
      noteFontSize: (prefs.getInt(_fontSizeKey) ?? 18).clamp(10, 48),
      interfaceLanguageMode: InterfaceLanguageMode.values.firstWhere(
        (mode) => mode.name == rawLanguage,
        orElse: () => rawLanguage == 'mixed'
            ? InterfaceLanguageMode.english
            : InterfaceLanguageMode.chinese,
      ),
    );
    notifier.value = loaded;
    return loaded;
  }

  Future<void> save(AppPreferences preferences) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_languageKey, preferences.interfaceLanguageMode.name);
    await prefs.setInt(_fontSizeKey, preferences.noteFontSize);
    if (preferences.darkMode != null) {
      await prefs.setBool("app_dark", preferences.darkMode!);
    }
    await prefs.setBool("late_rollover", preferences.lateRollover);
    await prefs.setBool("still_mode", preferences.stillMode);
    await prefs.setInt("card_radius_percent", preferences.cardRadiusPercent);
    await prefs.setInt("ui_percent", preferences.uiPercent);
    notifier.value = preferences;
  }
}

class AppStrings {
  const AppStrings(this.mode);

  final InterfaceLanguageMode mode;

  String label({required String zh, required String en, String? mixed}) {
    switch (mode) {
      case InterfaceLanguageMode.chinese:
        return zh;
      case InterfaceLanguageMode.english:
        return en;
      case InterfaceLanguageMode.japanese:
        return mixed ?? en;
    }
  }
}
