// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/theme.dart';

void main() {
  test('dark + amoled replaces the surface ramp with true black', () {
    final ThemeData theme = buildGhostTheme(Brightness.dark, amoled: true);
    final ColorScheme scheme = theme.colorScheme;

    expect(theme.brightness, Brightness.dark);
    expect(scheme.surface, const Color(0xFF000000));
    expect(scheme.surfaceContainerLow, const Color(0xFF0A0A0A));
    expect(scheme.surfaceTint, Colors.transparent);
    expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
  });

  test('dark without amoled keeps the stock M3 surface ramp', () {
    final ThemeData theme = buildGhostTheme(Brightness.dark);

    expect(theme.brightness, Brightness.dark);
    expect(theme.colorScheme.surface, isNot(const Color(0xFF000000)));
  });

  test('light mode ignores amoled', () {
    final ThemeData plain = buildGhostTheme(Brightness.light);
    final ThemeData amoled = buildGhostTheme(Brightness.light, amoled: true);

    expect(amoled.colorScheme.surface, plain.colorScheme.surface);
    expect(amoled.scaffoldBackgroundColor, plain.scaffoldBackgroundColor);
  });

  test(
    'default dark build matches the brand-seeded ColorScheme; seeds diverge',
    () {
      final ThemeData defaultDark = buildGhostTheme(Brightness.dark);
      final ColorScheme brandScheme = ColorScheme.fromSeed(
        seedColor: kGhostSeedColor,
        brightness: Brightness.dark,
      );
      expect(defaultDark.colorScheme.primary, brandScheme.primary);

      final Color redPrimary = buildGhostTheme(
        Brightness.dark,
        seedColor: AccentColor.red.seed!,
      ).colorScheme.primary;
      final Color bluePrimary = buildGhostTheme(
        Brightness.dark,
        seedColor: AccentColor.blue.seed!,
      ).colorScheme.primary;
      expect(redPrimary, isNot(bluePrimary));
      expect(redPrimary, isNot(brandScheme.primary));
    },
  );

  test('M3 shape scale drives cards, dialogs and chips', () {
    final ThemeData theme = buildGhostTheme(Brightness.dark);

    final RoundedRectangleBorder card =
        theme.cardTheme.shape! as RoundedRectangleBorder;
    expect(card.borderRadius, GhostShape.groupRadius);
    expect(theme.cardTheme.color, theme.colorScheme.surfaceContainerLow);

    final RoundedRectangleBorder dialog =
        theme.dialogTheme.shape! as RoundedRectangleBorder;
    expect(dialog.borderRadius, GhostShape.extraLargeRadius);

    final RoundedRectangleBorder chip =
        theme.chipTheme.shape! as RoundedRectangleBorder;
    expect(chip.borderRadius, GhostShape.smallRadius);
  });

  test('status colors are a registered extension with light/dark variants', () {
    final GhostStatusColors dark = buildGhostTheme(Brightness.dark)
        .extension<GhostStatusColors>()!;
    final GhostStatusColors light = buildGhostTheme(Brightness.light)
        .extension<GhostStatusColors>()!;
    expect(dark.success, GhostStatusColors.dark.success);
    expect(dark.warning, GhostStatusColors.dark.warning);
    expect(light.success, GhostStatusColors.light.success);
    expect(light.warning, GhostStatusColors.light.warning);
    expect(dark.success, isNot(light.success));
  });

  test('buttons are rounded and dark inputs sit above darker containers', () {
    final ThemeData theme = buildGhostTheme(Brightness.dark);
    for (final ButtonStyle? style in <ButtonStyle?>[
      theme.filledButtonTheme.style,
      theme.outlinedButtonTheme.style,
      theme.textButtonTheme.style,
    ]) {
      final OutlinedBorder? shape = style?.shape?.resolve(<WidgetState>{});
      expect(shape, isA<StadiumBorder>());
      expect(
        style?.visualDensity,
        VisualDensity.standard,
        reason: 'desktop buttons must keep Android-like button height',
      );
    }
    expect(
      theme.inputDecorationTheme.fillColor,
      theme.colorScheme.surfaceContainerHigh,
    );
    expect(
      theme.progressIndicatorTheme.linearTrackColor,
      theme.colorScheme.surfaceContainerHighest,
    );
  });
}
