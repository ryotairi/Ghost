// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// The QR-scan button belongs to the Android camera scanner: on desktop it
// must not be offered at all (before, it just showed an "unsupported"
// snackbar). Add/update actions stay available everywhere.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/profiles_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpProfiles(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>(
            create: (_) => ProfilesController(
              store: ProfileStore(preferences: preferences),
            )..load(),
          ),
          ChangeNotifierProvider<SettingsController>(
            create: (_) => SettingsController(
              store: AppSettingsStore(preferences: preferences),
            )..load(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ProfilesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Android shows the QR scan button', (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpProfiles(tester);
      expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
      expect(find.byIcon(Icons.sync), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Linux hides the QR scan button', (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pumpProfiles(tester);
      expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
      // The other profile actions stay available.
      expect(find.byIcon(Icons.sync), findsOneWidget);
      expect(find.byIcon(Icons.add), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
