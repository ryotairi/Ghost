// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the unified compact Dashboard (lib/pages/
// dashboard_page.dart).
//
// Coverage: the Dashboard embeds the offline server picker
// (ServerSelectionView, embedded: true) below its profiles section header -
// the one subscription card and the single 'Ungrouped' card both start
// COLLAPSED, exactly as on the Groups page; the statistics are hidden
// behind a Statistics toggle and the panel only appears (with rates,
// totals, uptime, connections) after tapping it; picking a server while
// disconnected routes through _DashboardPageState's callback and persists
// through the real ProfileStore (selection + active profile); the 'Manage
// profiles edit button opens the existing ProfilesPage; the app-bar add
// action opens the existing add-profile dialog (no submission, no network).
//
// Connected per-server ping checks are covered with TEST DOUBLES (no engine
// start, no real HTTP): a [ClashApiClient] subclass records getProxyDelay
// calls (tag, generate_204 url, timeout) and returns controllable
// DelayResults or throws for failure coverage, and a [ConnectionController]
// subclass exposes that fake client through its `client` getter. The
// connected harness verifies the ACTIVE profile's expanded rows carry the
// keyed network_check buttons, badge progress + result rendering, the
// Timeout badge on failures, and that inactive profiles' rows keep no ping
// controls at all; the disconnected harness (see the original tests)
// verifies the picker stays free of ping controls while
// ConnectionController.client remains null there.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/clash_api_client.dart';
import 'package:ghost_proxy/backend/connection_probe.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/server_selection.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/dashboard_page.dart';
import 'package:ghost_proxy/pages/groups_page.dart';
import 'package:ghost_proxy/pages/profiles_page.dart';
import 'package:ghost_proxy/pages/server_selection_view.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Generated-profile shape: the `proxy` selector lists every offered server.
const String _subscriptionConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["subs-alpha","subs-beta"]},'
    '{"type":"vless","tag":"subs-alpha","server":"a.example","port":443},'
    '{"type":"trojan","tag":"subs-beta","server":"b.example","port":8443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"proxy"}}';

/// Ordinary (standalone) profile config with two concrete leaves.
const String _ordinaryConfig =
    '{"outbounds":['
    '{"type":"vless","tag":"plain-solo","server":"c.example","port":443},'
    '{"type":"trojan","tag":"plain-second","server":"d.example","port":8443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"plain-solo"}}';

/// Test double for [ClashApiClient]: every getProxyDelay call is recorded
/// (tag, url, timeout) and resolved from [nextResults]; a missing or null
/// entry makes the call THROW for the Timeout-badge coverage. No real HTTP
/// happens.
class _FakeClashApiClient extends ClashApiClient {
  _FakeClashApiClient() : super(baseUrl: 'http://127.0.0.1:9090');

  final List<({String tag, String url, int timeout})> delayCalls =
      <({String tag, String url, int timeout})>[];

  /// Next answers per tag; null means "throw an Exception" (API failure).
  final Map<String, DelayResult?> nextResults = <String, DelayResult?>{};

  /// Gate for controlled async completion without real timers.
  final Completer<void> gate = Completer<void>();

  @override
  Future<DelayResult> getProxyDelay(
    String name, {
    required String url,
    int timeout = 5000,
  }) async {
    delayCalls.add((tag: name, url: url, timeout: timeout));
    // Tests complete the gate to release probes parked in flight.
    await gate.future;
    final DelayResult? scripted = nextResults[name];
    if (scripted == null) {
      throw Exception('fake probe failure for $name');
    }
    return scripted;
  }
}

/// Fake whose probes complete independently, used to prove test-all streams
/// each result instead of waiting for the entire subscription batch.
class _StreamingFakeClashApiClient extends ClashApiClient {
  _StreamingFakeClashApiClient() : super(baseUrl: 'http://127.0.0.1:9090');

  final Map<String, Completer<DelayResult>> completions =
      <String, Completer<DelayResult>>{};

  @override
  Future<DelayResult> getProxyDelay(
    String name, {
    required String url,
    int timeout = 5000,
  }) => completions.putIfAbsent(name, Completer<DelayResult>.new).future;
}

/// Test double for [ConnectionController]: the REAL constructor runs with
/// the real profiles/settings/logs controllers (no engine is started), and
/// the injected fake client is exposed through the `client` getter, which
/// in production is null while disconnected.
class _FakeConnectionController extends ConnectionController {
  _FakeConnectionController({
    required super.profiles,
    required super.settings,
    required super.logs,
    required this.fakeClient,
  }) : super();

