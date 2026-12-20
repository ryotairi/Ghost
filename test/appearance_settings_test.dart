// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the appearance card in the Settings General page: the
// accent picker renders one circle swatch per AccentColor palette with
// System selected by default, tapping a swatch switches and persists the
// accent through ThemeController (ghost_proxy.accentColor), the AMOLED
// tile toggles and persists its own flag (ghost_proxy.amoled), and
// re-selecting System resolves the injected platform accent color.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/settings_page.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Builds the provider stack the settings page depends on.
MultiProvider buildHost(
  SharedPreferences preferences,
  SettingsController settings,
  ThemeController theme,
) {
  return MultiProvider(
    providers: <SingleChildWidget>[
      ChangeNotifierProvider<ThemeController>.value(value: theme),
      ChangeNotifierProvider<SettingsController>.value(value: settings),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const SettingsPage(),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late SettingsController settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await settings.load();
  });

  /// Opens the General subpage and scrolls its list until [target] is
  /// built and on screen. Returns the theme controller the page renders
  /// with, wired to a fake Android 12+ platform accent (0xFF00C853).
  Future<ThemeController> openAppearanceSection(
    WidgetTester tester,
    Finder target,
  ) async {
    final ThemeController theme = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => const Color(0xFF00C853),
    )..load();
    await tester.pumpWidget(buildHost(preferences, settings, theme));
    await tester.pumpAndSettle();
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();

    // The appearance card sits at the bottom of the long settings list and
    // the default viewport is 600 logical px tall, so drag the list down
    // until the [target] swatch/tile is actually on screen.
    await tester.scrollUntilVisible(
      target,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    return theme;
  }

  testWidgets('accent swatches render with System selected by default', (
    WidgetTester tester,
  ) async {
    await openAppearanceSection(
      tester,
      find.byKey(const ValueKey<String>('accent-swatch-system')),
    );

    // One swatch per palette, keyed by its id.
    for (final AccentColor accent in AccentColor.values) {
      expect(
        find.byKey(ValueKey<String>('accent-swatch-${accent.id}')),
        findsOneWidget,
        reason: 'missing swatch for ${accent.id}',
      );
    }

    // System is the default: the only check mark sits on the system swatch.
    expect(find.byIcon(Icons.check), findsOneWidget);
    for (final AccentColor accent in AccentColor.values) {
      final Finder swatch = find.byKey(
        ValueKey<String>('accent-swatch-${accent.id}'),
      );
      final Finder check = find.descendant(
        of: swatch,
        matching: find.byIcon(Icons.check),
      );
      expect(
        check,
        accent == AccentColor.system ? findsOneWidget : findsNothing,
        reason: 'check mark position for ${accent.id}',
      );
    }

    // Section header and description render.
    expect(find.text('Accent color'), findsOneWidget);
    expect(
      find.text('Tints buttons, highlights and switches.'),
      findsOneWidget,
    );
  });

  testWidgets('tapping a swatch switches the accent and persists it', (
    WidgetTester tester,
  ) async {
    final Finder blue = find.byKey(
      const ValueKey<String>('accent-swatch-blue'),
    );
    final ThemeController theme = await openAppearanceSection(tester, blue);

    await tester.tap(blue);
    await tester.pumpAndSettle();

    expect(theme.accent, AccentColor.blue);
    expect(preferences.getString(ThemeController.accentStorageKey), 'blue');
    // The check mark moved to the blue swatch.
    expect(
      find.descendant(of: blue, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('accent-swatch-system')),
        matching: find.byIcon(Icons.check),
      ),
      findsNothing,
    );
  });

  testWidgets('the AMOLED switch persists', (WidgetTester tester) async {
    final Finder tile = find.text('Pure black (AMOLED)');
    final ThemeController theme = await openAppearanceSection(tester, tile);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(theme.amoled, isTrue);
    expect(preferences.getBool(ThemeController.amoledStorageKey), isTrue);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(theme.amoled, isFalse);
    expect(preferences.getBool(ThemeController.amoledStorageKey), isFalse);
  });

  testWidgets('selecting System resolves the platform accent', (
    WidgetTester tester,
  ) async {
    final Finder blue = find.byKey(
      const ValueKey<String>('accent-swatch-blue'),
    );
    final Finder system = find.byKey(
      const ValueKey<String>('accent-swatch-system'),
    );
    final ThemeController theme = await openAppearanceSection(tester, blue);

    await tester.tap(blue);
    await tester.pumpAndSettle();
    await tester.tap(system);
    await tester.pumpAndSettle();

    // The injected resolver answered the platform accent and the effective
    // seed follows it.
    expect(theme.systemAccent, const Color(0xFF00C853));
    expect(theme.seedColor, const Color(0xFF00C853));
  });
}
