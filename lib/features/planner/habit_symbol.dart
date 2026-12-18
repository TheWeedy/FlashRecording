import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';

const habitSymbols = {
  '🌱': (Icons.spa_outlined, '成长'),
  '📖': (Icons.menu_book_outlined, '阅读'),
  '🏃': (Icons.directions_run, '运动'),
  '💧': (Icons.water_drop_outlined, '饮水'),
  '🌙': (Icons.bedtime_outlined, '睡眠'),
  '✍️': (Icons.edit_note, '写作'),
  '🎯': (Icons.track_changes, '目标'),
};

class HabitSymbol extends StatelessWidget {
  const HabitSymbol(this.value, {super.key, this.badge = false});
  final String value;
  final bool badge;
  @override
  Widget build(BuildContext context) {
    final symbol = habitSymbols[value];
    final icon = symbol == null
        ? Text(value)
        : Icon(
            symbol.$1,
            semanticLabel: symbol.$2,
            size: badge ? 23 : 18,
            color: AppTheme.resolve(context, AppTheme.primary),
          );
    if (!badge) return icon;
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppTheme.resolve(context, AppTheme.primarySoft),
        borderRadius: BorderRadius.circular(12),
      ),
      child: icon,
    );
  }
}
