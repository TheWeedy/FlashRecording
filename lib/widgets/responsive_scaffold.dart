import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/app_localizations.dart';
import 'page_fab.dart';

enum AppLayoutSize { mobile, tablet, desktop }

AppLayoutSize layoutSizeForWidth(double width) {
  if (width >= 1100) {
    return AppLayoutSize.desktop;
  }
  if (width >= 700) {
    return AppLayoutSize.tablet;
  }
  return AppLayoutSize.mobile;
}

AppLayoutSize layoutSizeOf(BuildContext context) {
  return layoutSizeForWidth(MediaQuery.sizeOf(context).width);
}

bool isDesktopLayout(BuildContext context) {
  return layoutSizeOf(context) == AppLayoutSize.desktop;
}

class ResponsiveScaffold extends StatelessWidget {
  const ResponsiveScaffold({
    super.key,
    required this.currentIndex,
    required this.onDestinationSelected,
    required this.destinations,
    required this.body,
    required this.mobileItems,
    this.floatingActionButton,
  });

  factory ResponsiveScaffold.workspace({
    required AppLocalizations l10n,
    required int currentIndex,
    required ValueChanged<int> onDestinationSelected,
    required Widget body,
    Widget? floatingActionButton,
  }) {
    final sections = [
      (l10n.navEntries, Icons.schedule_outlined, Icons.schedule_rounded),
      (l10n.navInsights, Icons.donut_large_outlined, Icons.donut_small_rounded),
      (l10n.navNotes, Icons.sticky_note_2_outlined, Icons.sticky_note_2),
      (l10n.navTasks, Icons.checklist_outlined, Icons.checklist),
      (l10n.navFiles, Icons.folder_outlined, Icons.folder_rounded),
      (l10n.navPlan, Icons.dashboard_outlined, Icons.dashboard),
    ];
    return ResponsiveScaffold(
      currentIndex: currentIndex,
      onDestinationSelected: onDestinationSelected,
      body: body,
      floatingActionButton: floatingActionButton,
      destinations: [
        for (final (label, icon, active) in sections)
          NavigationRailDestination(
            icon: Icon(icon),
            selectedIcon: Icon(active),
            label: Text(label),
          ),
      ],
      mobileItems: [
        for (final (label, icon, active) in sections)
          BottomNavigationBarItem(
            icon: Icon(icon),
            activeIcon: Icon(active),
            label: label,
          ),
      ],
    );
  }
  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationRailDestination> destinations;
  final List<BottomNavigationBarItem> mobileItems;
  final Widget body;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    final layoutSize = layoutSizeOf(context);
    if (layoutSize == AppLayoutSize.mobile) {
      final compactLabels =
          MediaQuery.textScalerOf(context).scale(11) * 5.1 >
          MediaQuery.sizeOf(context).width / mobileItems.length;
      return Scaffold(
        body: body,
        bottomNavigationBar: Material(
          color: AppTheme.resolve(context, AppTheme.surface),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      for (final (i, item) in mobileItems.indexed)
                        Expanded(
                          flex: compactLabels && i == currentIndex ? 2 : 1,
                          child: _Destination(
                            hideLabel: compactLabels && i != currentIndex,
                            active: i == currentIndex,
                            icon: i == currentIndex
                                ? item.activeIcon
                                : item.icon,
                            label: item.label ?? '',
                            onTap: () => onDestinationSelected(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        floatingActionButtonLocation: const AppTuckedEndFabLocation(),
        floatingActionButtonAnimator: FloatingActionButtonAnimator.noAnimation,
        floatingActionButton: floatingActionButton,
      );
    }

    return Scaffold(
      body: Row(
        children: [
          if (MediaQuery.sizeOf(context).width >= 1280 &&
              MediaQuery.textScalerOf(context).scale(14) <= 19)
            Material(
              color: AppTheme.resolve(context, AppTheme.surface),
              child: SizedBox(
                width: 208,
                child: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 24,
                    ),
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.timelapse_rounded, size: 30),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              'RecordMyTime',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const Divider(),
                      const SizedBox(height: 16),
                      for (final (i, item) in mobileItems.indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: _Destination(
                            wide: true,
                            active: i == currentIndex,
                            icon: i == currentIndex
                                ? item.activeIcon
                                : item.icon,
                            label: item.label ?? '',
                            onTap: () => onDestinationSelected(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            )
          else
            NavigationRail(
              scrollable: true,
              selectedIndex: currentIndex,
              onDestinationSelected: onDestinationSelected,
              backgroundColor: AppTheme.resolve(context, AppTheme.surface),
              indicatorColor: AppTheme.resolve(context, AppTheme.primarySoft),
              labelType: NavigationRailLabelType.all,
              destinations: destinations,
            ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ],
      ),
      floatingActionButtonLocation: const AppTuckedEndFabLocation(),
      floatingActionButtonAnimator: FloatingActionButtonAnimator.noAnimation,
      floatingActionButton: floatingActionButton,
    );
  }
}

class AdaptiveWorkspace extends StatelessWidget {
  const AdaptiveWorkspace({
    super.key,
    required this.primary,
    this.secondary,
    this.tertiary,
    this.primaryFlex = 5,
    this.secondaryFlex = 4,
    this.tertiaryFlex = 3,
    this.padding = const EdgeInsets.all(AppTheme.space3),
  });

  final Widget primary;
  final Widget? secondary;
  final Widget? tertiary;
  final int primaryFlex;
  final int secondaryFlex;
  final int tertiaryFlex;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[
      Expanded(flex: primaryFlex, child: primary),
      if (secondary != null) ...[
        const SizedBox(width: AppTheme.space3),
        Expanded(flex: secondaryFlex, child: secondary!),
      ],
      if (tertiary != null) ...[
        const SizedBox(width: AppTheme.space3),
        Expanded(flex: tertiaryFlex, child: tertiary!),
      ],
    ];

    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.eyebrow,
    required this.title,
    required this.description,
    this.trailing,
    this.compact = false,
    this.showContext = true,
    this.showCompactMeta = false,
  });

  final String eyebrow;
  final String title;
  final String description;
  final Widget? trailing;
  final bool compact;
  final bool showContext;
  final bool showCompactMeta;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppTheme.resolve(context, AppTheme.border)),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: compact ? 3 : 12),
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
                      color: AppTheme.resolve(context, AppTheme.ink),
                      fontWeight: FontWeight.w800,
                      height: 1.16,
                      fontSize: compact ? 21 : 26,
                      letterSpacing: -.65,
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
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : AppTheme.medium,
                switchInCurve: AppTheme.motionCurve,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.04, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  );
                },
                child: trailing!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SyncActionButton extends StatelessWidget {
  const SyncActionButton({
    super.key,
    required this.onPressed,
    required this.tooltip,
    this.isSyncing = false,
  });

  final Future<void> Function() onPressed;
  final String tooltip;
  final bool isSyncing;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: isSyncing ? null : () => unawaited(onPressed()),
      icon: isSyncing
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync),
      color: AppTheme.resolve(context, AppTheme.primary),
      constraints: const BoxConstraints.tightFor(width: 40, height: 40),
      padding: EdgeInsets.zero,
      iconSize: 19,
      style: IconButton.styleFrom(
        backgroundColor: AppTheme.resolve(context, AppTheme.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: AppTheme.resolve(context, AppTheme.border)),
        ),
      ),
    );
  }
}

class _Destination extends StatelessWidget {
  const _Destination({
    required this.active,
    required this.label,
    required this.icon,
    required this.onTap,
    this.wide = false,
    this.hideLabel = false,
  });
  final bool active, wide, hideLabel;
  final Widget icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final foreground = AppTheme.resolve(
      context,
      active ? AppTheme.primary : AppTheme.muted,
    );
    final symbol = IconTheme(
      data: IconThemeData(color: foreground, size: 22),
      child: icon,
    );
    final caption = Text(
      label,
      maxLines: wide ? 1 : 2,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: foreground,
        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        fontSize: wide ? 14 : 11,
      ),
    );
    final radius = BorderRadius.circular(12);
    return Semantics(
      button: true,
      selected: active,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: label,
        child: Material(
          borderRadius: radius,
          color: active
              ? AppTheme.resolve(context, AppTheme.primarySoft)
              : Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              constraints: const BoxConstraints(minHeight: 52),
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 14 : 1,
                vertical: 6,
              ),
              child: wide
                  ? Row(
                      children: [
                        symbol,
                        const SizedBox(width: 12),
                        Expanded(child: caption),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        symbol,
                        if (!hideLabel) ...[const SizedBox(height: 3), caption],
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
