// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the subscription metadata UI on the Profiles page (lib/
// pages/profiles_page.dart).
//
// Coverage: a profile with a populated SubscriptionInfo shows the traffic
// line ("2.0 GB of 1.0 TB"), the expiry countdown ("13 days left") and the
// provider's announce text under its tile; the popup menu gains "Web portal"
// and "Support" entries (before the activate entry) for a profile with
// portal/support URLs, and tapping them hands the exact URLs to the injected
// UrlOpener; and the profile editor shows the "Send HWID on update" switch
// for a remote profile, toggling it off and saving persists sendHwid == false
// through the real ProfileStore (checked via a fresh store instance).
//
// No network happens: the fetch paths are not reached (only the menu's
// portal/support openers and the editor save are exercised).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/subscription_info.dart';
import 'package:ghost_proxy/backend/url_opener.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/profiles_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Test double recording every URL handed to the opener; always resolves
/// true so the failure snackbar is not shown.
class _RecordingUrlOpener {
  final List<String> opened = <String>[];

  UrlOpener get fn => (String url) async {
    opened.add(url);
    return true;
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late ProfileStore store;
  late ProfilesController profiles;
  late SettingsController settings;
  late LogsController logs;
  late ConnectionController connection;
  late DeviceIdentityController deviceIdentity;
  late _RecordingUrlOpener opener;

  /// Seeds one subscription profile with a populated SubscriptionInfo
  /// (traffic counters, quota expires +13 days, portal/support URLs and the
  /// provider's announce text).
  Future<void> seedSubscriptionProfile() async {
    final DateTime expire = DateTime.now().add(const Duration(days: 13));
    final Profile profile = Profile(
      id: 'sub-1',
      name: 'NetSub',
      remoteUrl: 'https://example.com/sub.json',
      rawConfig: '{"route":{"final":"proxy"}}',
      updatedAt: DateTime(2026, 1, 1),
      subscription: SubscriptionInfo(
        upload: 500 * 1024 * 1024,
        download: 1500 * 1024 * 1024,
        total: 1024 * 1024 * 1024 * 1024,
        expire: expire,
        portalUrl: 'https://portal.example.com/user',
        supportUrl: 'https://support.example.com/contact',
        title: 'Example VPN',
        announce: 'Happ the best!',
      ),
    );
    await store.saveProfiles(<Profile>[profile]);
    profiles = ProfilesController(store: store);
    await profiles.load();
    // ConnectionController listens on the ProfilesController instance; keep
    // it wired to the freshly reloaded one.
    connection.dispose();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
  }

  /// Pumps the real [ProfilesPage] with the full provider stack and the en
  /// localizations.
  Future<void> pumpProfilesPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>.value(value: connection),
          ChangeNotifierProvider<DeviceIdentityController>.value(
            value: deviceIdentity,
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProfilesPage(urlOpener: opener.fn),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    store = ProfileStore(preferences: preferences);
    profiles = ProfilesController(store: store);
    await profiles.load();
    settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    logs = LogsController();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
    deviceIdentity = DeviceIdentityController(
      store: DeviceIdentityStore(preferences: preferences),
      deviceInfoResolver: () async => null,
      appVersionResolver: () async => null,
    );
    await deviceIdentity.load();
    opener = _RecordingUrlOpener();
  });

  testWidgets('the traffic and expiry lines render for a subscription', (
    WidgetTester tester,
  ) async {
    await seedSubscriptionProfile();
    await pumpProfilesPage(tester);

    // used = 500 MB + 1500 MB = 2.0 GB; total = 1.0 TB.
    expect(find.text('2.0 GB of 1.0 TB'), findsOneWidget);
    // Quota set to expire in 13 days.
    expect(find.text('13 days left'), findsOneWidget);
    // The provider's announcement rides the subtitle as its own line.
    expect(find.text('Happ the best!'), findsOneWidget);

    // A profile without metadata carries no such lines; the plain
    // subscription counters use the standalone "used" message.
    final Profile plain = Profile(
      id: 'plain-1',
      name: 'Local config',
      rawConfig: '{"route":{"final":"proxy"}}',
      updatedAt: DateTime(2026, 1, 2),
      subscription: const SubscriptionInfo(download: 3000),
    );
    await store.saveProfiles(<Profile>[plain]);
    profiles = ProfilesController(store: store);
    await profiles.load();
    connection.dispose();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
    await pumpProfilesPage(tester);

    // 3000 bytes alone: no total -> "X used", no known expiry either.
    expect(find.text('2.9 kB used'), findsOneWidget);
    expect(find.text('13 days left'), findsNothing);
  });

