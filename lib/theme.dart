// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backend/system_accent.dart';

/// Seed color for the "ghost" brand: violet drifting into indigo.
const Color kGhostSeedColor = Color(0xFF7C4DFF);

/// Accent palettes selectable in Settings. [seed] is null for [system]:
/// the platform accent (Android 12+) is used when available, with
/// [kGhostSeedColor] as the fallback.
enum AccentColor {
  system('system', null),
  violet('violet', Color(0xFF7C4DFF)),
  blue('blue', Color(0xFF3D6BFF)),
  teal('teal', Color(0xFF00B3A4)),
  green('green', Color(0xFF2FA35C)),
  amber('amber', Color(0xFFFFB300)),
  orange('orange', Color(0xFFFF7A1A)),
  red('red', Color(0xFFE5484D)),
  pink('pink', Color(0xFFE0459B));

  const AccentColor(this.id, this.seed);

  /// Identifier persisted in SharedPreferences ([ThemeController.accent]).
  final String id;

  /// Seed color of the palette, or null when the platform accent is used.
  final Color? seed;

  /// Resolves a persisted [id], defaulting to [AccentColor.system] for
  /// absent or unknown values.
  static AccentColor fromId(String? id) {
    for (final AccentColor accent in AccentColor.values) {
      if (accent.id == id) {
        return accent;
      }
    }
    return AccentColor.system;
  }
}

/// Material 3 shape scale, in dp. Components take their corner radii from
/// here (or from `ThemeData` component themes) instead of inventing values:
/// small = chips/tooltips, medium = cards/list items, large = FABs and big
/// surfaces, extraLarge = dialogs and modal sheets.
abstract final class GhostShape {
  static const double small = 8;
  static const double medium = 12;
  static const double large = 16;
  static const double extraLarge = 28;

  /// Corner radius of the grouped settings cards (ExteraNext uses 18dp for
  /// the same purpose - AppConfig.borderRadius).
  static const double group = 18;

  static const BorderRadius smallRadius = BorderRadius.all(
    Radius.circular(small),
  );
  static const BorderRadius mediumRadius = BorderRadius.all(
    Radius.circular(medium),
  );
  static const BorderRadius largeRadius = BorderRadius.all(
    Radius.circular(large),
  );
  static const BorderRadius extraLargeRadius = BorderRadius.all(
    Radius.circular(extraLarge),
  );
  static const BorderRadius groupRadius = BorderRadius.all(
    Radius.circular(group),
  );
}

/// Semantic status colors (success/warning), kept outside [ColorScheme]:
/// reseeding the accent or switching to AMOLED must never change what "ok"
/// and "warning" look like. Both variants are chosen for contrast on their
/// own brightness instead of reusing one hardcoded green/orange pair.
class GhostStatusColors extends ThemeExtension<GhostStatusColors> {
  const GhostStatusColors({required this.success, required this.warning});

  final Color success;
  final Color warning;

  /// Light/dark defaults; also the fallback when an ancestor theme (a plain
  /// MaterialApp in a test or a nested app) never registered the extension.
  static const GhostStatusColors light = GhostStatusColors(
    success: Color(0xFF2E7D32),
    warning: Color(0xFFEF6C00),
  );
  static const GhostStatusColors dark = GhostStatusColors(
    success: Color(0xFF66BB6A),
    warning: Color(0xFFFFB74D),
  );

  static GhostStatusColors of(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return theme.extension<GhostStatusColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  GhostStatusColors copyWith({Color? success, Color? warning}) {
    return GhostStatusColors(
      success: success ?? this.success,
      warning: warning ?? this.warning,
    );
  }

  @override
  GhostStatusColors lerp(ThemeExtension<GhostStatusColors>? other, double t) {
    if (other is! GhostStatusColors) {
      return this;
    }
    return GhostStatusColors(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
    );
  }
}

/// Builds the Material 3 theme for [brightness].
///
/// [seedColor] seeds the generated [ColorScheme] (callers pass the active
/// accent, see [ThemeController.seedColor]); [amoled] swaps the dark
/// surface ramp for true black surfaces (ignored in light mode). The app
/// ships light and dark variants; dark is the default (see
/// [ThemeMode.dark] in `ThemeController`).
ThemeData buildGhostTheme(
  Brightness brightness, {
  Color seedColor = kGhostSeedColor,
  bool amoled = false,
}) {
  ColorScheme colorScheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
  );
  final bool isDark = brightness == Brightness.dark;

  // AMOLED: replace the dark surface ramp with a true-black one. With the
  // stock M3 ramp the surfaces stay dark grey; going black alone would not
  // stick either because M3 elevation tints (surfaceTint) would lighten
  // true black back towards grey - so the tint is dropped as well. Elevation
  // overlays then flatten out and OLED pixels switch off. Light mode
  // ignores [amoled].
  if (isDark && amoled) {
    colorScheme = colorScheme.copyWith(
      surface: const Color(0xFF000000),
      surfaceDim: const Color(0xFF000000),
      surfaceBright: const Color(0xFF1C1C1C),
      surfaceContainerLowest: const Color(0xFF000000),
      surfaceContainerLow: const Color(0xFF0A0A0A),
      surfaceContainer: const Color(0xFF101010),
      surfaceContainerHigh: const Color(0xFF161616),
      surfaceContainerHighest: const Color(0xFF1C1C1C),
      surfaceTint: Colors.transparent,
    );
  }

