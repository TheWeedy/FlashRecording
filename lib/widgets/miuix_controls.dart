import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

class MiuixSegments<T extends Object> extends StatelessWidget {
  const MiuixSegments({
    super.key,
    required this.segments,
    required this.selected,
    required this.onSelectionChanged,
  });
  final List<ButtonSegment<T>> segments;
  final Set<T> selected;
  final ValueChanged<Set<T>> onSelectionChanged;
  @override
  Widget build(BuildContext context) {
    Widget label(ButtonSegment<T> s) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (s.icon != null) ...[s.icon!, const SizedBox(width: 4)],
          Flexible(child: s.label ?? const SizedBox.shrink()),
        ],
      ),
    );
    final rail = AppTheme.resolve(context, AppTheme.raisedSurface),
        thumb = AppTheme.resolve(context, AppTheme.surface);
    if (MediaQuery.disableAnimationsOf(context)) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: rail,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            for (final s in segments)
              Expanded(
                child: Semantics(
                  selected: selected.contains(s.value),
                  child: TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: selected.contains(s.value)
                          ? thumb
                          : rail,
                    ),
                    onPressed: () => onSelectionChanged({s.value}),
                    child: label(s),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return CupertinoSlidingSegmentedControl<T>(
      backgroundColor: rail,
      thumbColor: thumb,
      groupValue: selected.single,
      children: {for (final s in segments) s.value: label(s)},
      onValueChanged: (v) {
        if (v != null) onSelectionChanged({v});
      },
    );
  }
}

class MiuixSwitchTile extends StatelessWidget {
  const MiuixSwitchTile({
    super.key,
    required this.secondary,
    this.subtitle,
    required this.title,
    required this.value,
    required this.onChanged,
  });
  final Widget secondary, title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      toggled: value,
      child: ListTile(
        leading: secondary,
        subtitle: subtitle,
        title: title,
        onTap: () => onChanged(!value),
        trailing: ExcludeSemantics(
          child: CupertinoSwitch(
            value: value,
            onChanged: onChanged,
            activeTrackColor: Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    ),
  );
}