  testWidgets('the menu shows portal/support and opens both URLs', (
    WidgetTester tester,
  ) async {
    await seedSubscriptionProfile();
    await pumpProfilesPage(tester);

    // Open the trailing popup menu.
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();

    // Portal and support sit before the activate/update/edit/delete items.
    expect(find.text('Web portal'), findsOneWidget);
    expect(find.text('Support'), findsOneWidget);
    expect(find.text('Set active'), findsOneWidget);

    await tester.tap(find.text('Web portal'));
    await tester.pumpAndSettle();
    expect(opener.opened, <String>['https://portal.example.com/user']);
    // No failure snackbar on a successful hand-off.
    expect(find.text('Could not open the link'), findsNothing);

    // Re-open the menu for the support entry.
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Support'));
    await tester.pumpAndSettle();
    expect(opener.opened, <String>[
      'https://portal.example.com/user',
      'https://support.example.com/contact',
    ]);
  });

  testWidgets('toggling "Send HWID on update" off in the editor persists it', (
    WidgetTester tester,
  ) async {
    await seedSubscriptionProfile();
    await pumpProfilesPage(tester);

    // The stored profile still has the default sendHwid == true.
    expect(store.getProfile('sub-1')!.sendHwid, isTrue);

    // Open the editor through the tile menu.
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit profile'), findsOneWidget);

    // The switch is shown for a remote profile and starts ON.
    final Finder switchTile = find.widgetWithText(
      SwitchListTile,
      'Send HWID on update',
    );
    expect(switchTile, findsOneWidget);
    SwitchListTile tile = tester.widget<SwitchListTile>(switchTile);
    expect(tile.value, isTrue);

    // Toggle it off, save, and let the editor pop.
    await tester.tap(find.text('Send HWID on update'));
    await tester.pumpAndSettle();
    tile = tester.widget<SwitchListTile>(switchTile);
    expect(tile.value, isFalse);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // The editor popped and the profile persisted sendHwid == false.
    expect(find.text('Edit profile'), findsNothing);
    final Profile persisted = ProfileStore(preferences: preferences)
        .getProfile('sub-1')!;
    expect(persisted.sendHwid, isFalse);
    // The rest of the profile round-tripped untouched.
    expect(persisted.name, 'NetSub');
    expect(persisted.remoteUrl, 'https://example.com/sub.json');
  });

  testWidgets(
    'an individual update first asks direct/whitelist and explains via help',
    (WidgetTester tester) async {
      await seedSubscriptionProfile();
      await pumpProfilesPage(tester);

      // Open the tile's Update menu entry: the shared flow asks HOW to
      // update before any fetch or mutation.
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update subscription'));
      await tester.pumpAndSettle();

      // The choice dialog shows exactly the two options.
      expect(find.text('How to update?'), findsOneWidget);
      expect(find.text('Direct'), findsOneWidget);
      expect(
        find.text('Whitelist mode'),
        findsNothing,
      ); // flag-prefixed otherwise
      expect(find.textContaining('Whitelist mode'), findsOneWidget);

      // The help IconButton beside the whitelist option opens a SECOND
      // short dialog without losing the choice dialog underneath.
      await tester.tap(
        find.byKey(
          const ValueKey<String>('subscription-update-whitelist-help'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Whitelist mode'), findsOneWidget); // help dialog title
      expect(
        find.textContaining('Traffic goes through Yandex Translate'),
        findsOneWidget,
      );
      expect(find.text('How to update?'), findsOneWidget); // still underneath

      // "Got it" closes only the help dialog.
      await tester.tap(find.text('Got it'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Traffic goes through Yandex Translate'),
        findsNothing,
      );
      expect(find.text('How to update?'), findsOneWidget);

      // Cancel does no fetch and no mutation: no "updating" snackbar, and
      // the stored profile is unchanged.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('How to update?'), findsNothing);
      final Profile unchanged = ProfileStore(preferences: preferences)
          .getProfile('sub-1')!;
      expect(unchanged.rawConfig, '{"route":{"final":"proxy"}}');
      expect(unchanged.subscription.total, 1024 * 1024 * 1024 * 1024);
      expect(find.textContaining('Updating'), findsNothing);

      // Flush the snackbar timer pool so no pending timers remain.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    },
  );
}
