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
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/update_checker.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/main.dart';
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
}