  final ClashApiClient fakeClient;

  @override
  ClashApiClient? get client => fakeClient;
}

/// Disconnected controller whose offline probe is scripted: it records the
/// request and streams deterministic results without starting any engine.
class _FakeProbeConnectionController extends ConnectionController {
  _FakeProbeConnectionController({
    required super.profiles,
    required super.settings,
    required super.logs,
  }) : super();

  String? probedProfileId;
  String? probedUrl;
  final List<String> probedTags = <String>[];
  bool _probing = false;

  @override
  bool get isProbing => _probing;

  @override
  Future<void> probeSubscriptionServers(
    Profile profile,
    List<ProfileServer> servers, {
    required String delayTestUrl,
    required void Function(String tag, DelayResult result) onResult,
  }) async {
    probedProfileId = profile.id;
    probedUrl = delayTestUrl;
    _probing = true;
    try {
      for (int i = 0; i < servers.length; i++) {
        probedTags.add(servers[i].tag);
        onResult(servers[i].tag, DelayResult(success: true, delayMs: 70 + i));
      }
    } finally {
      _probing = false;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late ProfileStore store;
  late ProfilesController profiles;
  late SettingsController settings;
  late LogsController logs;
  late ConnectionController connection;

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
  });

  /// Seeds the store with one saved subscription profile (remote URL set) and
  /// one ordinary (standalone) profile; deterministic ids, no active profile.
  Future<void> seedBoth() async {
    await store.saveProfiles(<Profile>[
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _subscriptionConfig,
        updatedAt: DateTime(2026, 1, 1),
      ),
      Profile(
        id: 'plain-1',
        name: 'Local config',
        rawConfig: _ordinaryConfig,
        updatedAt: DateTime(2026, 1, 2),
      ),
    ]);
    profiles = ProfilesController(store: store);
    await profiles.load();
    // The ConnectionController listens on the ORIGINAL ProfilesController
    // instance; the fresh one above keeps the same store, so the listener
    // is re-wired by rebuilding the controller against the same store.
    connection.dispose();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
  }

  /// Pumps the real [DashboardPage] inside the full provider stack and the
  /// en localizations, with the (disconnected) connection controller.
  Future<void> pumpDashboard(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>.value(value: connection),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: DashboardPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Connected harness on TOP of [pumpDashboard]: rebuilds the connection
  /// controller as a test double exposing the given fake Clash API client
  /// (no engine is started, no real HTTP happens), activates [activeId],
  /// and pumps the Dashboard. Returns the fake client.
  Future<_FakeClashApiClient> pumpConnectedDashboard(
    WidgetTester tester, {
    required String activeId,
  }) async {
    await seedBoth();
    final _FakeClashApiClient fakeClient = _FakeClashApiClient();
    connection = _FakeConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
      fakeClient: fakeClient,
    );
    await profiles.setActiveProfile(activeId);
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>.value(value: connection),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: DashboardPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return fakeClient;
  }

  /// Scrolls the Dashboard list until [finder] is hittable.
  Future<void> ensureHittable(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  /// Taps a subscription/Ungrouped filter chip by group id.
  Future<void> selectGroup(WidgetTester tester, String groupId) async {
    final String key = groupId == 'ungrouped'
        ? 'server-selection-ungrouped'
        : 'server-selection-subscription-$groupId';
    final Finder chip = find.byKey(ValueKey<String>(key));
    await ensureHittable(tester, chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'dashboard shows subscription chips and the selected group as an MD3 server list',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpDashboard(tester);

      // The picker is embedded as a sliver in the Dashboard's one outer
      // CustomScrollView; the only ListView is the horizontal chip row.
      expect(find.byType(ServerSelectionSliver), findsOneWidget);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.byType(ListView), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey<String>('server-selection-subscription-sub-1'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('server-selection-ungrouped')),
        findsOneWidget,
      );
      // The Statistics toggle keeps its expand_more chevron; there are no
      // expanding group cards any more.
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      // NetSub appears on its chip and on the selected group's toolbar.
      expect(find.text('NetSub'), findsNWidgets(2));
      expect(find.text('Ungrouped'), findsOneWidget);

      // The first group is selected by default, so only its servers show.
      expect(find.text('subs-alpha'), findsOneWidget);
      expect(find.text('subs-beta'), findsOneWidget);
      expect(find.text('plain-solo'), findsNothing);
      expect(find.text('plain-second'), findsNothing);
      expect(find.text('subs-alpha - 2 servers'), findsOneWidget);

      // Switching chips swaps the server list without nested expansion.
      await selectGroup(tester, 'ungrouped');
      expect(find.text('plain-solo'), findsOneWidget);
      expect(find.text('plain-second'), findsOneWidget);
      expect(find.text('subs-alpha'), findsNothing);

      // The statistics panel is hidden; only the Statistics toggle shows.
      expect(find.byIcon(Icons.bar_chart), findsOneWidget);
      expect(find.text('Uptime'), findsNothing);
    },
  );

  testWidgets(
    'connection panel shows the active server name without a profile prefix',
    (WidgetTester tester) async {
      await seedBoth();
      await profiles.selectServer('sub-1', 'subs-beta');
      await pumpDashboard(tester);

      final Finder panel = find.byKey(
        const ValueKey<String>('vpn-connection-panel'),
      );
      expect(panel, findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('subs-beta')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.text('NetSub')),
        findsNothing,
      );
      expect(find.textContaining('Active profile'), findsNothing);
    },
  );

  testWidgets(
    'statistics appear only after tapping the Statistics toggle and stay compact',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpDashboard(tester);

      // Hidden initially: no stats rows, no totals anywhere.
      expect(find.text('Upload'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('connection(s)'), findsNothing);
      expect(
        tester.getRect(find.text('Statistics')).top,
        lessThan(tester.getRect(find.text('subs-alpha')).top),
      );

      // Tap the toggle (scroll it into view first; the picker's cards push
      // it around the viewport on small test surfaces).
      await ensureHittable(tester, find.text('Statistics'));
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();

      // The panel shows both rate columns and the session rows.
      expect(find.text('Upload'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('0 B/s'), findsNWidgets(2));
      expect(find.text('total 0 B'), findsNWidgets(2));
      expect(find.text('Uptime'), findsNothing);
      expect(find.text('connection(s)'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      // The chart stays as the section icon; the right chevron rotates.
      expect(find.byIcon(Icons.bar_chart), findsOneWidget);

      // Everything stays inside ONE compact card - no nested stat cards.
      final Finder cardAncestors = find.ancestor(
        of: find.text('connection(s)'),
        matching: find.byType(Card),
      );
      expect(cardAncestors, findsOneWidget);

      // Tapping again hides the panel (and unmounts its content).
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      expect(find.text('Upload'), findsNothing);
      expect(find.byIcon(Icons.bar_chart), findsOneWidget);
      expect(find.byIcon(Icons.expand_less), findsNothing);
    },
  );

  testWidgets('VPN action and status live in the floating bottom panel', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);

    expect(find.byType(ConnectionPanel), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('vpn-connection-panel')),
      findsOne,
    );
    expect(find.byType(FilledButton), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text('Connect'), findsNothing);
    expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.power_settings_new)).size,
      lessThan(60),
      reason: 'the old dashboard-sized hero button must be gone',
    );
    expect(find.byTooltip('Connect'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ConnectionPanel),
        matching: find.text('Statistics'),
      ),
      findsNothing,
      reason:
          'Statistics belongs above the server list, not inside the VPN dock',
    );
    final Rect scrollView = tester.getRect(find.byType(CustomScrollView));
    final Rect dock = tester.getRect(
      find.byKey(const ValueKey<String>('vpn-connection-panel')),
    );
    expect(
      scrollView.bottom,
      greaterThan(dock.top),
      reason: 'the list must extend behind the floating overlay',
    );
    expect(scrollView.bottom - dock.bottom, moreOrLessEquals(16));

    // Enabled while disconnected; deliberately NOT tapped (that would
    // attempt a real engine start).
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('server list reserves clearance below the floating VPN panel', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await seedBoth();
    await pumpDashboard(tester);

    final Finder clearance = find.byKey(
      const ValueKey<String>('dashboard-connection-clearance'),
    );
    expect(
      tester.getSize(clearance).height,
      ConnectionPanel.listBottomClearance,
    );

    await tester.ensureVisible(clearance);
    await tester.pumpAndSettle();
    final Rect lastServer = tester.getRect(find.text('subs-beta'));
    final Rect panel = tester.getRect(
      find.byKey(const ValueKey<String>('vpn-connection-panel')),
    );
    expect(lastServer.bottom, lessThanOrEqualTo(panel.top));
  });

  testWidgets('narrow screens use a compact icon-only VPN action', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await seedBoth();
    await pumpDashboard(tester);

    final Finder button = find.byKey(
      const ValueKey<String>('vpn-connect-button'),
    );
    expect(button, findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(find.byType(FilledButton), findsOneWidget);
    expect(find.byTooltip('Connect'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'expanding the subscription and picking its second server persists selection and active profile',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpDashboard(tester);
      expect(connection.client, isNull);
      expect(profiles.activeProfileId, isNull);

      // Expand the subscription card and pick the SECOND server while
      // disconnected: the pick must persist as the prestart choice.
      await selectGroup(tester, 'sub-1');
      expect(find.text('subs-alpha'), findsOneWidget);
      expect(find.text('subs-beta'), findsOneWidget);

      await tester.tap(find.text('subs-beta'));
      await tester.pumpAndSettle();

      // In-memory state (through the real controller path).
      expect(profiles.activeProfileId, 'sub-1');
      expect(
        profiles.profiles
            .singleWhere((Profile profile) => profile.id == 'sub-1')
            .selectedServer,
        'subs-beta',
      );

      // Real ProfileStore persistence, read back through a fresh store over
      // the same preferences (a full reload proves the Dashboard callback
      // preserves the prestart store write).
      final ProfileStore reloaded = ProfileStore(preferences: preferences);
      expect(reloaded.getProfile('sub-1')!.selectedServer, 'subs-beta');
      expect(reloaded.loadActiveProfileId(), 'sub-1');
      // The ordinary profile is untouched.
      expect(reloaded.getProfile('plain-1')!.selectedServer, '');

      // The picked row is the selected MD3 row (tonal fill, no leading
      // check glyph in the compact list).
      final Finder pickedServer = find.descendant(
        of: find.byType(ServerSelectionSliver),
        matching: find.text('subs-beta'),
      );
      final ListTile pickedTile = tester.widget<ListTile>(
        find.ancestor(of: pickedServer, matching: find.byType(ListTile)),
      );
      expect(pickedTile.selected, isTrue);
      expect(find.byIcon(Icons.check_circle), findsNothing);
    },
  );

  testWidgets('dashboard app-bar actions and content share the 16dp inset', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);

    final double viewportWidth = tester
        .getSize(find.byType(DashboardPage))
        .width;
    // Last app-bar action: its 48dp tap target ends 16dp from the right
    // edge, so the glyph sits on the same inset as the section content.
    final Finder editButton = find.ancestor(
      of: find.byIcon(Icons.edit_outlined),
      matching: find.byType(IconButton),
    );
    expect(
      viewportWidth - tester.getRect(editButton).right,
      moreOrLessEquals(16, epsilon: 0.1),
    );
  });

  testWidgets('Manage profiles opens the existing ProfilesPage', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);

    final Finder editProfiles = find.byTooltip('Manage profiles');
    await ensureHittable(tester, editProfiles);
    await tester.tap(editProfiles);
    await tester.pumpAndSettle();

    // The pushed route is the existing ProfilesPage with its own app bar
    // and the two seeded tiles.
    expect(find.byType(ProfilesPage), findsOneWidget);
    expect(find.text('Profiles'), findsOneWidget);
    expect(find.byType(ListView), findsOneWidget);
  });

  testWidgets('dashboard has no redundant Groups shortcut', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);

    expect(find.byTooltip('Groups'), findsNothing);
    expect(find.byType(GroupsPage), findsNothing);
  });

  testWidgets('app-bar add action opens the existing add-profile dialog', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);

    // The Dashboard app-bar add action carries the profilesAdd tooltip.
    final Finder addButton = find.byTooltip('Add profile');
    expect(addButton, findsOneWidget);
    await ensureHittable(tester, addButton);
    await tester.tap(addButton);
    await tester.pumpAndSettle();

    // The existing add dialog is up (Remote URL / Paste JSON segments).
    expect(find.text('Add profile'), findsOneWidget);
    expect(find.text('Remote URL'), findsOneWidget);
    expect(find.text('Paste JSON'), findsOneWidget);
    expect(find.text('Config URL'), findsOneWidget);

    // No submission: close the dialog, nothing was added.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
      profiles.profiles.any((Profile profile) => profile.id == 'sub-1'),
      isTrue,
    );
    expect(profiles.profiles, hasLength(2));
  });

  testWidgets('disconnected: expanded picker rows carry no ping controls', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpDashboard(tester);
    expect(connection.client, isNull);

    // Expand the subscription card: with no live client the rows must look
    // exactly as before the feature (no badge, no network_check button).
    await selectGroup(tester, 'sub-1');
    expect(find.text('subs-alpha'), findsOneWidget);
    expect(find.text('subs-beta'), findsOneWidget);
    expect(find.byIcon(Icons.network_check), findsNothing);
    expect(find.byType(DelayBadge), findsNothing);
  });

  testWidgets(
    'disconnected: the subscription test-all button probes offline and renders results',
    (WidgetTester tester) async {
      await seedBoth();
      final _FakeProbeConnectionController fake =
          _FakeProbeConnectionController(
            profiles: profiles,
            settings: settings,
            logs: logs,
          );
      connection = fake;
      await pumpDashboard(tester);
      await selectGroup(tester, 'sub-1');

      // No per-row test buttons while disconnected, but the subscription
      // header offers the offline test action.
      expect(find.byIcon(Icons.network_check), findsNothing);
      final Finder testAll = find.byKey(
        const ValueKey<String>('subscription-delay-all-sub-1'),
      );
      expect(testAll, findsOneWidget);

      await tester.tap(testAll);
      await tester.pumpAndSettle();

      expect(fake.probedProfileId, 'sub-1');
      expect(fake.probedUrl, AppSettings.defaultDelayTestUrl);
      expect(fake.probedTags, <String>['subs-alpha', 'subs-beta']);
      // Streamed results replace the spinners even though no per-row button
      // exists in the offline mode.
      expect(find.text('70 ms'), findsOneWidget);
      expect(find.text('71 ms'), findsOneWidget);
      expect(find.byIcon(Icons.network_check), findsNothing);
    },
  );

  testWidgets(
    'connected: tapping a keyed ping button probes the tag with generate_204, spins, then renders the delay',
    (WidgetTester tester) async {
      final _FakeClashApiClient fakeClient = await pumpConnectedDashboard(
        tester,
        activeId: 'sub-1',
      );
      fakeClient.nextResults['subs-alpha'] = const DelayResult(
        success: true,
        delayMs: 87,
      );

      // The ACTIVE subscription's rows carry the per-server ping controls
      // (stable keys derived from profile id + tag).
      await selectGroup(tester, 'sub-1');
      expect(find.byIcon(Icons.network_check), findsNWidgets(2));
      expect(find.byType(DelayBadge), findsNWidgets(2));
      final Finder pingButton = find.byKey(
        const ValueKey<String>('server-delay-sub-1-subs-alpha'),
      );
      expect(pingButton, findsOneWidget);

      // Untested rows have no placeholder badge at all.
      expect(find.text('-'), findsNothing);
      expect(tester.getSize(find.byType(DelayBadge).first), Size.zero);
      expect(tester.getSize(find.byType(DelayBadge).last), Size.zero);

      // Tap the ping control: the API is probed with the generate_204 URL
      // (the completion is parked on the fake's gate) and the row shows its
      // in-flight state with a disabled button.
      await tester.tap(pingButton);
      await tester.pump();
      expect(fakeClient.delayCalls, hasLength(1));
      expect(fakeClient.delayCalls.single.tag, 'subs-alpha');
      expect(
        fakeClient.delayCalls.single.url,
        'https://www.gstatic.com/generate_204',
      );
      expect(fakeClient.delayCalls.single.timeout, 5000);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.widget<IconButton>(pingButton).onPressed, isNull);

      // Release the probe: the measured delay replaces the spinner and the
      // button is enabled again.
      fakeClient.gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('87 ms'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.widget<IconButton>(pingButton).onPressed, isNotNull);
    },
  );

  testWidgets('connected: ping uses the configured server check URL', (
    WidgetTester tester,
  ) async {
    await settings.update(
      settings.settings.copyWith(delayTestUrl: 'https://example.com/check'),
    );
    final _FakeClashApiClient fakeClient = await pumpConnectedDashboard(
      tester,
      activeId: 'sub-1',
    );
    fakeClient.nextResults['subs-alpha'] = const DelayResult(
      success: true,
      delayMs: 42,
    );

    await selectGroup(tester, 'sub-1');
    await tester.tap(
      find.byKey(const ValueKey<String>('server-delay-sub-1-subs-alpha')),
    );
    await tester.pump();
    expect(fakeClient.delayCalls.single.url, 'https://example.com/check');
    fakeClient.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('42 ms'), findsOneWidget);
  });

  testWidgets('connected: a failed probe renders the Timeout badge', (
    WidgetTester tester,
  ) async {
    final _FakeClashApiClient fakeClient = await pumpConnectedDashboard(
      tester,
      activeId: 'sub-1',
    );
    // A missing entry makes the fake client THROW (API failure path).
    fakeClient.nextResults['subs-beta'] = null;

    await selectGroup(tester, 'sub-1');

    final Finder pingButton = find.byKey(
      const ValueKey<String>('server-delay-sub-1-subs-beta'),
    );
    await tester.tap(pingButton);
    await tester.pump();
    expect(fakeClient.delayCalls.single.tag, 'subs-beta');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // The thrown exception becomes the failure DelayResult, rendered as
    // the localized 'timeout' badge (Groups parity).
    fakeClient.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('timeout'), findsOneWidget);
    // The sibling row is still rendered (its title also appears in the
    // now-playing subtitle below, hence findsWidgets); its untested badge is
    // hidden, not a '-' placeholder.
    expect(find.text('subs-alpha'), findsWidgets);
    expect(find.text('-'), findsNothing);
  });

  testWidgets('connected: inactive profile rows carry no ping controls', (
    WidgetTester tester,
  ) async {
    await pumpConnectedDashboard(tester, activeId: 'sub-1');

    // Show the ordinary profiles' Ungrouped group as well.
    await selectGroup(tester, 'ungrouped');
    expect(find.text('plain-solo'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('plain-second'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    // Then expand the ACTIVE subscription card.
    await selectGroup(tester, 'sub-1');

    // Only the active profile's two rows have ping controls (and only they
    // carry a stable key); the ordinary (inactive) rows have no delay UI.
    expect(find.byIcon(Icons.network_check), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey<String>('server-delay-plain-1-plain-solo')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('server-delay-plain-1-plain-second')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('server-delay-sub-1-subs-alpha')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('server-delay-sub-1-subs-beta')),
      findsOneWidget,
    );
  });

  testWidgets(
    'subscription header test-all streams each delay result immediately',
    (WidgetTester tester) async {
      await seedBoth();
      final _StreamingFakeClashApiClient fakeClient =
          _StreamingFakeClashApiClient();
      connection = _FakeConnectionController(
        profiles: profiles,
        settings: settings,
        logs: logs,
        fakeClient: fakeClient,
      );
      await profiles.setActiveProfile('sub-1');
      await tester.pumpWidget(
        MultiProvider(
          providers: <SingleChildWidget>[
            ChangeNotifierProvider<ProfilesController>.value(value: profiles),
            ChangeNotifierProvider<SettingsController>.value(value: settings),
            ChangeNotifierProvider<LogsController>.value(value: logs),
            ChangeNotifierProvider<ConnectionController>.value(
              value: connection,
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: DashboardPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectGroup(tester, 'sub-1');

      await tester.tap(
        find.byKey(const ValueKey<String>('subscription-delay-all-sub-1')),
      );
      await tester.pump();
      expect(
        fakeClient.completions.keys,
        containsAll(<String>['subs-alpha', 'subs-beta']),
      );
      expect(find.byType(CircularProgressIndicator), findsNWidgets(2));

      // First result appears while the second probe is still unresolved.
      fakeClient.completions['subs-alpha']!.complete(
        const DelayResult(success: true, delayMs: 42),
      );
      await tester.pump();
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      fakeClient.completions['subs-beta']!.complete(
        const DelayResult(success: true, delayMs: 84),
      );
      await tester.pumpAndSettle();
      expect(find.text('84 ms'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );

  testWidgets('connection check shows public IP and country immediately', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    final _FakeClashApiClient fakeClient = _FakeClashApiClient();
    connection = _FakeConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
      fakeClient: fakeClient,
    );
    await profiles.setActiveProfile('sub-1');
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
          home: DashboardPage(
            connectionProbe: (LocalInbound inbound) async {
              expect(inbound.type, 'http');
              return const ConnectionProbeResult(
                ip: '203.0.113.7',
                country: 'DE',
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Check connection'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('connection-probe-button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.7 · DE'), findsOneWidget);
  });

  testWidgets('connection check with an IP-only probe shows just the IP', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    final _FakeClashApiClient fakeClient = _FakeClashApiClient();
    connection = _FakeConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
      fakeClient: fakeClient,
    );
    await profiles.setActiveProfile('sub-1');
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
          home: DashboardPage(
            connectionProbe: (LocalInbound inbound) async {
              expect(inbound.type, 'http');
              // An IP-only provider case: no country is available at all.
              return const ConnectionProbeResult(
                ip: '198.51.100.8',
                country: '',
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Check connection'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('connection-probe-button')),
    );
    await tester.pumpAndSettle();

    // The result line is EXACTLY the IP: the localized `ip - country`
    // template is bypassed for an IP-only provider, so no separator (with
    // or without a trailing space) and no country part are appended.
    expect(find.text('198.51.100.8'), findsOneWidget);
  });

  testWidgets('connection check is hidden without an enabled local proxy', (
    WidgetTester tester,
  ) async {
    await settings.update(
      settings.settings.copyWith(
        localInbounds: const <LocalInbound>[
          LocalInbound(type: 'mixed', enabled: false, port: 2080),
          LocalInbound(type: 'http', enabled: false, port: 2081),
          LocalInbound(type: 'socks', enabled: false, port: 2082),
        ],
      ),
    );
    await pumpConnectedDashboard(tester, activeId: 'sub-1');

    expect(find.byTooltip('Check connection'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('connection-probe-button')),
      findsNothing,
    );
  });

  testWidgets(
    'connected: a stale probe completing after an active-profile switch is dropped',
    (WidgetTester tester) async {
      final _FakeClashApiClient fakeClient = await pumpConnectedDashboard(
        tester,
        activeId: 'sub-1',
      );
      fakeClient.nextResults['subs-alpha'] = const DelayResult(
        success: true,
        delayMs: 87,
      );

      await selectGroup(tester, 'sub-1');

      // Fire the probe and leave it parked on the gate.
      await tester.tap(
        find.byKey(const ValueKey<String>('server-delay-sub-1-subs-alpha')),
      );
      await tester.pump();
      expect(fakeClient.delayCalls, hasLength(1));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // Switch the ACTIVE profile while the probe is still in flight: the
      // dashboard cache keys change and every pending marker is dropped.
      await profiles.setActiveProfile('plain-1');
      await tester.pumpAndSettle();

      // Release the stale probe now: its completion belongs to the old
      // profile/engine session and must not populate the fresh state.
      fakeClient.gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('87 ms'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // sub-1 became inactive: its rows lost the ping controls entirely.
      expect(find.byIcon(Icons.network_check), findsNothing);
    },
  );

  testWidgets(
    'the per-subscription sync button opens the shared update dialog; cancel does nothing',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpDashboard(tester);

      // The subscription toolbar carries the keyed sync button; the
      // ordinary Ungrouped toolbar does not.
      final Finder syncButton = find.byKey(
        const ValueKey<String>('subscription-update-sub-1'),
      );
      expect(syncButton, findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('subscription-update-plain-1')),
        findsNothing,
      );
      expect(find.byTooltip('Update subscription'), findsOneWidget);

      // Tapping it opens the shared direct/whitelist choice dialog for ONE
      // subscription; it does not disturb the visible server rows.
      await ensureHittable(tester, syncButton);
      await tester.tap(syncButton);
      await tester.pumpAndSettle();
      expect(find.text('How to update?'), findsOneWidget);
      expect(find.text('Direct'), findsOneWidget);
      expect(find.textContaining('Whitelist mode'), findsOneWidget);
      expect(find.text('subs-alpha'), findsOneWidget);

      // Cancel: the dialog closes without fetching or updating anything.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('How to update?'), findsNothing);

      // The profile keeps its old config and (unchanged) updatedAt; the
      // chip selection and server list stay intact.
      final Profile unchanged = ProfileStore(preferences: preferences)
          .getProfile('sub-1')!;
      expect(unchanged.updatedAt, DateTime(2026, 1, 1));
      expect(find.textContaining('Updating'), findsNothing);
      await selectGroup(tester, 'ungrouped');
      expect(find.text('plain-solo'), findsOneWidget);
      expect(find.text('subs-alpha'), findsNothing);
    },
  );
}
