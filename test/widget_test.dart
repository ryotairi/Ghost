// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// The app smoke test builds [GhostApp] inside the providers `main()` sets up
// and verifies the adaptive NavigationDrawer, the settings destinations moved
// into it, and the shared floating VPN panel. Profiles management remains a
// pushed route from the Dashboard.
//
// The real app reads SharedPreferences asynchronously before `runApp`; the
// test uses `setMockInitialValues` so no platform channel is touched. Every
// page in the shell watches one of the ChangeNotifiers below, so the whole
// provider stack from `main()` is required here.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_links.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/update_checker.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/main.dart';
import 'package:ghost_proxy/pages/dashboard_page.dart';
import 'package:ghost_proxy/pages/desktop_content.dart';
import 'package:ghost_proxy/pages/settings_page.dart';
import 'package:ghost_proxy/pages/settings_section.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Builds the same provider stack `main()` wires around [GhostApp].
List<SingleChildWidget> buildProviders(SharedPreferences preferences) {
  final ProfilesController profilesController = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  final SettingsController settingsController = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  final LogsController logsController = LogsController();
  return <SingleChildWidget>[
    ChangeNotifierProvider<ThemeController>(
      create: (_) => ThemeController(preferences: preferences),
    ),
    ChangeNotifierProvider<ProfilesController>.value(value: profilesController),
    ChangeNotifierProvider<SettingsController>.value(value: settingsController),
    ChangeNotifierProvider<LogsController>.value(value: logsController),
    ChangeNotifierProvider<ConnectionController>(
      create: (_) => ConnectionController(
        profiles: profilesController,
        settings: settingsController,
        logs: logsController,
      ),
    ),
  ];
}

