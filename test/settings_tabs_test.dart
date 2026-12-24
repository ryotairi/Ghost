// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the settings menu and its subpages: the menu lists six
// destination entries plus the manual update row, and pushes each entry as a
// full-screen page, the split-tunneling mode +
// package list persist through SettingsController (mode toggle; manual
// package entry through the picker's "Enter package ID manually" path, which
// is the only source of apps off Android - listInstalledApps resolves to []
// on the test host), the routing rule editor adds rules plus the row
// controls switch, reorder and delete, the Export/Import buttons of the
// Routes tab are present (never invoked: the native file-picker channels
// are unbound in widget tests), and a proxy rule can select the per-rule
// WARP off mode and persist it through the store, while the WARP card
// generates a config, enables the exit and persists the MASQUE mode choices
// through a real store reload. The device identity page is reached from the
// menu and its HWID tile is asserted. The clipboard paths (Export/Import) of
// the Apps tab are not covered here: the platform clipboard channel is
// unbound in widget tests.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/settings_page.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Builds the provider stack the settings page depends on. The device
/// identity controller shares the same mock SharedPreferences, so the
/// identity subpage's persisted mutations round-trip through the harness.
/// [deviceIdentity] can be injected preloaded (e.g. to assert the exact
/// drawn HWID in the tile); a default controller over the same prefs is
/// used otherwise.
MultiProvider buildHost(
  SharedPreferences preferences,
  SettingsController controller, {
  DeviceIdentityController? deviceIdentity,
}) {
  return MultiProvider(
    providers: <SingleChildWidget>[
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController(preferences: preferences)..load(),
      ),
      // Mirrors lib/main.dart: the routing rule editor reads ProfilesController
      // for the "insert above the profile's own rules" hint, so the harness
      // provides one built on the same mock SharedPreferences.
      ChangeNotifierProvider<ProfilesController>(
        create: (_) =>
            ProfilesController(store: ProfileStore(preferences: preferences))
              ..load(),
      ),
      ChangeNotifierProvider<SettingsController>.value(value: controller),
      ChangeNotifierProvider<DeviceIdentityController>.value(
        value:
            deviceIdentity ??
                  DeviceIdentityController(
                    store: DeviceIdentityStore(preferences: preferences),
                    deviceInfoResolver: () async => null,
                    appVersionResolver: () async => null,
                  )
              ..load(),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const SettingsPage(),
    ),
  );
}

