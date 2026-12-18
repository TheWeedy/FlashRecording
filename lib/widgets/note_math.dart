import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:markdown/markdown.dart' as md;
import '../utils/app_localizations.dart';
import '../utils/note_markup.dart';

void restoreMarkup(EmbedContext embed) {
  if (embed.readOnly) return;
  final source = embed.node.value.data as String;
  final start = embed.node.documentOffset;
  embed.controller.replaceText(
    start,
    1,
    source,
    TextSelection.collapsed(offset: start + source.length),
  );
}

Widget _math(String source, TextStyle style, {bool block = false}) {
  return Math.tex(
    mathBody(source),
    mathStyle: block ? MathStyle.display : MathStyle.text,
    textStyle: style.copyWith(
      fontSize: (style.fontSize ?? 16) * (block ? 1.13 : 1),
    ),
    onErrorFallback: (_) =>
        Text(source, style: style.copyWith(fontFamily: 'monospace')),
  );
}

class CellMath extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => _math(
    element.textContent,
    parentStyle ?? DefaultTextStyle.of(context).style,
  );
}

class NoteMathBuilder extends EmbedBuilder {
  const NoteMathBuilder({this.block = false});
  final bool block;
  @override
  String get key => block ? equationKey : inlineMathKey;
  @override
  bool get expanded => block;
  @override
  String toPlainText(Embed node) => node.value.data as String;
  @override
  WidgetSpan buildWidgetSpan(Widget widget) =>
      WidgetSpan(child: widget, alignment: PlaceholderAlignment.middle);
  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final colors = Theme.of(context).colorScheme;
    final source = toPlainText(embedContext.node);
    final formula = _math(
      source,
      embedContext.textStyle.copyWith(color: colors.onSurface),
      block: block,
    );
    final label = context.l10n.ui('编辑公式源码', 'Edit TeX', '数式を編集');
    void edit() => restoreMarkup(embedContext);
    if (!block) {
      return Semantics(
        label: label,
        button: !embedContext.readOnly,
        child: GestureDetector(
          onTap: embedContext.readOnly ? null : edit,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: FittedBox(fit: BoxFit.scaleDown, child: formula),
          ),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: .065),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 20,
                ),
                child: formula,
              ),
            ),
          ),
          if (!embedContext.readOnly)
            IconButton(
              tooltip: label,
              onPressed: edit,
              color: colors.primary,
              icon: const Icon(Icons.code_rounded, size: 20),
            ),
        ],
      ),
    );
  }
}