/// A no-network update checker: the shell must never reach the real Forgejo
/// API during tests.
AppUpdateChecker buildNoUpdateChecker() {
  return AppUpdateChecker(
    resolveVersion: () async => '1.0.0',
    loadRelease: ({LocalInbound? proxy}) async => null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('app shell renders the dashboard', (WidgetTester tester) async {
    // A wide window pins the permanent drawer regardless of host OS.
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final SharedPreferences preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      MultiProvider(
        providers: buildProviders(preferences),
        child: GhostApp(updateChecker: buildNoUpdateChecker()),
      ),
    );
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.byType(NavigationDrawer), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(ConnectionPanel), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('open-navigation-drawer')),
      findsNothing,
    );
    expect(find.text('Ghost'), findsNWidgets(2));
    expect(find.text('Dashboard'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Device identity'), findsOneWidget);
    expect(find.text('Routes'), findsOneWidget);
    expect(find.text('Connections'), findsOneWidget);
    expect(find.text('Logs'), findsOneWidget);
    final NavigationDrawer drawer = tester.widget<NavigationDrawer>(
      find.byType(NavigationDrawer),
    );
    expect(
      drawer.children.whereType<NavigationDrawerDestination>(),
      hasLength(7),
    );
  });

  testWidgets('narrow desktop windows use the modal drawer', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(<String, Object>{
      telegramPromptStorageKey: true,
    });
    final SharedPreferences preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      MultiProvider(
        providers: buildProviders(preferences),
        child: GhostApp(updateChecker: buildNoUpdateChecker()),
      ),
    );
    await tester.pump(const Duration(seconds: 3));

    // Desktop no longer forces a permanent sidebar: 800 dp is below the
    // responsive breakpoint, so the menu button opens a modal drawer.
    expect(find.byType(NavigationDrawer), findsNothing);
    final Finder menuButton = find.byKey(
      const ValueKey<String>('open-navigation-drawer'),
    );
    expect(menuButton, findsOneWidget);
    await tester.tap(menuButton);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDrawer), findsOneWidget);
  });

  testWidgets('wide desktop shell centers Dashboard and General in a column', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues(<String, Object>{
        telegramPromptStorageKey: true,
      });
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();

      await tester.pumpWidget(
        MultiProvider(
          providers: buildProviders(preferences),
          child: GhostApp(updateChecker: buildNoUpdateChecker()),
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();

      for (final Type pageType in <Type>[DashboardPage, GeneralSettingsPage]) {
        final Finder pageFinder = find.byType(pageType, skipOffstage: false);
        final Finder contentFinder = pageType == DashboardPage
            ? find.descendant(
                of: pageFinder,
                matching: find.byType(CustomScrollView, skipOffstage: false),
                skipOffstage: false,
              )
            : find.descendant(
                of: pageFinder,
                matching: find.byType(ListView, skipOffstage: false),
                skipOffstage: false,
              );
        expect(contentFinder, findsOneWidget);
        final Rect pageRect = tester.getRect(pageFinder);
        final Rect contentRect = tester.getRect(contentFinder);
        expect(
          contentRect.width,
          moreOrLessEquals(DesktopContent.maxContentWidth, epsilon: 0.1),
          reason:
              '$pageType content must not stretch across the desktop window',
        );
        expect(
          contentRect.left - pageRect.left,
          moreOrLessEquals(pageRect.right - contentRect.right, epsilon: 0.1),
          reason:
              '$pageType content must be centered inside its full-width page',
        );
        // The AppBar background spans the ENTIRE page, not only the centered
        // content column.
        final Finder appBarFinder = find.descendant(
          of: pageFinder,
          matching: find.byType(AppBar, skipOffstage: false),
          skipOffstage: false,
        );
        expect(tester.getRect(appBarFinder).width, pageRect.width);
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('compact shell uses a modal drawer and keeps the VPN panel', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(<String, Object>{
      telegramPromptStorageKey: true,
    });
    final SharedPreferences preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      MultiProvider(
        providers: buildProviders(preferences),
        child: GhostApp(updateChecker: buildNoUpdateChecker()),
      ),
    );
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(NavigationDrawer), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('open-navigation-drawer')),
      findsOneWidget,
    );
    expect(find.byType(ConnectionPanel), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('open-navigation-drawer')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDrawer), findsOneWidget);

    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    expect(find.byType(GeneralSettingsPage), findsOneWidget);
    expect(find.byType(NavigationDrawer), findsNothing);
    expect(find.byType(ConnectionPanel), findsOneWidget);

    final BuildContext pageContext = tester.element(
      find.byType(GeneralSettingsPage),
    );
    final ColorScheme colors = Theme.of(pageContext).colorScheme;
    final Material group = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(SettingsSection).first,
            matching: find.byType(Material),
          )
          .first,
    );
    expect(group.color, colors.surfaceContainer);

    final Finder finalSetting = find.text(
      'Some changes take effect on the next connection.',
    );
    await tester.scrollUntilVisible(
      finalSetting,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(finalSetting);
    await tester.pumpAndSettle();
    final Rect panel = tester.getRect(
      find.byKey(const ValueKey<String>('vpn-connection-panel')),
    );
    expect(tester.getRect(finalSetting).bottom, lessThanOrEqualTo(panel.top));
  });

  testWidgets('compact Logs keeps the menu button and opens on edge swipe', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(<String, Object>{
      telegramPromptStorageKey: true,
    });
    final SharedPreferences preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      MultiProvider(
        providers: buildProviders(preferences),
        child: GhostApp(updateChecker: buildNoUpdateChecker()),
      ),
    );
    await tester.pump(const Duration(seconds: 3));

    final Finder menuButton = find.byKey(
      const ValueKey<String>('open-navigation-drawer'),
    );
    await tester.tap(menuButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Logs'));
    await tester.pumpAndSettle();

    // The Logs destination keeps the explicit leading button in compact mode.
    expect(menuButton, findsOneWidget);

    // A left-edge swipe opens the modal drawer from the Logs page too.
    await tester.dragFrom(const Offset(0, 400), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDrawer), findsOneWidget);
  });
}
