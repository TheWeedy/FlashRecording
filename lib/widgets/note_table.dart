import 'note_math.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:markdown/markdown.dart' as md;
import '../utils/app_localizations.dart';
import '../utils/note_markup.dart';
import '../utils/app_preferences_service.dart';
import '../theme/app_theme.dart';

class NoteTableBuilder extends EmbedBuilder {
  const NoteTableBuilder();
  @override
  String get key => noteTableKey;
  @override
  String toPlainText(Embed node) => node.value.data as String;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final source = toPlainText(embedContext.node);
    final style = embedContext.textStyle.copyWith(
      fontFamily: AppTheme.fontSerif,
      fontFamilyFallback: AppTheme.fontFallback,
      fontSize:
          AppPreferencesService.instance.notifier.value.noteFontSize * .92,
      fontWeight: FontWeight.w400,
      height: 1.48,
      color: Theme.of(context).colorScheme.onSurface,
    );
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 10),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!embedContext.readOnly)
            ColoredBox(
              color: colors.primary.withValues(alpha: .07),
              child: Padding(
                padding: const EdgeInsets.only(left: 14, right: 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.table_chart_outlined,
                      size: 17,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        context.l10n.ui('表格', 'Table', '表'),
                        style: Theme.of(
                          context,
                        ).textTheme.labelLarge?.copyWith(color: colors.primary),
                      ),
                    ),
                    IconButton(
                      tooltip: context.l10n.ui(
                        '编辑表格源码',
                        'Edit Markdown table',
                        '表の編集',
                      ),
                      onPressed: () => restoreMarkup(embedContext),
                      icon: const Icon(Icons.edit_outlined, size: 17),
                      color: colors.primary,
                    ),
                  ],
                ),
              ),
            ),
          LayoutBuilder(
            builder: (context, box) {
              final columns =
                  source
                      .split('\n')
                      .elementAtOrNull(1)
                      ?.trim()
                      .split('|')
                      .where((s) => s.trim().isNotEmpty)
                      .length ??
                  1;
              final minWidth = box.maxWidth / columns.clamp(1, 1000);
              final minCell =
                  MediaQuery.textScalerOf(context).scale(style.fontSize ?? 16) *
                  5.3;
              // Let short identifier columns yield space to the description.
              // Large grids and formulas retain a horizontal scroll viewport.
              final fit =
                  columns == 2 &&
                  minWidth >= minCell &&
                  !source.contains(r'$') &&
                  !source.contains(r'\(') &&
                  !source.contains('![') &&
                  source.length < 4000;
              return MarkdownBody(
                data: source,
                extensionSet: md.ExtensionSet.gitHubFlavored,
                inlineSyntaxes: [MathSyntax()],
                builders: {'math': CellMath()},
                styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                    .copyWith(
                      p: style,
                      tableBody: style,
                      tableHead: style.copyWith(
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                      tableHeadAlign: TextAlign.left,
                      tableVerticalAlignment: TableCellVerticalAlignment.middle,
                      tableBorder: TableBorder.symmetric(
                        inside: BorderSide(
                          color: colors.outlineVariant.withValues(alpha: .65),
                        ),
                      ),
                      tableCellsDecoration: BoxDecoration(
                        color: colors.onSurface.withValues(alpha: .035),
                      ),
                      tableColumnWidth: fit
                          ? MinColumnWidth(
                              FixedColumnWidth(box.maxWidth * .72),
                              const IntrinsicColumnWidth(),
                            )
                          : FixedColumnWidth(
                              minWidth.clamp(minCell, double.infinity),
                            ),
                      tableCellsPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
              );
            },
          ),
        ],
      ),
    );
  }
}
