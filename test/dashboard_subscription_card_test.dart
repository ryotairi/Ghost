// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the Dashboard's active-subscription card: the card shows
// the ACTIVE subscription profile's traffic progress bar (value = the
// clamped used fraction), the localized traffic line and exact percentage,
// the expiry countdown, the provider's profile title (when it differs from
// the user's name) and announce text, and portal/support shortcuts that hand
// the exact URLs to the injected UrlOpener; heavy usage (>= 90%) turns the
// bar red; an announce-only subscription still renders the card; with no
// subscription metadata (or no active profile at all) no card is rendered at
// all (and the profiles section keeps its previous behavior).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/subscription_info.dart';
import 'package:ghost_proxy/backend/url_opener.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/dashboard_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Test double recording every URL handed to the opener; always resolves
/// true so the failure snackbar path stays out of these tests.
class _RecordingUrlOpener {
  final List<String> opened = <String>[];

  UrlOpener get fn => (String url) async {
    opened.add(url);
    return true;
  };
}

/// Standalone (non-subscription-shaped) config for the seeded profiles; the
/// card reads only the stored [SubscriptionInfo], not the config shape.
const String _plainConfig = '{"route":{"final":"proxy"}}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late ProfileStore store;
  late ProfilesController profiles;
  late SettingsController settings;
  late LogsController logs;
  late ConnectionController connection;
  late _RecordingUrlOpener opener;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    store = ProfileStore(preferences: preferences);
    profiles = ProfilesController(store: store);
    await profiles.load();
    settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await settings.load();
    logs = LogsController();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
    opener = _RecordingUrlOpener();
  });

  /// The seeded subscription profile: 5 GB up + 15 GB down of a 100 GB
  /// quota (20% used), 13 days left, portal and support pages, plus the
  /// provider's own title and announcement.
  Profile subscriptionProfile() {
    return Profile(
      id: 'sub-1',
      name: 'NetSub',
      remoteUrl: 'https://example.com/sub.json',
      rawConfig: _plainConfig,
      updatedAt: DateTime(2026, 1, 1),
      subscription: SubscriptionInfo(
        upload: 5 * 1024 * 1024 * 1024,
        download: 15 * 1024 * 1024 * 1024,
        total: 100 * 1024 * 1024 * 1024,
        expire: DateTime.now().add(const Duration(days: 13)),
        portalUrl: 'https://portal.example.com/user',
        supportUrl: 'https://support.example.com/contact',
        title: 'Example VPN',
        announce: 'Happ the best!',
      ),
    );
  }

  /// Seeds [profile] (alone) and activates it through the REAL store path,
  /// rewiring the connection controller to the reloaded profiles one (the
  /// listener lives on the original instance).
  Future<void> seedActiveProfile(Profile profile) async {
    await store.saveProfiles(<Profile>[profile]);
    await store.saveActiveProfileId(profile.id);
    profiles = ProfilesController(store: store);
    await profiles.load();
    connection.dispose();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
  }

  /// Pumps the real [DashboardPage] with the full provider stack and the
  /// en localizations, with the injected [urlOpener].
  Future<void> pumpDashboard(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>.value(value: connection),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: DashboardPage(urlOpener: opener.fn),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Subscription details are visible at the top of the Dashboard, above
    // Profiles, independently of the connection panel's Statistics toggle.
  }

  testWidgets(
    'active subscription card shows progress, expiry and both shortcuts',
    (WidgetTester tester) async {
      await seedActiveProfile(subscriptionProfile());
      await pumpDashboard(tester);

      // The card is the only progress bar on this screen.
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      final LinearProgressIndicator indicator = tester
          .widget<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          );
      // 20 GB of a 100 GB quota.
      expect(indicator.value, 0.2);

      expect(
        tester.getRect(find.text('Example VPN')).top,
        lessThan(tester.getRect(find.text('Statistics')).top),
        reason: 'subscription details must stay above statistics and servers',
      );

      // Header: the profile's name plus the right-aligned tag.
      expect(find.text('NetSub'), findsWidgets);
      expect(find.text('Subscription'), findsNothing);

      // The provider's title and announcement ride under the header (the
      // name differs, so the title is shown as a caption).
      expect(find.text('Example VPN'), findsOneWidget);
      expect(find.text('Happ the best!'), findsOneWidget);

      // The REAL formatter's output (matches the profiles page's tile
      // line; formatBytes renders >= 100 without a fraction digit).
      expect(find.text('20.0 GB of 100 GB'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(find.text('13 days left'), findsOneWidget);
      expect(find.byIcon(Icons.schedule), findsOneWidget);

      // Both shortcuts render and hand the EXACT URLs to the opener.
      expect(find.text('Web portal'), findsOneWidget);
      expect(find.text('Support'), findsOneWidget);
      await tester.ensureVisible(find.text('Web portal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Web portal'));
      await tester.pumpAndSettle();
      expect(opener.opened, <String>['https://portal.example.com/user']);
      await tester.ensureVisible(find.text('Support'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      expect(opener.opened, <String>[
        'https://portal.example.com/user',
        'https://support.example.com/contact',
      ]);
      // Successful hand-offs: no failure snackbar.
      expect(find.text('Could not open the link'), findsNothing);
    },
  );

  testWidgets('heavy usage (>= 90%) turns the progress bar red', (
    WidgetTester tester,
  ) async {
    await seedActiveProfile(
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _plainConfig,
        updatedAt: DateTime(2026, 1, 1),
        subscription: SubscriptionInfo(
          upload: 95 * 1024 * 1024 * 1024,
          total: 100 * 1024 * 1024 * 1024,
        ),
      ),
    );
    await pumpDashboard(tester);

    final LinearProgressIndicator indicator = tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(indicator.value, 0.95);
    final BuildContext context = tester.element(
      find.byType(LinearProgressIndicator),
    );
    expect(indicator.color, Theme.of(context).colorScheme.error);
  });

  testWidgets('an announce-only subscription still renders the card', (
    WidgetTester tester,
  ) async {
    await seedActiveProfile(
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _plainConfig,
        updatedAt: DateTime(2026, 1, 1),
        subscription: SubscriptionInfo(announce: 'Maintenance tonight'),
      ),
    );
    await pumpDashboard(tester);

    expect(find.text('Subscription'), findsNothing);
    expect(find.text('Maintenance tonight'), findsOneWidget);
    // No counters: no bar, no traffic line.
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('a provider title alone does not render the card', (
    WidgetTester tester,
  ) async {
    await seedActiveProfile(
      Profile(
        id: 'sub-1',
        name: 'Example VPN',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _plainConfig,
        updatedAt: DateTime(2026, 1, 1),
        subscription: const SubscriptionInfo(title: 'Example VPN'),
      ),
    );
    await pumpDashboard(tester);

    expect(find.text('Subscription'), findsNothing);
    expect(find.text('Example VPN'), findsNothing);
  });

  testWidgets('no subscription metadata (or no active profile): no card', (
    WidgetTester tester,
  ) async {
    // A remote profile WITHOUT any metadata: the card renders nothing.
    await seedActiveProfile(
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _plainConfig,
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    await pumpDashboard(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Subscription'), findsNothing);
    expect(find.text('Web portal'), findsNothing);
    expect(find.text('Support'), findsNothing);

    // No ACTIVE profile at all (subscription metadata exists but nothing
    // points at it): still no card.
    await store.saveActiveProfileId(null);
    profiles = ProfilesController(store: store);
    await profiles.load();
    connection.dispose();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
    await pumpDashboard(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Subscription'), findsNothing);
  });
}
