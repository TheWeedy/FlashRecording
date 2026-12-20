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

QuillEditorConfig noteEditorConfig(BuildContext context) =>
    const QuillEditorConfig(embedBuilders: noteEmbeds).copyWith(
      customStyles: noteStyles(context),
      // GFM code blocks have no line numbers. Quill's default gutter
      // otherwise overlaps the third line on narrow displays.
      customLeadingBlockBuilder: (_, config) =>
          config.attribute.key == Attribute.codeBlock.key
          ? const SizedBox.shrink()
          : null,
    );

DefaultStyles noteStyles(BuildContext context) {
  final base = DefaultStyles.getInstance(context);
  final paragraph = base.paragraph!;
  final colors = Theme.of(context).colorScheme;
  final size = AppPreferencesService.instance.notifier.value.noteFontSize
      .toDouble();
  // GitHub-style hierarchy, with the reader's font and size as the baseline.
  final body = paragraph.style.copyWith(
    fontFamily: AppTheme.fontSerif,
    fontFamilyFallback: AppTheme.fontFallback,
    fontSize: size,
    height: 1.55,
    fontWeight: FontWeight.w400,
    color: colors.onSurface,
  );
  final dark = colors.brightness == Brightness.dark;
  final border = dark ? const Color(0xff3d444d) : const Color(0xffd1d9e0);
  final muted = dark ? const Color(0xffa5adb8) : const Color(0xff59636e);
  DefaultTextBlockStyle heading(double scale, double before) =>
      paragraph.copyWith(
        style: body.copyWith(
          fontSize: size * scale,
          height: 1.32,
          fontWeight: FontWeight.w700,
        ),
        verticalSpacing: VerticalSpacing(before, 8),
      );
  return base.merge(
    DefaultStyles(
      paragraph: paragraph.copyWith(style: body),
      placeHolder: base.placeHolder?.copyWith(
        style: body.copyWith(color: AppTheme.resolve(context, AppTheme.faint)),
      ),
      h1: heading(1.65, 20),
      h2: heading(1.4, 18),
      h3: heading(1.2, 16),
      h4: heading(1.08, 14),
      h5: heading(1, 12),
      h6: heading(1, 12),
      // Quill's legacy named sizes are fixed at 10/18/35, independent of
      // the reader's preference. Keep imported text close to body size.
      sizeSmall: TextStyle(fontSize: size),
      sizeLarge: TextStyle(fontSize: size * 1.08),
      sizeHuge: TextStyle(fontSize: size * 1.2),
      lists: base.lists!.copyWith(
        style: body,
        verticalSpacing: const VerticalSpacing(6, 6),
        lineSpacing: const VerticalSpacing(2, 2),
      ),
      leading: base.leading!.copyWith(
        style: body.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      indent: base.indent!.copyWith(style: body),
      quote: base.quote!.copyWith(
        style: body.copyWith(color: muted),
        verticalSpacing: const VerticalSpacing(8, 8),
        lineSpacing: const VerticalSpacing(2, 2),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: border, width: 4)),
        ),
      ),
      code: base.code!.copyWith(
        style: TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: AppTheme.fontFallback,
          color: colors.onSurface,
          fontSize: size * .88,
          height: 1.5,
        ),
        decoration: BoxDecoration(
          color: dark ? const Color(0xff161b22) : const Color(0xfff6f8fa),
          borderRadius: BorderRadius.circular(8),
        ),
      ),
      inlineCode: InlineCodeStyle(
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: size,
          color: colors.onSurface,
        ),
        backgroundColor: muted.withValues(alpha: .15),
        radius: const Radius.circular(4),
      ),
      link: TextStyle(
        color: colors.primary,
        decoration: TextDecoration.underline,
      ),
    ),
  );
}
