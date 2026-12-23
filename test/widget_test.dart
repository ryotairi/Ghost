// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// The app smoke test builds [GhostApp] inside the providers `main()` sets up
// and verifies the shell renders exactly the two retained destinations
// (Dashboard + Settings). ProfilesPage and GroupsPage live as pushed routes
// from the Dashboard now, so no shell destination carries their labels.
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
    final SharedPreferences preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      MultiProvider(
        providers: buildProviders(preferences),
        child: GhostApp(updateChecker: buildNoUpdateChecker()),
      ),
    );
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Ghost'), findsOneWidget);
    expect(find.text('Dashboard'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
    // The shell keeps exactly two destinations: Dashboard and Settings.
    // Profiles (management) and Groups (live groups/delays) are pushed
    // routes from the Dashboard, so their nav labels must be gone from the
    // shell - but the Dashboard legitimately renders localized 'Profiles'
    // (section header) and 'Groups' (tooltip) content, so nothing here
    // asserts findNothing for those strings.
    final NavigationRail rail = tester.widget<NavigationRail>(
      find.byType(NavigationRail),
    );
    expect(rail.destinations, hasLength(2));
  });

  testWidgets('wide desktop shell centers Dashboard and Settings in a column', (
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
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();

      final Rect contentArea = tester.getRect(
        find.ancestor(
          of: find.byType(SettingsPage),
          matching: find.byType(DesktopContent),
        ),
      );
      for (final Type pageType in <Type>[DashboardPage, SettingsPage]) {
        final Rect rect = tester.getRect(
          find.byType(pageType, skipOffstage: false),
        );
        expect(
          rect.width,
          moreOrLessEquals(DesktopContent.maxContentWidth, epsilon: 0.1),
          reason: '$pageType must not stretch across the desktop window',
        );
        expect(
          rect.left - contentArea.left,
          moreOrLessEquals(contentArea.right - rect.right, epsilon: 0.1),
          reason: '$pageType must be centered inside the shell content area',
        );
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
