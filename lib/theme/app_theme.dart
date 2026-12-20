import 'package:flutter/material.dart';

class AppTheme {
  const AppTheme._();

  static const fontSerif = 'NotoSerif';
  static const fontSongti = 'NotoSerifSC';
  static const fontSans = 'Roboto';
  static const fontFallback = <String>[fontSongti, 'serif'];
  static const fontSansFallback = <String>[fontSongti, 'sans-serif'];

  static const background = Color(0xFFF6F7FA);
  static const surface = Color(0xFFFFFFFF);
  static const raisedSurface = Color(0xFFEEF0F5);
  static const ink = Color(0xFF191D31);
  static const muted = Color(0xFF525B70);
  static const faint = Color(0xFF626B80);
  static const border = Color(0xFFE0E3EC);
  static const primary = Color(0xFF4945CE);
  static const primarySoft = Color(0xFFECEBFF);
  static const copper = Color(0xFFAA5025);
  static const copperSoft = Color(0xFFFFECE0);
  static const steel = Color(0xFF3164BD);
  static const steelSoft = Color(0xFFEAF0FF);
  static const sunshine = Color(0xFFF3C84B);
  static const sunshineSoft = Color(0xFFFFF6CF);
  static const success = Color(0xFF137C68);
  static const warning = Color(0xFFD49325);
  static const danger = Color(0xFFD35261);

  static Color resolve(BuildContext context, Color color) =>
      Theme.of(context).brightness == Brightness.dark
      ? (_dark[color] ?? color)
      : color;
  static final _dark = <Color, Color>{
    background: Color(0xFF10121B),
    surface: Color(0xFF1C2030),
    raisedSurface: Color(0xFF272C40),
    ink: Color(0xFFF3F4F7),
    muted: Color(0xFFC2C5CD),
    faint: Color(0xFFB2BFBA),
    border: Color(0xFF394058),
    primary: Color(0xFFB8B5FF),
    primarySoft: Color(0xFF343160),
    copper: Color(0xFFFFAC83),
    copperSoft: Color(0xFF49342C),
    steel: Color(0xFFA4BFFF),
    steelSoft: Color(0xFF29364D),
    sunshine: Color(0xFFF3C84B),
    sunshineSoft: Color(0xFF413A23),
    danger: Color(0xFFFF99A2),
    success: Color(0xFF85D7AC),
    warning: Color(0xFFF4C275),
  };
  // Retain arbitrary tag colors for marks, but ensure readable text on tints.
  static Color tint(BuildContext c, Color accent, [double strength = .09]) =>
      Color.alphaBlend(
        resolve(c, accent).withValues(alpha: strength),
        resolve(c, surface),
      );

  static Color legible(BuildContext c, Color accent, {Color? backgroundColor}) {
    final bg = (backgroundColor ?? tint(c, accent)).computeLuminance() + .05;
    final original = resolve(c, accent).withValues(alpha: 1);
    final target = resolve(c, ink);
    for (int i = 0; i <= 10; i++) {
      final color = Color.lerp(original, target, i / 10)!;
      final fg = color.computeLuminance() + .05;
      if (fg / bg >= 4.5 || bg / fg >= 4.5) return color;
    }
    return target;
  }

  static double cardRadius(BuildContext context) {
    final shape = Theme.of(context).cardTheme.shape;
    return shape is RoundedRectangleBorder
        ? shape.borderRadius.resolve(Directionality.of(context)).topLeft.x
        : 13.2;
  }

