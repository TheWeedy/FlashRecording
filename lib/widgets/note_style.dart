import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import '../utils/app_preferences_service.dart';
import '../theme/app_theme.dart';
import 'diary_card.dart';
import 'note_math.dart';
import 'note_table.dart';

const noteEmbeds = [
  DiaryEmbedBuilder(),
  NoteTableBuilder(),
  NoteMathBuilder(),
  NoteMathBuilder(block: true),
];

DefaultStyles noteStyles(BuildContext context) {
  final base = DefaultStyles.getInstance(context);
  final paragraph = base.paragraph!;
  final colors = Theme.of(context).colorScheme;
  final size = AppPreferencesService.instance.notifier.value.noteFontSize
      .toDouble();
  return base.merge(
    DefaultStyles(
      paragraph: paragraph.copyWith(
        style: paragraph.style.copyWith(
          fontFamily: AppTheme.fontSerif,
          fontFamilyFallback: AppTheme.fontFallback,
          fontSize: size,
          height: 1.55,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      placeHolder: base.placeHolder?.copyWith(
        style: base.placeHolder?.style.copyWith(
          fontFamily: AppTheme.fontSerif,
          fontFamilyFallback: AppTheme.fontFallback,
          fontSize: size,
          height: 1.55,
          color: AppTheme.resolve(context, AppTheme.faint),
        ),
      ),
      h1: base.h1?.copyWith(
        style: base.h1!.style.copyWith(
          fontFamily: AppTheme.fontSerif,
          fontFamilyFallback: AppTheme.fontFallback,
          fontSize: size * 1.65,
          fontWeight: FontWeight.w800,
          height: 1.28,
          color: colors.onSurface,
        ),
        verticalSpacing: const VerticalSpacing(18, 10),
      ),
      h2: base.h2?.copyWith(
        style: base.h2!.style.copyWith(
          fontFamily: AppTheme.fontSerif,
          fontFamilyFallback: AppTheme.fontFallback,
          fontSize: size * 1.38,
          fontWeight: FontWeight.w700,
          height: 1.34,
          color: colors.primary,
        ),
        verticalSpacing: const VerticalSpacing(16, 8),
      ),
      h3: base.h3?.copyWith(
        style: base.h3!.style.copyWith(
          fontSize: size * 1.18,
          fontWeight: FontWeight.w700,
          color: colors.onSurface,
        ),
      ),
      quote: base.quote?.copyWith(
        style: TextStyle(
          color: colors.onSurfaceVariant,
          fontSize: size,
          height: 1.6,
        ),
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: .055),
          border: Border(left: BorderSide(color: colors.primary, width: 3)),
        ),
      ),
      code: base.code?.copyWith(
        style: base.code!.style.copyWith(
          color: colors.onSurface,
          fontSize: size * .91,
          height: 1.5,
        ),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      inlineCode: InlineCodeStyle(
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: size * .93,
          color: colors.primary,
        ),
        backgroundColor: colors.primary.withValues(alpha: .09),
        radius: const Radius.circular(4),
      ),
      link: TextStyle(
        color: colors.primary,
        decoration: TextDecoration.underline,
      ),
    ),
  );
}
