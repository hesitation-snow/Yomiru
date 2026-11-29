import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_motion.dart';

abstract final class AppTheme {
  static SliderThemeData sliderThemeOf(
    ColorScheme scheme,
    TextTheme textTheme, {
    double trackHeight = 12,
    double thumbHeight = 32,
  }) {
    return SliderThemeData(
      trackHeight: trackHeight,
      trackGap: 6,
      trackShape: const GappedSliderTrackShape(),
      thumbShape: const HandleThumbShape(),
      thumbSize: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) {
          return Size(2, thumbHeight);
        }
        return Size(4, thumbHeight);
      }),
      tickMarkShape: SliderTickMarkShape.noTickMark,
      overlayShape: SliderComponentShape.noOverlay,
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.secondaryContainer,
      disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.38),
      disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: 0.12),
      thumbColor: scheme.primary,
      disabledThumbColor: scheme.onSurface.withValues(alpha: 0.38),
      valueIndicatorShape: const RoundedRectSliderValueIndicatorShape(),
      valueIndicatorColor: scheme.inverseSurface,
      valueIndicatorTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onInverseSurface,
        fontWeight: FontWeight.w600,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
    );
  }

  static ThemeData build(Brightness brightness,
      {Color? seedColor, bool pureBlack = false}) {
    var scheme = ColorScheme.fromSeed(
      seedColor: seedColor ?? const Color(0xFF5C6BC0),
      brightness: brightness,
    );
    final dark = brightness == Brightness.dark;
    if (dark && pureBlack) {
      scheme = scheme.copyWith(
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: const Color(0xFF0D0D10),
        surfaceContainer: const Color(0xFF141418),
        surfaceContainerHigh: const Color(0xFF1C1C22),
        surfaceContainerHighest: const Color(0xFF26262E),
        onSurface: const Color(0xFFE8E8EE),
      );
    }
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    final base = ThemeData(useMaterial3: true, colorScheme: scheme);
    return base.copyWith(
      pageTransitionsTheme: AppMotion.disabled
          ? AppMotion.noPageTransitions
          : const PageTransitionsTheme(),
      splashFactory: AppMotion.disabled ? NoSplash.splashFactory : null,
      hoverColor: Colors.transparent,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        titleTextStyle: base.textTheme.titleMedium?.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: brightness,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: shape,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide(color: scheme.primary, width: 2)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: scheme.secondaryContainer,
        height: 64,
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
              fontSize: 11,
              color: states.contains(WidgetState.selected)
                  ? scheme.onSurface
                  : scheme.onSurfaceVariant,
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w600
                  : FontWeight.normal,
            )),
      ),
      dividerTheme: DividerThemeData(
          color: scheme.outlineVariant, thickness: .5, space: 1),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        tileColor: Colors.transparent,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        shape: shape,
      ),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
        minimumSize: const Size(64, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      )),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      )),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(minimumSize: const Size(40, 40))),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
        clipBehavior: Clip.antiAlias,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titleTextStyle: base.textTheme.titleLarge?.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: base.textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          height: 1.45,
        ),
      ),
      tabBarTheme: TabBarThemeData(
        dividerColor: scheme.outlineVariant.withValues(alpha: 0.45),
        dividerHeight: 0.5,
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: scheme.primary,
        labelStyle: base.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: base.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 6,
        backgroundColor:
            dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest,
        actionTextColor: scheme.primary,
        disabledActionTextColor: scheme.onSurface.withValues(alpha: 0.38),
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        contentTextStyle: base.textTheme.bodyMedium?.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
          height: 1.35,
          color: scheme.onSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: dark ? 0.42 : 0.55),
          ),
        ),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(seconds: 2),
        showDuration: Duration(milliseconds: 1500),
        triggerMode: TooltipTriggerMode.manual,
      ),
      chipTheme: base.chipTheme.copyWith(
        side: BorderSide.none,
        backgroundColor: scheme.surfaceContainerHigh,
        selectedColor: scheme.secondaryContainer,
        disabledColor: scheme.surfaceContainerHigh,
        showCheckmark: false,
        labelStyle: base.textTheme.labelMedium
            ?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w500),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        shape: const StadiumBorder(),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: const WidgetStatePropertyAll(BorderSide.none),
          backgroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? scheme.secondaryContainer
                  : scheme.surfaceContainerHigh),
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? scheme.onSecondaryContainer
                  : scheme.onSurfaceVariant),
          textStyle: WidgetStatePropertyAll(base.textTheme.labelMedium),
          padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
        ),
      ),
      sliderTheme: sliderThemeOf(scheme, base.textTheme),
    );
  }
}

double bottomBarSafePadding(BuildContext context, {double base = 8}) {
  final inset = MediaQuery.paddingOf(context).bottom;
  if (inset <= 0) return base;
  if (Theme.of(context).platform == TargetPlatform.iOS) {
    final trimmed = inset > 24 ? inset - 14 : math.max(inset - 2, 16.0);
    return math.max(base, trimmed);
  }
  return inset + base;
}