/// A [TextField] inside the rule editor [AlertDialog] indexed by field
/// position: [0] name, [1] domains, [2] IP CIDRs, [3] ports, [4] packages.
Finder ruleField(int index) => find
    .descendant(of: find.byType(AlertDialog), matching: find.byType(TextField))
    .at(index);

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

  testWidgets('menu lists six entries; subpages render their content', (
    WidgetTester tester,
  ) async {
    // Tall viewport: most of the General list fits, but the About section
    // still needs scrolling (see below). The device identity controller is
    // preloaded so the exact drawn HWID is assertable in its tile.
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });

    final DeviceIdentityController deviceIdentity = DeviceIdentityController(
      store: DeviceIdentityStore(preferences: preferences),
      deviceInfoResolver: () async => null,
      appVersionResolver: () async => null,
    );
    await deviceIdentity.load();
    expect(deviceIdentity.identity.hwid, matches(RegExp(r'^[0-9a-f]{32}$')));

    await tester.pumpWidget(
      buildHost(preferences, settings, deviceIdentity: deviceIdentity),
    );
    await tester.pumpAndSettle();

    // The menu: one chevron row per settings destination.
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Device identity'), findsOneWidget);
    expect(find.text('Apps'), findsOneWidget);
    expect(find.text('Routes'), findsOneWidget);
    expect(find.text('Connections'), findsOneWidget);
    expect(find.text('Logs'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(8));
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(6));

    // General subpage contains settings only; About moved to the root menu.
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    expect(find.text('Local proxy inbound'), findsOneWidget);
    expect(find.text('Connection mode'), findsOneWidget);
    expect(find.text('Tunnel'), findsOneWidget);
    expect(find.text('DNS'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('About'), findsNothing);

    // Back to the menu.
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Device identity subpage: the HWID tile renders the generated id.
    await tester.tap(find.text('Device identity'));
    await tester.pumpAndSettle();
    expect(find.text('Hardware ID'), findsOneWidget);
    expect(find.text('HWID'), findsOneWidget);
    expect(find.text(deviceIdentity.identity.hwid), findsOneWidget);
    expect(find.byIcon(Icons.copy), findsOneWidget);
    expect(find.text('Reset'), findsOneWidget);

    // Back to the menu.
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Apps subpage: the split tunneling card; app selection is hidden while
    // filtering is disabled.
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    expect(find.text('Split tunneling'), findsOneWidget);
    expect(find.textContaining('the desktop build ignores it'), findsNothing);
    expect(find.text('All apps use the proxy.'), findsOneWidget);
    expect(find.text('Add apps'), findsNothing);

    // Back to the menu.
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Routes subpage: the priority hint and the add button.
    await tester.tap(find.text('Routes'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        "Rules are inserted above the profile's own rules; "
        'reconnect to apply.',
      ),
      findsOneWidget,
    );
    expect(find.text('Add rule'), findsOneWidget);
  });

  testWidgets('General: custom server check URL persists', (
    WidgetTester tester,
  ) async {
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });

    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();

    final Finder field = find.byKey(
      const ValueKey<String>('settings-delay-test-url'),
    );
    expect(field, findsOneWidget);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'https://example.com/check');
    await tester.pumpAndSettle();

    expect(settings.settings.delayTestUrl, 'https://example.com/check');
    expect(
      settings.settings.effectiveDelayTestUrl,
      'https://example.com/check',
    );

    // The persisted blob round-trips through the real store path.
    final SettingsController reloaded = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await reloaded.load();
    expect(reloaded.settings.delayTestUrl, 'https://example.com/check');
    expect(
      reloaded.settings.effectiveDelayTestUrl,
      'https://example.com/check',
    );

    // An empty field is allowed and falls back to the built-in target.
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(settings.settings.delayTestUrl, isEmpty);
    expect(
      settings.settings.effectiveDelayTestUrl,
      AppSettings.defaultDelayTestUrl,
    );
  });

  testWidgets('Apps subpage: the mode toggle persists immediately', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    expect(settings.settings.splitTunnelMode, 'proxy');
    expect(find.text('Selected apps use the proxy.'), findsOneWidget);

    // The persisted blob round-trips through the real store path.
    final SettingsController reloaded = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    )..load();
    expect(reloaded.settings.splitTunnelMode, 'proxy');
    expect(reloaded.settings.splitTunnelPackages, isEmpty);
  });

  testWidgets('Apps subpage: manual package entry persists', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();

    // No apps exist off Android: the picker resolves [] and hints at the
    // manual entry path.
    await tester.tap(find.text('Add apps'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'No installed apps found - enter a package ID manually '
        'below',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Enter package ID manually'));
    await tester.pumpAndSettle();
    expect(find.text('Add package ID'), findsOneWidget);

    // Invalid ids are rejected inline; the dialog stays open.
    // The manual field is the last TextField of the topmost dialog.
    await tester.enterText(find.byType(TextField).last, 'not a package');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a package id like com.example.app'),
      findsOneWidget,
    );
    expect(find.text('Add package ID'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'com.test.app');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    // The id shows up as a checked row in the picker.
    expect(find.text('com.test.app'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(settings.settings.splitTunnelPackages, <String>['com.test.app']);
    // The tab lists the selected package row.
    expect(find.text('com.test.app'), findsOneWidget);

    final SettingsController reloaded = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    )..load();
    expect(reloaded.settings.splitTunnelPackages, <String>['com.test.app']);
  });

  testWidgets('Routes subpage: add rule through the editor persists it', (
    WidgetTester tester,
  ) async {
    // Tall viewport: the WARP card sits above the rule list, so the rule
    // controls need the extra room to be built and tappable without
    // scrolling.
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });
    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Routes'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add rule'));
    await tester.pumpAndSettle();
    // The button stays under the opened dialog.
    expect(find.text('Add rule'), findsNWidgets(2));

    await tester.enterText(ruleField(0), 'Ads');
    await tester.enterText(ruleField(1), 'doubleclick.net');
    // Action segmented button: switch the default proxy to direct.
    await tester.tap(find.text('Bypass'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(settings.settings.routingRules, <RoutingRule>[
      const RoutingRule(
        enabled: true,
        name: 'Ads',
        action: 'direct',
        domains: <String>['doubleclick.net'],
      ),
    ]);
    // The rule card renders with the matcher summary and the action chip.
    expect(find.text('Ads'), findsOneWidget);
    expect(find.text('domains: doubleclick.net'), findsOneWidget);
    expect(find.text('direct'), findsOneWidget);

    final SettingsController reloaded = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    )..load();
    expect(reloaded.settings.routingRules, <RoutingRule>[
      const RoutingRule(
        enabled: true,
        name: 'Ads',
        action: 'direct',
        domains: <String>['doubleclick.net'],
      ),
    ]);
  });

  testWidgets('Routes subpage: Export and Import buttons are present', (
    WidgetTester tester,
  ) async {
    // Tall viewport: the WARP card sits above the rule list, so the action
    // row needs the extra room to be built (a ListView builds lazily off
    // screen) and tappable without scrolling.
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });
    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Routes'));
    await tester.pumpAndSettle();

    // The row of rule-list actions: Add rule, Export, Import. The picker
    // buttons are only ASSERTED here - the native file-picker channels are
    // unbound in widget tests and must not be invoked.
    expect(find.text('Add rule'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(find.text('Import'), findsOneWidget);
    expect(find.byIcon(Icons.file_upload_outlined), findsOneWidget);
    expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
  });

  testWidgets(
    'Routes subpage: a proxy rule selects the WARP off mode and persists it',
    (WidgetTester tester) async {
      // Tall viewport: the WARP card sits above the rule list, so the rule
      // controls need the extra room to be built and tappable without
      // scrolling.
      final double physicalHeight = tester.view.physicalSize.height;
      final double physicalWidth = tester.view.physicalSize.width;
      final double ratio = tester.view.devicePixelRatio;
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.physicalSize = Size(physicalWidth, physicalHeight);
        tester.view.devicePixelRatio = ratio;
      });
      await tester.pumpWidget(buildHost(preferences, settings));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Routes'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add rule'));
      await tester.pumpAndSettle();

      // The action stays 'proxy' (default), so the per-rule WARP dropdown
      // is shown directly after the profile picker.
      final Finder warpField = find.widgetWithText(
        DropdownButtonFormField<String>,
        'When WARP is enabled',
      );
      expect(warpField, findsOneWidget);

      await tester.enterText(ruleField(0), 'Warp off');
      await tester.enterText(ruleField(1), 'example.net');

      await tester.tap(warpField);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Off').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      const RoutingRule saved = RoutingRule(
        enabled: true,
        name: 'Warp off',
        action: 'proxy',
        domains: <String>['example.net'],
        warpMode: 'off',
      );
      expect(settings.settings.routingRules, <RoutingRule>[saved]);

      // The persisted blob round-trips through the real store reload.
      final SettingsController reloaded = SettingsController(
        store: AppSettingsStore(preferences: preferences),
      )..load();
      expect(reloaded.settings.routingRules, <RoutingRule>[saved]);
    },
  );

  testWidgets('Routes subpage: switch, reorder and delete persist per action', (
    WidgetTester tester,
  ) async {
    // Tall viewport: the WARP card sits above the rule list, so the rule
    // controls need the extra room to be built and tappable without
    // scrolling.
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });
    // Seed two rules directly.
    await settings.update(
      settings.settings.copyWith(
        routingRules: <RoutingRule>[
          const RoutingRule(name: 'Ads', domains: <String>['ads.example']),
          const RoutingRule(name: 'Lan', ipCidrs: <String>['192.168.0.0/16']),
        ],
      ),
    );
    await tester.pumpWidget(buildHost(preferences, settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Routes'));
    await tester.pumpAndSettle();
    expect(find.text('Ads'), findsOneWidget);
    expect(find.text('domains: ads.example'), findsOneWidget);
    expect(find.text('Lan'), findsOneWidget);
    expect(find.text('ip: 192.168.0.0/16'), findsOneWidget);
    expect(find.text('match all'), findsNothing);

    // Toggle the Ads rule off (the switch is its card's only Switch).
    final Finder adsCard = find
        .ancestor(of: find.text('Ads'), matching: find.byType(Card))
        .first;
    expect(
      tester
          .widget<Switch>(
            find.descendant(of: adsCard, matching: find.byType(Switch)),
          )
          .value,
      isTrue,
    );
    await tester.tap(
      find.descendant(of: adsCard, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    expect(settings.settings.routingRules[0].enabled, isFalse);
    expect(settings.settings.routingRules[1].enabled, isTrue);

    // Move Ads down: the Lan rule becomes first (highest priority).
    await tester.tap(
      find.descendant(
        of: find
            .ancestor(of: find.text('Ads'), matching: find.byType(Card))
            .first,
        matching: find.byTooltip('Move down'),
      ),
    );
    await tester.pumpAndSettle();
    expect(settings.settings.routingRules[0].name, 'Lan');
    expect(settings.settings.routingRules[1].name, 'Ads');
    expect(settings.settings.routingRules[1].enabled, isFalse);

    // Delete Lan.
    await tester.tap(
      find.descendant(
        of: find
            .ancestor(of: find.text('Lan'), matching: find.byType(Card))
            .first,
        matching: find.byTooltip('Delete rule'),
      ),
    );
    await tester.pumpAndSettle();
    expect(settings.settings.routingRules, <RoutingRule>[
      const RoutingRule(
        enabled: false,
        name: 'Ads',
        domains: <String>['ads.example'],
      ),
    ]);
    expect(find.text('Lan'), findsNothing);
  });

  testWidgets(
    'Routes subpage: WARP generate, enable and MASQUE choices persist',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildHost(preferences, settings));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Routes'));
      await tester.pumpAndSettle();

      // The WARP card: title, unconfigured helper and the generate button.
      expect(find.text('WARP'), findsOneWidget);
      expect(find.text('Generate'), findsOneWidget);
      expect(find.text('Reset'), findsNothing);

      // Generate: configured + generation 1, enabled untouched (off), and
      // the switch stays disabled until then (no implicit enable).
      await tester.tap(find.text('Generate'));
      await tester.pumpAndSettle();
      expect(settings.settings.warp.configured, isTrue);
      expect(settings.settings.warp.generation, 1);
      expect(settings.settings.warp.enabled, isFalse);
      expect(find.text('Reset'), findsOneWidget);
      expect(
        find.textContaining('Cloudflare credentials are generated and cached'),
        findsOneWidget,
      );

      // Enable WARP now that a config exists.
      await tester.tap(find.text('Enable WARP'));
      await tester.pumpAndSettle();
      expect(settings.settings.warp.enabled, isTrue);

      // Select MASQUE: the transport dropdown shows up only for MASQUE.
      // The dropdowns are addressed by the field widget (the label alone
      // is not hit-testable).
      final Finder modeField = find.widgetWithText(
        DropdownButtonFormField<String>,
        'WARP mode',
      );
      await tester.tap(modeField);
      await tester.pumpAndSettle();
      await tester.tap(find.text('MASQUE').last);
      await tester.pumpAndSettle();
      expect(settings.settings.warp.mode, 'masque');
      expect(find.text('MASQUE transport'), findsOneWidget);

      // Pick HTTP/2 as the MASQUE transport.
      await tester.tap(
        find.widgetWithText(
          DropdownButtonFormField<String>,
          'MASQUE transport',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('HTTP/2 (TCP)').last);
      await tester.pumpAndSettle();
      expect(settings.settings.warp.masqueHttpMode, 'h2');

      // Everything survived a real store round-trip.
      final SettingsController reloaded = SettingsController(
        store: AppSettingsStore(preferences: preferences),
      )..load();
      expect(reloaded.settings.warp.configured, isTrue);
      expect(reloaded.settings.warp.generation, 1);
      expect(reloaded.settings.warp.enabled, isTrue);
      expect(reloaded.settings.warp.mode, 'masque');
      expect(reloaded.settings.warp.masqueHttpMode, 'h2');
    },
  );
}