  final GhostStatusColors statusColors = isDark
      ? GhostStatusColors.dark
      : GhostStatusColors.light;

  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    brightness: brightness,
    scaffoldBackgroundColor: isDark
        ? colorScheme.surface
        // Slightly tinted background so cards pop in light mode.
        : Color.alphaBlend(
            colorScheme.primary.withValues(alpha: 0.04),
            colorScheme.surface,
          ),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      elevation: 0,
      // M3 large-scrolled app bar elevation.
      scrolledUnderElevation: 3,
      backgroundColor: colorScheme.surface,
      foregroundColor: colorScheme.onSurface,
      // M3 top app bar titles are titleLarge (22sp).
      titleTextStyle: TextStyle(
        color: colorScheme.onSurface,
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
    ),
    navigationDrawerTheme: NavigationDrawerThemeData(
      backgroundColor: colorScheme.surfaceContainerLow,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      indicatorColor: colorScheme.secondaryContainer,
      indicatorShape: const StadiumBorder(),
      tileHeight: 56,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>((
        Set<WidgetState> states,
      ) {
        return TextStyle(
          color: states.contains(WidgetState.selected)
              ? colorScheme.onSecondaryContainer
              : colorScheme.onSurfaceVariant,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w500,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData?>((
        Set<WidgetState> states,
      ) {
        return IconThemeData(
          color: states.contains(WidgetState.selected)
              ? colorScheme.onSecondaryContainer
              : colorScheme.onSurfaceVariant,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      // Fields stay one tonal step above the darker settings containers.
      // Light mode keeps the standard highest-container filled-field tone.
      fillColor: isDark
          ? colorScheme.surfaceContainerHigh
          : colorScheme.surfaceContainerHighest,
      border: OutlineInputBorder(
        borderRadius: GhostShape.mediumRadius,
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: GhostShape.mediumRadius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: GhostShape.mediumRadius,
        borderSide: BorderSide(color: colorScheme.primary, width: 1.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        // Do not let desktop's adaptive compact density shorten buttons
        // relative to Android; both platforms keep the same MD3 height.
        visualDensity: VisualDensity.standard,
        shape: const StadiumBorder(),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        visualDensity: VisualDensity.standard,
        shape: const StadiumBorder(),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.smallRadius),
      side: BorderSide(color: colorScheme.outlineVariant),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: const RoundedRectangleBorder(
        borderRadius: GhostShape.mediumRadius,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
      thickness: 1,
      space: 1,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      // Same 18dp radius as the grouped settings cards (ExteraNext-style),
      // so dashboard/profile/rule cards match the settings groups.
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.groupRadius),
      // M3 filled/elevated card tone, identical in both brightnesses: the
      // previous dark-only translucent onSurface wash read as flat grey.
      color: colorScheme.surfaceContainerLow,
      margin: const EdgeInsets.symmetric(vertical: 4),
    ),
    listTileTheme: ListTileThemeData(
      shape: const RoundedRectangleBorder(
        borderRadius: GhostShape.mediumRadius,
      ),
      iconColor: colorScheme.onSurfaceVariant,
      // Flutter defaults to VisualDensity.compact on desktop, which squeezes
      // a 40dp CircleAvatar into a ~48dp row and leaves almost no space
      // above/below it. Keep the standard mobile-like rhythm everywhere so
      // the settings icons have real vertical breathing room.
      visualDensity: VisualDensity.standard,
      minVerticalPadding: 8,
    ),
    // M3 default icon tone; anything meaningful (status, selected, primary
    // actions) still sets its own color explicitly.
    iconTheme: IconThemeData(color: colorScheme.onSurfaceVariant),
    // M3 component defaults not covered above.
    dialogTheme: DialogThemeData(
      elevation: 0,
      backgroundColor: colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: GhostShape.extraLargeRadius,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colorScheme.surfaceContainerLow,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(GhostShape.extraLarge),
        ),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: colorScheme.primaryContainer,
      foregroundColor: colorScheme.onPrimaryContainer,
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.largeRadius),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        visualDensity: VisualDensity.standard,
        shape: const StadiumBorder(),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: colorScheme.primary,
      linearTrackColor: colorScheme.surfaceContainerHighest,
      circularTrackColor: colorScheme.surfaceContainerHighest,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: colorScheme.inverseSurface,
        borderRadius: GhostShape.smallRadius,
      ),
      textStyle: TextStyle(color: colorScheme.onInverseSurface),
    ),
    extensions: <ThemeExtension<dynamic>>[statusColors],
  );
}

/// Pill-shaped style for FilledButtons used as primary actions in dialogs.
final ButtonStyle dialogFilledButtonStyle = FilledButton.styleFrom(
  shape: const StadiumBorder(),
);

/// Owns the persisted theme selections (mode, accent color, AMOLED) and
/// exposes them to `MaterialApp`.
class ThemeController extends ChangeNotifier {
  ThemeController({
    required this.preferences,
    this._systemAccentResolver = defaultSystemAccentResolver,
  });

  /// Storage key under SharedPreferences. Kept separate from [AppSettings]
  /// because the settings model in `lib/backend` is fixed.
  static const String storageKey = 'ghost_proxy.themeMode';

  /// Storage key for the persisted [AccentColor.id]
  /// ([AccentColor.system] when absent or unknown).
  static const String accentStorageKey = 'ghost_proxy.accentColor';

  /// Storage key for the persisted AMOLED toggle (false when absent).
  static const String amoledStorageKey = 'ghost_proxy.amoled';

  /// SharedPreferences instance the controller reads and writes through.
  final SharedPreferences preferences;

  final SystemAccentResolver _systemAccentResolver;

  ThemeMode _themeMode = ThemeMode.dark;

  /// [AccentColor.system] is the default so the app matches the platform
  /// look out of the box: on Android 12+ Material You keeps the wallpaper's
  /// accent in sync with the theme without any configuration, and on other
  /// platforms it degrades to the brand violet below.
  AccentColor _accent = AccentColor.system;

  bool _amoled = false;

  Color? _systemAccent;

  ThemeMode get themeMode => _themeMode;

  /// The accent palette selected in Settings (default [AccentColor.system]).
  ///
  /// [AccentColor.system] is the default so the app matches the platform
  /// look out of the box: on Android 12+ Material You keeps the wallpaper's
  /// accent in sync with the theme without any configuration, on other
  /// platforms it degrades to the brand violet ([seedColor]).
  AccentColor get accent => _accent;

  /// Whether the dark theme uses true-black (AMOLED) surfaces. Meaningful
  /// in the dark theme only: in light mode surfaces stay tinted
  /// ([buildGhostTheme] ignores the flag), where near-black would hurt
  /// readability instead of saving power.
  bool get amoled => _amoled;

  /// The platform accent color, or null while it is unknown/unavailable
  /// (non-Android platforms, Android < 12, channel failure).
  Color? get systemAccent => _systemAccent;

  /// The effective theme seed: the palette's own color, else the resolved
  /// platform accent, else [kGhostSeedColor]. The brand violet is the
  /// terminal fallback so the app keeps its identity everywhere the system
  /// accent cannot serve (desktop, tests, Android < 12, failed lookups).
  Color get seedColor => _accent.seed ?? _systemAccent ?? kGhostSeedColor;

  /// Loads persisted values, falling back to [ThemeMode.dark],
  /// [AccentColor.system] and `amoled: false`.
  void load() {
    final String? stored = preferences.getString(storageKey);
    if (stored != null) {
      for (final ThemeMode mode in ThemeMode.values) {
        if (mode.name == stored) {
          _themeMode = mode;
          break;
        }
      }
    }
    _accent = AccentColor.fromId(preferences.getString(accentStorageKey));
    _amoled = preferences.getBool(amoledStorageKey) ?? false;
  }

  /// Persists and applies [mode].
  Future<void> setThemeMode(ThemeMode mode) async {
    if (mode == _themeMode) {
      return;
    }
    _themeMode = mode;
    notifyListeners();
    await preferences.setString(storageKey, mode.name);
  }

  /// Persists and applies [accent]; a no-op when it is already selected.
  /// Selecting [AccentColor.system] schedules a one-shot
  /// [refreshSystemAccent] (fire-and-forget) when no system accent is
  /// known yet, so the switch already shows the wallpaper color instead of
  /// the brand violet.
  Future<void> setAccent(AccentColor accent) async {
    if (accent == _accent) {
      return;
    }
    _accent = accent;
    notifyListeners();
    await preferences.setString(accentStorageKey, accent.id);
    if (accent == AccentColor.system && _systemAccent == null) {
      unawaited(refreshSystemAccent());
    }
  }

  /// Persists and applies the AMOLED toggle; a no-op when unchanged. See
  /// [amoled] for why the flag is dark-only.
  Future<void> setAmoled(bool enabled) async {
    if (enabled == _amoled) {
      return;
    }
    _amoled = enabled;
    notifyListeners();
    await preferences.setBool(amoledStorageKey, enabled);
  }

  /// Re-reads the platform accent color through the injected
  /// [SystemAccentResolver]; safe to call anywhere (the default resolver
  /// answers null off Android 12+) and idempotent: listeners are notified
  /// only when the value actually changed. Resolver failures are swallowed
  /// as null (silent fallback, see `defaultSystemAccentResolver`).
  Future<void> refreshSystemAccent() async {
    Color? resolved;
    try {
      resolved = await _systemAccentResolver();
    } catch (_) {
      resolved = null;
    }
    if (resolved == _systemAccent) {
      return;
    }
    _systemAccent = resolved;
    notifyListeners();
  }
}
