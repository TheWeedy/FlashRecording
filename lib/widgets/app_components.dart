import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../theme/app_theme.dart';
import '../utils/app_localizations.dart';

class FadeSlideIn extends StatelessWidget {
  const FadeSlideIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.offset = AppTheme.motionOffset,
  });

  final Widget child;
  final Duration delay;
  final Offset offset;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppTheme.medium + delay,
      curve: AppTheme.motionCurve,
      builder: (context, value, child) {
        final easedValue = value.clamp(0.0, 1.0);
        return Opacity(
          opacity: easedValue,
          child: Transform.translate(
            offset: offset * (1 - easedValue) * 120,
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

/// Only floating chrome samples the backdrop; list cells stay opaque.
class MiuixGlass extends StatelessWidget {
  const MiuixGlass({super.key, required this.child, required this.radius});
  final Widget child;
  final BorderRadius radius;
  @override
  Widget build(BuildContext context) {
    final flat =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context);
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.resolve(
          context,
          AppTheme.surface,
        ).withValues(alpha: flat ? 1 : .88),
        borderRadius: radius,
        border: Border.all(
          color: AppTheme.resolve(context, AppTheme.border),
          width: flat ? 1 : .7,
        ),
      ),
      child: child,
    );
    return ClipRRect(
      borderRadius: radius,
      child: flat
          ? panel
          : BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: panel,
            ),
    );
  }
}

Future<T?> showAppActionSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
}) {
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    elevation: 0,
    isScrollControlled: isScrollControlled,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: AppTheme.medium,
            reverseDuration: AppTheme.fast,
          ),
    builder: (sheetContext) {
      return MiuixGlass(
        radius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusSheet),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: AppTheme.resolve(sheetContext, AppTheme.faint),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Flexible(
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
                  ),
                  child: MediaQuery.removeViewInsets(
                    context: sheetContext,
                    removeBottom: true,
                    child: Builder(builder: builder),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class AppSheetHeader extends StatelessWidget {
  const AppSheetHeader({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.accent = AppTheme.primary,
  });

  final IconData icon;
  final String title;
  final String description;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FlatIllustrationBadge(icon: icon, color: accent, size: 48),
        const SizedBox(width: AppTheme.space3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.titleLarge?.copyWith(
                  color: AppTheme.resolve(context, AppTheme.ink),
                  fontWeight: FontWeight.w900,
                  height: 1.12,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                description,
                style: theme.bodyMedium?.copyWith(
                  color: AppTheme.resolve(context, AppTheme.muted),
                  height: 1.38,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class FlatIllustrationBadge extends StatelessWidget {
  const FlatIllustrationBadge({
    super.key,
    required this.icon,
    this.color = AppTheme.primary,
    this.size = 44,
  });

  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppTheme.resolve(context, color).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.radiusControl),
              ),
            ),
          ),
          Positioned(
            right: -3,
            bottom: -3,
            child: Container(
              width: size * 0.36,
              height: size * 0.36,
              decoration: BoxDecoration(
                color: AppTheme.resolve(context, AppTheme.sunshine),
                borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                border: Border.all(
                  color: AppTheme.resolve(context, AppTheme.surface),
                  width: 2,
                ),
              ),
            ),
          ),
          Center(
            child: Icon(
              icon,
              color: AppTheme.resolve(context, color),
              size: size * 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

class AppActionTile extends StatelessWidget {
  const AppActionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.accent = AppTheme.primary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return AppPanel(
      padding: EdgeInsets.zero,
      color: AppTheme.resolve(context, AppTheme.raisedSurface),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              FlatIllustrationBadge(icon: icon, color: accent, size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: AppTheme.resolve(context, AppTheme.ink),
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppTheme.resolve(context, AppTheme.muted),
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: accent, size: 22),
            ],
          ),
        ),
      ),
    );
  }
}

class PageIntro extends StatelessWidget {
  const PageIntro({
    super.key,
    required this.eyebrow,
    required this.title,
    required this.description,
    this.trailing,
    this.showContext = true,
    this.showCompactMeta = false,
  });

