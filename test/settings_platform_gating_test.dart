// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Platform gating of the settings UI:
// - Android keeps the split-tunneling page and offers the TUN/proxy mode
//   selector together with the TUN stack row;
// - Linux hides the Android-only split-tunneling page, still offers the
//   mode selector and shows the CAP_NET_ADMIN hint, and switching to Proxy
//   hides the TUN-only rows and persists the choice;
// - Windows offers the same TUN/proxy choice with an administrator hint,
//   while Android-only rows stay hidden;
// - platforms without a TUN implementation (macOS/iOS) hide every
//   TUN-specific row.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/settings_page.dart';
import 'package:ghost_proxy/pages/settings_section.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

late SharedPreferences preferences;
late SettingsController settings;

/// Runs [body] with [platform] as the current target platform and always
/// restores the foundation override before the test ends (the test binding
/// asserts no debug variable was left changed).
Future<void> runForPlatform(
  TargetPlatform platform,
  Future<void> Function() body,
) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

/// Tall viewport so the whole General list (three inbound rows first) is
/// built and tappable without scrolling.
void useTallViewport(WidgetTester tester) {
  final double physicalHeight = tester.view.physicalSize.height;
  final double physicalWidth = tester.view.physicalSize.width;
  final double ratio = tester.view.devicePixelRatio;
  tester.view.physicalSize = const Size(800, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.physicalSize = Size(physicalWidth, physicalHeight);
    tester.view.devicePixelRatio = ratio;
  });
}

Widget buildHost() {
  return MultiProvider(
    providers: <SingleChildWidget>[
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController(preferences: preferences)..load(),
      ),
      ChangeNotifierProvider<ProfilesController>(
        create: (_) =>
            ProfilesController(store: ProfileStore(preferences: preferences))
              ..load(),
      ),
      ChangeNotifierProvider<SettingsController>.value(value: settings),
    ],
    child: MaterialApp(
      // Use the real app theme: the desktop list-density fix lives in
      // buildGhostTheme's ListTileThemeData.
      theme: buildGhostTheme(Brightness.dark),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const SettingsPage(),
    ),
  );
}

Future<void> openGeneral(WidgetTester tester) async {
  await tester.tap(find.text('General'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await settings.load();
  });

  testWidgets('Android: split-tunnel page and TUN/proxy selector are shown', (
    WidgetTester tester,
  ) async {
    await runForPlatform(TargetPlatform.android, () async {
      useTallViewport(tester);
      await tester.pumpWidget(buildHost());
      await tester.pumpAndSettle();

      expect(find.text('Apps'), findsOneWidget);
      // The menu uses the ExteraNext-style grouped cards with icon avatars.
      expect(find.byType(SettingsTileGroup), findsNWidgets(2));
      expect(find.byType(SettingsIconAvatar), findsWidgets);

      await openGeneral(tester);

      expect(find.text('Connection mode'), findsOneWidget);
      expect(find.text('TUN'), findsOneWidget);
      expect(find.text('Proxy'), findsOneWidget);
      expect(find.text('Tunnel'), findsOneWidget);
      expect(find.textContaining('CAP_NET_ADMIN'), findsNothing);
    });
  });

  testWidgets('Linux: Apps is hidden, mode selector and CAP hint are shown', (
    WidgetTester tester,
  ) async {
    await runForPlatform(TargetPlatform.linux, () async {
      useTallViewport(tester);
      await tester.pumpWidget(buildHost());
      await tester.pumpAndSettle();

      // The Android-only split-tunneling page is not offered.
      expect(find.text('Apps'), findsNothing);
      expect(find.text('Routes'), findsOneWidget);
      // Desktop must not use Flutter's compact list density: the circular
      // icons get real vertical space instead of touching the dividers.
      expect(
        tester.getSize(find.byType(ListTile).first).height,
        greaterThanOrEqualTo(56),
      );

      await openGeneral(tester);

      expect(find.text('Connection mode'), findsOneWidget);
      expect(find.text('Tunnel'), findsOneWidget);
      expect(find.textContaining('CAP_NET_ADMIN'), findsOneWidget);

      // Proxy mode hides the TUN-only row and persists immediately.
      await tester.tap(find.text('Proxy'));
      await tester.pumpAndSettle();
      expect(settings.settings.connectionMode, 'proxy');
      expect(find.text('Tunnel'), findsNothing);
      expect(find.text('TUN'), findsOneWidget); // the selector option stays.
      expect(
        find.text('Apps use the local proxy ports themselves'),
        findsOneWidget,
      );

      final SettingsController reloaded = SettingsController(
        store: AppSettingsStore(preferences: preferences),
      )..load();
      expect(reloaded.settings.connectionMode, 'proxy');
    });
  });

  testWidgets('Windows: TUN/proxy is available, Android-only rows are hidden', (
    WidgetTester tester,
  ) async {
    await runForPlatform(TargetPlatform.windows, () async {
      useTallViewport(tester);
      await tester.pumpWidget(buildHost());
      await tester.pumpAndSettle();

      expect(find.text('Apps'), findsNothing);

      await openGeneral(tester);

      expect(find.text('Local proxy inbound'), findsOneWidget);
      expect(find.text('Connection mode'), findsOneWidget);
      expect(find.text('Tunnel'), findsOneWidget);
      expect(find.textContaining('administrator'), findsOneWidget);
      // DNS and the shared switches stay available too.
      expect(find.text('DNS'), findsOneWidget);
      expect(find.text('Sniffer'), findsOneWidget);
    });
  });
}