  static const radiusControl = 12.0;
  static const radiusSheet = 24.0;
  static const radiusPill = 999.0;
  static const pagePadding = 16.0;
  static const space1 = 6.0;
  static const space2 = 10.0;
  static const space3 = 16.0;
  static const space4 = 22.0;
  static const space5 = 30.0;
  static const space6 = 42.0;
  static const fast = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 260);
  static const slow = Duration(milliseconds: 520);
  static const motionCurve = Curves.easeOutCubic;
  static const motionOffset = Offset(0, 0.025);

  static final cardShadow = <BoxShadow>[
    BoxShadow(
      color: ink.withValues(alpha: 0.025),
      blurRadius: 12,
      offset: const Offset(0, 4),
    ),
  ];

  static final liftShadow = <BoxShadow>[
    BoxShadow(
      color: primary.withValues(alpha: 0.18),
      blurRadius: 22,
      offset: const Offset(0, 4),
    ),
  ];

  static ThemeData light({
    bool dark = false,
    bool still = false,
    int cardRadiusPercent = 60,
  }) {
    Color tone(Color c) => dark ? _dark[c] ?? c : c;
    final background = tone(AppTheme.background);
    final surface = tone(AppTheme.surface);
    final ink = tone(AppTheme.ink);
    final muted = tone(AppTheme.muted);
    final border = tone(AppTheme.border);
    final primary = tone(AppTheme.primary);
    final primarySoft = tone(AppTheme.primarySoft);
    final raisedSurface = tone(AppTheme.raisedSurface);
    final copper = tone(AppTheme.copper);
    final danger = tone(AppTheme.danger);
    final faint = tone(AppTheme.faint);
    final onPrimary = dark ? const Color(0xff102322) : Colors.white;

    // Keep the original default; give the upper percentage steps a visible spread.
    final radius = cardRadiusPercent <= 60
        ? 22 * cardRadiusPercent / 100
        : 13.2 + (cardRadiusPercent - 60) * .55;
    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: primary,
      secondary: copper,
      surface: surface,
      error: danger,
    );

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      fontFamily: fontSans,
    );
    final textTheme = _withFonts(base.textTheme);

    return base.copyWith(
      splashFactory: still ? NoSplash.splashFactory : null,
      pageTransitionsTheme: still
          ? PageTransitionsTheme(
              builders: {
                for (final platform in TargetPlatform.values)
                  platform: const _StillTransition(),
              },
            )
          : null,
      dividerTheme: DividerThemeData(color: border, thickness: 1, space: 1),
      focusColor: primary.withValues(alpha: .16),
      hoverColor: primary.withValues(alpha: .06),
      textTheme: textTheme.copyWith(
        titleLarge: textTheme.titleLarge?.copyWith(
          letterSpacing: -.55,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: textTheme.titleMedium?.copyWith(
          letterSpacing: -.18,
          fontWeight: FontWeight.w600,
        ),
      ),
      primaryTextTheme: _withFonts(base.primaryTextTheme),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        centerTitle: false,
        titleSpacing: 12,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: ink,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: border),
        ),
      ),
      dialogTheme: DialogThemeData(
        alignment: Alignment.bottomCenter,
        insetPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
        constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSheet),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          color: ink,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: muted),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        textStyle: textTheme.bodyMedium?.copyWith(
          color: ink,
          fontWeight: FontWeight.w700,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          side: BorderSide(color: border),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: border,
        dragHandleSize: Size(42, 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(radiusSheet),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: raisedSurface,
        labelStyle: TextStyle(color: muted, fontWeight: FontWeight.w600),
        hintStyle: TextStyle(color: faint),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: primary, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style:
            FilledButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: onPrimary,
              minimumSize: const Size(44, 46),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusControl),
              ),
              textStyle: textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              splashFactory: NoSplash.splashFactory,
              foregroundBuilder: (context, states, child) => Transform.scale(
                scale: !still && states.contains(WidgetState.pressed)
                    ? 0.965
                    : 1,
                child: child,
              ),
              animationDuration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
            ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style:
            ElevatedButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: onPrimary,
              elevation: 0,
              minimumSize: const Size(44, 46),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusControl),
              ),
              textStyle: textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              splashFactory: NoSplash.splashFactory,
              foregroundBuilder: (context, states, child) => Transform.scale(
                scale: !still && states.contains(WidgetState.pressed)
                    ? 0.965
                    : 1,
                child: child,
              ),
              animationDuration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
            ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style:
            OutlinedButton.styleFrom(
              foregroundColor: primary,
              side: BorderSide(color: border),
              minimumSize: const Size(44, 46),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusControl),
              ),
              textStyle: textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              splashFactory: NoSplash.splashFactory,
              foregroundBuilder: (context, states, child) => Transform.scale(
                scale: !still && states.contains(WidgetState.pressed)
                    ? 0.965
                    : 1,
                child: child,
              ),
              animationDuration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
            ),
      ),
      textButtonTheme: TextButtonThemeData(
        style:
            TextButton.styleFrom(
              foregroundColor: primary,
              textStyle: textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              splashFactory: NoSplash.splashFactory,
              foregroundBuilder: (context, states, child) => Transform.scale(
                scale: !still && states.contains(WidgetState.pressed)
                    ? 0.965
                    : 1,
                child: child,
              ),
              animationDuration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
            ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: onPrimary,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        sizeConstraints: BoxConstraints.tightFor(width: 58, height: 58),
        smallSizeConstraints: BoxConstraints.tightFor(width: 46, height: 46),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radiusControl)),
        ),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: surface,
        selectedItemColor: primary,
        unselectedItemColor: muted,
        type: BottomNavigationBarType.fixed,
        showUnselectedLabels: false,
        elevation: 0,
        selectedLabelStyle: TextStyle(fontWeight: FontWeight.w800),
        unselectedLabelStyle: TextStyle(fontWeight: FontWeight.w600),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: ink,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: background,
          fontWeight: FontWeight.w600,
        ),
        behavior: SnackBarBehavior.fixed,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusControl),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primarySoft
                : raisedSurface,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected) ? primary : muted,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: border)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radiusControl),
            ),
          ),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: raisedSurface,
        selectedColor: primarySoft,
        disabledColor: raisedSurface,
        labelStyle: textTheme.labelLarge?.copyWith(
          color: muted,
          fontWeight: FontWeight.w800,
        ),
        secondaryLabelStyle: textTheme.labelLarge?.copyWith(
          color: primary,
          fontWeight: FontWeight.w900,
        ),
        side: BorderSide(color: border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusControl),
        ),
      ),
    );
  }

  static TextTheme _withFonts(TextTheme theme) {
    TextStyle? apply(TextStyle? style) => style?.copyWith(
      fontFamily: fontSans,
      fontFamilyFallback: const ["sans-serif"],
      letterSpacing: 0,
      color: style.color ?? ink,
    );
    return TextTheme(
      displayLarge: apply(theme.displayLarge),
      displayMedium: apply(theme.displayMedium),
      displaySmall: apply(theme.displaySmall),
      headlineLarge: apply(theme.headlineLarge),
      headlineMedium: apply(theme.headlineMedium),
      headlineSmall: apply(theme.headlineSmall),
      titleLarge: apply(theme.titleLarge),
      titleMedium: apply(theme.titleMedium),
      titleSmall: apply(theme.titleSmall),
      bodyLarge: apply(theme.bodyLarge),
      bodyMedium: apply(theme.bodyMedium),
      bodySmall: apply(theme.bodySmall),
      labelLarge: apply(theme.labelLarge),
      labelMedium: apply(theme.labelMedium),
      labelSmall: apply(theme.labelSmall),
    );
  }

  static TextStyle? operationText(TextStyle? style) => style?.copyWith(
    fontFamily: fontSans,
    fontFamilyFallback: fontSansFallback,
    letterSpacing: 0,
  );
}

class _StillTransition extends PageTransitionsBuilder {
  const _StillTransition();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