  final String eyebrow;
  final String title;
  final String description;
  final Widget? trailing;
  final bool showContext;
  final bool showCompactMeta;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return FadeSlideIn(
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: AppTheme.resolve(context, AppTheme.border),
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showContext) ...[
                      Text(
                        eyebrow.toUpperCase(),
                        style: AppTheme.operationText(
                          theme.labelSmall?.copyWith(
                            color: AppTheme.resolve(context, AppTheme.primary),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                    ],
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: AppTheme.resolve(context, AppTheme.ink),
                        height: 1.16,
                        fontSize: 27,
                        letterSpacing: -.8,
                      ),
                    ),
                    if (showContext) ...[
                      const SizedBox(height: 5),
                      Text(
                        description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.operationText(
                          theme.bodySmall?.copyWith(
                            color: AppTheme.resolve(context, AppTheme.muted),
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    if (!showContext &&
                        showCompactMeta &&
                        description.trim().isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.operationText(
                          theme.bodySmall?.copyWith(
                            color: AppTheme.resolve(context, AppTheme.muted),
                            height: 1.4,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 10),
                FadeSlideIn(
                  delay: const Duration(milliseconds: 70),
                  offset: const Offset(0.02, 0),
                  child: trailing!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class AppPanel extends StatelessWidget {
  const AppPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.color = AppTheme.surface,
    this.borderColor = AppTheme.border,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppTheme.fast,
      curve: AppTheme.motionCurve,
      decoration: BoxDecoration(
        color: AppTheme.resolve(context, color),
        borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
        border: Border.all(color: AppTheme.resolve(context, borderColor)),
        boxShadow: color == AppTheme.resolve(context, AppTheme.surface)
            ? AppTheme.cardShadow
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class MetricTile extends StatelessWidget {
  const MetricTile({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.accent = AppTheme.primary,
  });

  final String label;
  final String value;
  final IconData? icon;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final tone = AppTheme.legible(context, accent);
    return AppPanel(
      color: AppTheme.tint(context, accent, .075),
      borderColor: AppTheme.tint(context, accent, .14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 17, color: tone),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  label,
                  style: theme.labelMedium?.copyWith(
                    color: tone,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: theme.titleLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class StudioMark extends StatelessWidget {
  const StudioMark(this.icon, this.accent, {super.key});
  final IconData icon;
  final Color accent;
  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 44,
    decoration: BoxDecoration(
      color: AppTheme.tint(context, accent),
      borderRadius: BorderRadius.circular(11),
    ),
    child: Icon(icon, size: 21, color: AppTheme.legible(context, accent)),
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return AppPanel(
      color: AppTheme.resolve(context, AppTheme.raisedSurface),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: AppTheme.resolve(context, AppTheme.primarySoft),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Icon(
              icon,
              color: AppTheme.resolve(context, AppTheme.primary),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.bodyMedium?.copyWith(
              color: AppTheme.resolve(context, AppTheme.muted),
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class ColorDot extends StatelessWidget {
  const ColorDot({super.key, required this.color, this.size = 12});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppTheme.resolve(context, color),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white, width: 1.5),
      ),
    );
  }
}

class QuietIconButton extends StatelessWidget {
  const QuietIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.color = AppTheme.primary,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      color: AppTheme.resolve(context, color),
      iconSize: 22,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: AppTheme.resolve(context, AppTheme.surface),
        disabledForegroundColor: AppTheme.resolve(context, AppTheme.faint),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusControl),
          side: BorderSide(color: AppTheme.resolve(context, AppTheme.border)),
        ),
      ),
    );
  }
}

class AppChip extends StatelessWidget {
  const AppChip({
    super.key,
    required this.label,
    this.color = AppTheme.primary,
    this.icon,
    this.maxWidth,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final tone = AppTheme.legible(context, color);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth ?? double.infinity),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: AppTheme.tint(context, color),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: tone),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  height: 1.35,
                  color: tone,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AiMarkdownBlock extends StatelessWidget {
  const AiMarkdownBlock({super.key, required this.data, this.bodyFontSize});

  final double? bodyFontSize;

  final String data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final bodyStyle = theme.bodyMedium?.copyWith(
      fontSize: bodyFontSize,
      color: AppTheme.resolve(context, AppTheme.ink),
      height: 1.5,
      fontWeight: FontWeight.w500,
    );

    return SelectionArea(
      child: MarkdownBody(
        data: data,
        selectable: false,
        styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
          p: bodyStyle,
          tableBody: bodyStyle,
          tableHead: bodyStyle?.copyWith(fontWeight: FontWeight.bold),
          listBullet: bodyStyle?.copyWith(
            color: AppTheme.resolve(context, AppTheme.primary),
          ),
          strong: bodyStyle?.copyWith(fontWeight: FontWeight.w800),
          em: bodyStyle?.copyWith(fontStyle: FontStyle.italic),
          h1: theme.titleLarge?.copyWith(
            color: AppTheme.resolve(context, AppTheme.ink),
            fontWeight: FontWeight.w800,
            height: 1.25,
          ),
          h2: theme.titleMedium?.copyWith(
            color: AppTheme.resolve(context, AppTheme.ink),
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
          h3: theme.titleSmall?.copyWith(
            color: AppTheme.resolve(context, AppTheme.ink),
            fontWeight: FontWeight.w800,
            height: 1.35,
          ),
          blockquote: bodyStyle?.copyWith(
            color: AppTheme.resolve(context, AppTheme.muted),
          ),
          code: theme.bodyMedium?.copyWith(
            fontSize: bodyFontSize,
            color: AppTheme.resolve(context, AppTheme.steel),
            backgroundColor: AppTheme.resolve(context, AppTheme.primarySoft),
            fontFamily: 'monospace',
          ),
          codeblockDecoration: BoxDecoration(
            color: AppTheme.resolve(context, AppTheme.primarySoft),
            borderRadius: BorderRadius.circular(AppTheme.radiusControl),
            border: Border.all(
              color: AppTheme.resolve(context, AppTheme.border),
            ),
          ),
          blockSpacing: 10,
          listIndent: 22,
        ),
      ),
    );
  }
}

/// Keep the sheet flush with the usable bottom; Dialog consumes IME insets once.
class MiuixPrompt extends StatelessWidget {
  static Future<bool> confirm(
    BuildContext context, {
    required String title,
    String? message,
    required String action,
    String? cancel,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => MiuixPrompt(
          title: Text(title),
          content: message == null ? null : Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(cancel ?? dialog.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  /// The form owns its controller. Keep validation failures in this route
  /// instead of dismissing it or popping a parent after an asynchronous save.
  static Future<bool> rename(
    BuildContext context, {
    required String title,
    required String label,
    required String initial,
    required Future<void> Function(String value) save,
  }) async {
    var value = initial, saving = false;
    String? error;
    return await showDialog<bool>(
          context: context,
          builder: (_) => StatefulBuilder(
            builder: (dialog, update) => PopScope(
              canPop: !saving,
              child: MiuixPrompt(
                title: Text(title),
                content: TextFormField(
                  initialValue: initial,
                  autofocus: true,
                  readOnly: saving,
                  onChanged: (text) => value = text,
                  decoration: InputDecoration(
                    labelText: label,
                    errorText: error,
                    errorMaxLines: 3,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: saving
                        ? null
                        : () => Navigator.pop(dialog, false),
                    child: Text(dialog.l10n.cancel),
                  ),
                  FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            if (value.trim().isEmpty) {
                              update(
                                () => error = dialog.l10n.ui(
                                  '请输入名称',
                                  'Enter a name',
                                  '名前を入力してください',
                                ),
                              );
                              return;
                            }
                            update(() => saving = true);
                            try {
                              await save(value.trim());
                              if (dialog.mounted) Navigator.pop(dialog, true);
                            } catch (e) {
                              if (dialog.mounted) {
                                update(() {
                                  saving = false;
                                  error = dialog.l10n.localizeError('$e');
                                });
                              }
                            }
                          },
                    child: Text(dialog.l10n.save),
                  ),
                ],
              ),
            ),
          ),
        ) ??
        false;
  }

  const MiuixPrompt({
    super.key,
    required this.title,
    this.content,
    required this.actions,
  });
  final Widget title;
  final Widget? content;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) {
    return Dialog(
      alignment: Alignment.bottomCenter,
      insetPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: MiuixGlass(
        radius: const BorderRadius.vertical(top: Radius.circular(28)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DefaultTextStyle(
                style: Theme.of(context).textTheme.titleLarge!,
                child: title,
              ),
              if (content != null)
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(top: 14),
                    child: content!,
                  ),
                ),
              const SizedBox(height: 16),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                overflowSpacing: 4,
                children: actions,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
