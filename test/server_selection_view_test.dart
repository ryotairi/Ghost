// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the offline server picker (lib/pages/
// server_selection_view.dart) as embedded in the Groups page's disconnected
// branch.
//
// Coverage: while ConnectionController.client is null, the Groups page shows
// the picker instead of the old "connect to inspect" state; servers of ALL
// saved profiles are listed (not just the active profile); profiles with a
// remote URL render as one named ExpansionTile each (subscriptions are not
// merged) and EVERY tile starts collapsed - including the active
// subscription's; ALL standalone (ordinary) profiles render their servers
// inside ONE collapsed 'Ungrouped' group placed after the subscription
// groups; selecting a row persists it through
// ProfilesController.selectServer and makes that profile active, verifiable
// through real ProfileStore reloads; a supplied onServerSelected callback
// receives the tapped profile/server and replaces the default action;
// pseudo types (direct/block) are never offered; groups do not leak server
// rows while collapsed; the empty state (no servers anywhere) shows its own
// title/hint; a LARGE subscription (hundreds of nodes) virtualizes its rows
// in a bounded lazy inner list so only the visible window of rows builds,
// while a small group keeps the plain inline rendering with no inner list;
// a `?serverDescription=` tag renders its clean title plus decoded
// description with the protocol flush right (the raw marker/Base64 never
// leaking into any label); and each subscription card's sort menu reorders
// only that subscription's rendered rows (provider order by default, plus
// display-name and ping modes) without touching a sibling subscription.
//
// No network or API calls: the harness never starts the engine, so
// ConnectionController.client stays null.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/clash_api_client.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/server_selection.dart';
import 'package:ghost_proxy/backend/server_sorting.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/groups_page.dart';
import 'package:ghost_proxy/pages/server_selection_view.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Generated-profile shape: the `proxy` selector lists every offered server;
/// the trailing `direct` outbound is a pseudo type that must never surface.
const String _subscriptionConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["subs-alpha","subs-beta"]},'
    '{"type":"vless","tag":"subs-alpha","server":"a.example","port":443},'
    '{"type":"trojan","tag":"subs-beta","server":"b.example","port":8443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"proxy"}}';

/// Custom config with no selector: serversFromConfig offers the concrete
/// leaves (plain-solo, plain-second) and skips the direct/block pseudos.
const String _ordinaryConfig =
    '{"outbounds":['
    '{"type":"vless","tag":"plain-solo","server":"c.example","port":443},'
    '{"type":"trojan","tag":"plain-second","server":"d.example","port":8443},'
    '{"type":"direct","tag":"direct"},'
    '{"type":"block","tag":"block-out"}],'
    '"route":{"final":"plain-solo"}}';

/// Subscription whose provider order (zeta, alpha, mike) differs from both
/// its display-name order (alpha, mike, zeta) and its ping order.
const String _sortableConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["zeta","alpha","mike"]},'
    '{"type":"vless","tag":"zeta","server":"z.example","port":443},'
    '{"type":"vless","tag":"alpha","server":"a.example","port":443},'
    '{"type":"vless","tag":"mike","server":"m.example","port":443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"proxy"}}';

/// Sibling subscription with DISTINCT tags and the same provider-vs-name
/// mismatch, so an unrelated subscription's rendered order stays
/// independently assertable.
const String _sortableConfigOther =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["zulu2","alpha2","mike2"]},'
    '{"type":"vless","tag":"zulu2","server":"z2.example","port":443},'
    '{"type":"vless","tag":"alpha2","server":"a2.example","port":443},'
    '{"type":"vless","tag":"mike2","server":"m2.example","port":443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"proxy"}}';

/// A subscription server whose RAW tag carries the display marker plus a
/// Base64 (UTF-8) description payload: what a decorated tag looks like.
final String _describedServerTag =
    'Название?serverDescription=${base64Encode(utf8.encode('Описание сервера'))}';

/// The generated-profile shape reworked around [_describedServerTag] (the
/// selector's first member) plus one marker-free sibling.
final String _describedConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["$_describedServerTag","subs-beta"]},'
    '{"type":"vless","tag":"$_describedServerTag","server":"a.example","port":443},'
    '{"type":"trojan","tag":"subs-beta","server":"b.example","port":8443}],'
    '"route":{"final":"proxy"}}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late ProfileStore store;
  late ProfilesController profiles;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    store = ProfileStore(preferences: preferences);
    profiles = ProfilesController(store: store);
    await profiles.load();
  });

  /// Seeds the store with one remote subscription profile and one ordinary
  /// (standalone) profile; deterministic ids, no active profile yet.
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
  }

  /// Seeds ONLY the subscription profile and makes it active: its group tile
  /// must STILL start collapsed (every tile starts collapsed, active or
  /// not), while the subtitle carries the stored selection.
  Future<void> seedActiveSubscription() async {
    await store.saveProfiles(<Profile>[
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _subscriptionConfig,
        updatedAt: DateTime(2026, 1, 1),
        selectedServer: 'subs-beta',
      ),
    ]);
    await store.saveActiveProfileId('sub-1');
    profiles = ProfilesController(store: store);
    await profiles.load();
  }

  /// Seeds ONLY the described subscription profile and makes it active (so
  /// its rows carry delay UI when a delay callback is supplied), ready for
  /// the `?serverDescription=` rendering tests.
  Future<void> seedDescribedSubscription() async {
    await store.saveProfiles(<Profile>[
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _describedConfig,
        updatedAt: DateTime(2026, 1, 1),
      ),
    ]);
    await store.saveActiveProfileId('sub-1');
    profiles = ProfilesController(store: store);
    await profiles.load();
  }

  /// Pumps the real [GroupsPage] inside a fresh disconnected connection
  /// controller (client == null) and the en localizations.
  Future<void> pumpPicker(WidgetTester tester) async {
    final SettingsController settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    final LogsController logs = LogsController();
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>(
            create: (_) => ConnectionController(
              profiles: profiles,
              settings: settings,
              logs: logs,
            ),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: GroupsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Pumps a bare [ServerSelectionView] (no [GroupsPage]) with the given
  /// optional selection callback, inside the same en-localized providers.
  Future<void> pumpBareView(
    WidgetTester tester, {
    ServerSelectionCallback? onServerSelected,
    SubscriptionUpdateCallback? onSubscriptionUpdate,
    Map<String, DelayResult> delayResults = const <String, DelayResult>{},
    Set<String> testingDelays = const <String>{},
    ServerDelayTestCallback? onServerDelayTest,
  }) async {
    final SettingsController settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ServerSelectionView(
              onServerSelected: onServerSelected,
              onSubscriptionUpdate: onSubscriptionUpdate,
              delayResults: delayResults,
              testingDelays: testingDelays,
              onServerDelayTest: onServerDelayTest,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'disconnected Groups page shows the picker, collapsed subscription group and collapsed Ungrouped group',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpPicker(tester);

      // The old disconnected state is gone; the picker is the body and the
      // Groups app bar stays.
      expect(find.text('Groups'), findsOneWidget);
      expect(find.text('Connect to inspect proxy groups.'), findsNothing);
      expect(find.byType(ServerSelectionView), findsOneWidget);
      expect(find.textContaining('Choose a server'), findsNothing);

      // TWO groups: the named subscription card and the single Ungrouped
      // card collecting the ordinary profile.
      expect(find.byIcon(Icons.expand_more), findsNWidgets(2));
      expect(find.text('NetSub'), findsOneWidget);
      expect(find.text('Ungrouped'), findsOneWidget);

      // The subscription tile starts COLLPSED even with no active profile;
      // its subtitle carries the effective pick (stored selection absent ->
      // the first server) and the server count.
      expect(find.text('subs-alpha - 2 servers'), findsOneWidget);

      // Its servers are not in the tree while the tile is collapsed.
      expect(find.text('subs-alpha'), findsNothing);
      expect(find.text('subs-beta'), findsNothing);

      // The Ungrouped tile also starts collapsed: no ordinary server row
      // leaks outside the group. Its subtitle shows 'nothing selected' (no
      // active profile) and the total ordinary row count.
      expect(find.text('nothing selected - 2 servers'), findsOneWidget);
      expect(find.text('plain-solo'), findsNothing);
      expect(find.text('plain-second'), findsNothing);
      expect(find.textContaining('vless - Local config'), findsNothing);
      expect(find.text('vless - Local config'), findsNothing);
      expect(find.text('trojan - Local config'), findsNothing);

      // Pseudo entries are never offered from either profile.
      expect(find.text('direct'), findsNothing);
      expect(find.text('block-out'), findsNothing);

      // Nothing is selected and both groups are collapsed: collapsed tiles
      // build no row children, so neither icon variant is in the tree.
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byIcon(Icons.circle_outlined), findsNothing);
    },
  );

  testWidgets(
    'choosing an ordinary server inside Ungrouped persists it and activates the profile',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpPicker(tester);
      expect(profiles.activeProfileId, isNull);

      // Expand the Ungrouped card before tapping any ordinary row.
      await tester.tap(find.text('Ungrouped'));
      await tester.pumpAndSettle();

      // Both ordinary rows appear with their type + profile-name subtitles.
      expect(find.text('plain-solo'), findsOneWidget);
      expect(find.text('plain-second'), findsOneWidget);
      expect(find.text('vless - Local config'), findsOneWidget);
      expect(find.text('trojan - Local config'), findsOneWidget);

      await tester.tap(find.text('plain-second'));
      await tester.pumpAndSettle();

      expect(profiles.activeProfileId, 'plain-1');
      expect(
        profiles.profiles
            .singleWhere((Profile profile) => profile.id == 'plain-1')
            .selectedServer,
        'plain-second',
      );
      // Real ProfileStore persistence, read back through a fresh store
      // instance over the same preferences (a full reload).
      final ProfileStore reloaded = ProfileStore(preferences: preferences);
      final Profile? persisted = reloaded.getProfile('plain-1');
      expect(persisted!.selectedServer, 'plain-second');
      expect(reloaded.loadActiveProfileId(), 'plain-1');
      // The subscription profile is untouched.
      expect(reloaded.getProfile('sub-1')!.selectedServer, '');

      // The picked row now shows the check marker (plain-1 is active and
      // plain-second is its effective pick); plain-solo stays outlined and
      // the still-collapsed subscription tile builds no rows.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.circle_outlined), findsOneWidget);

      // The Ungrouped subtitle switched to the picked server's tag.
      expect(find.text('plain-second - 2 servers'), findsOneWidget);
    },
  );

  testWidgets(
    'expanding the subscription and picking its second server persists both',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpPicker(tester);

      // Expand the subscription tile, then choose its second server.
      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();
      expect(find.text('subs-alpha'), findsOneWidget);
      expect(find.text('subs-beta'), findsOneWidget);

      await tester.tap(find.text('subs-beta'));
      await tester.pumpAndSettle();

      expect(profiles.activeProfileId, 'sub-1');
      expect(
        profiles.profiles
            .singleWhere((Profile profile) => profile.id == 'sub-1')
            .selectedServer,
        'subs-beta',
      );
      final ProfileStore reloaded = ProfileStore(preferences: preferences);
      expect(reloaded.getProfile('sub-1')!.selectedServer, 'subs-beta');
      expect(reloaded.loadActiveProfileId(), 'sub-1');

      // The choice switched the active profile: the picked subscription row
      // is the only checked one, its expanded sibling stays outlined, and
      // the still-collapsed Ungrouped tile builds no ordinary rows.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.circle_outlined), findsOneWidget);
    },
  );

  testWidgets(
    'an active subscription group starts COLLAPSED while its stored selection shows in the subtitle',
    (WidgetTester tester) async {
      await seedActiveSubscription(); // selectedServer: 'subs-beta', active.
      await pumpPicker(tester);

      // The active profile's tile no longer starts expanded: collapsed.
      expect(find.text('subs-alpha'), findsNothing);
      expect(find.text('subs-beta'), findsNothing);
      // The collapsed tile builds no row children: no marker icons at all.
      expect(find.byIcon(Icons.circle_outlined), findsNothing);
      expect(find.byIcon(Icons.check_circle), findsNothing);

      // The stored selection (not the first tag) is the tile subtitle.
      expect(find.text('subs-beta - 2 servers'), findsOneWidget);

      // Expanding reveals the checked stored pick.
      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.circle_outlined), findsOneWidget);
    },
  );

  testWidgets('subscription expansion keys are stable per profile id', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpPicker(tester);

    // Each group card carries its own stable key derived from the profile
    // id; the Ungrouped card has its dedicated key.
    expect(
      find.byKey(const ValueKey<String>('server-selection-subscription-sub-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('server-selection-ungrouped')),
      findsOneWidget,
    );
  });

  testWidgets('the active subscription group card is highlighted', (
    WidgetTester tester,
  ) async {
    // Two subscriptions; the first one is active, purely visually it must
    // stand out while both cards stay collapsed.
    await store.saveProfiles(<Profile>[
      Profile(
        id: 'sub-1',
        name: 'NetSub',
        remoteUrl: 'https://example.com/sub.json',
        rawConfig: _subscriptionConfig,
        updatedAt: DateTime(2026, 1, 1),
      ),
      Profile(
        id: 'sub-2',
        name: 'OtherSub',
        remoteUrl: 'https://example.com/sub2.json',
        rawConfig: _subscriptionConfig,
        updatedAt: DateTime(2026, 1, 2),
      ),
    ]);
    await store.saveActiveProfileId('sub-1');
    profiles = ProfilesController(store: store);
    await profiles.load();
    await pumpPicker(tester);

    final ColorScheme colorScheme = Theme.of(
      tester.element(find.byType(ServerSelectionView)),
    ).colorScheme;

    // Fetch the cards by their stable keys, no expansion needed.
    final Card activeCard = tester.widget<Card>(
      find.byKey(const ValueKey<String>('server-selection-subscription-sub-1')),
    );
    final Card inactiveCard = tester.widget<Card>(
      find.byKey(const ValueKey<String>('server-selection-subscription-sub-2')),
    );

    // The ACTIVE subscription's card: primary-tinted surface and a primary
    // border.
    expect(
      activeCard.color,
      colorScheme.primaryContainer.withValues(alpha: 0.35),
    );
    final RoundedRectangleBorder activeShape =
        activeCard.shape! as RoundedRectangleBorder;
    expect(activeShape.side, isNot(BorderSide.none));
    expect(activeShape.side.color, colorScheme.primary.withValues(alpha: 0.6));

    // The inactive sibling keeps the plain low surface and no border.
    expect(inactiveCard.color, colorScheme.surfaceContainerLow);
    final RoundedRectangleBorder inactiveShape =
        inactiveCard.shape! as RoundedRectangleBorder;
    expect(inactiveShape.side, BorderSide.none);
  });

  testWidgets(
    'the Ungrouped card is highlighted when an ordinary profile is active',
    (WidgetTester tester) async {
      await seedBoth();
      // Make the ORDINARY profile active: the Ungrouped card owns the
      // selection now, so it must highlight.
      await profiles.setActiveProfile('plain-1');
      await pumpPicker(tester);

      final ColorScheme colorScheme = Theme.of(
        tester.element(find.byType(ServerSelectionView)),
      ).colorScheme;

      Card ungrouped = tester.widget<Card>(
        find.byKey(const ValueKey<String>('server-selection-ungrouped')),
      );
      expect(
        ungrouped.color,
        colorScheme.primaryContainer.withValues(alpha: 0.35),
      );
      final RoundedRectangleBorder highlighted =
          ungrouped.shape! as RoundedRectangleBorder;
      expect(highlighted.side, isNot(BorderSide.none));
      expect(
        highlighted.side.color,
        colorScheme.primary.withValues(alpha: 0.6),
      );

      // Switching the ACTIVE profile back to the subscription reverts the
      // Ungrouped card to its plain look.
      await profiles.setActiveProfile('sub-1');
      await tester.pumpAndSettle();

      ungrouped = tester.widget<Card>(
        find.byKey(const ValueKey<String>('server-selection-ungrouped')),
      );
      expect(ungrouped.color, colorScheme.surfaceContainerLow);
      final RoundedRectangleBorder reverted =
          ungrouped.shape! as RoundedRectangleBorder;
      expect(reverted.side, BorderSide.none);
    },
  );

  testWidgets(
    'an onServerSelected callback receives the tapped profile/server and replaces the default action',
    (WidgetTester tester) async {
      await seedBoth();
      final List<(Profile, ProfileServer)> picks = <(Profile, ProfileServer)>[];
      await pumpBareView(
        tester,
        onServerSelected: (Profile profile, ProfileServer server) async {
          picks.add((profile, server));
        },
      );

      // Expand the Ungrouped group and tap one ordinary row.
      await tester.tap(find.text('Ungrouped'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('plain-second'));
      await tester.pumpAndSettle();

      // The callback received exactly the tapped profile/server pair.
      expect(picks, hasLength(1));
      expect(picks.single.$1.id, 'plain-1');
      expect(picks.single.$2.tag, 'plain-second');
      expect(picks.single.$2.type, 'trojan');

      // The callback REPLACED the default action: nothing persisted, the
      // active profile is untouched, and no row is rendered as selected.
      expect(profiles.activeProfileId, isNull);
      final ProfileStore reloaded = ProfileStore(preferences: preferences);
      expect(reloaded.loadActiveProfileId(), isNull);
      expect(reloaded.getProfile('plain-1')!.selectedServer, '');
      expect(find.byIcon(Icons.check_circle), findsNothing);

      // The subscription path routes through the same callback too.
      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('subs-alpha'));
      await tester.pumpAndSettle();
      expect(picks, hasLength(2));
      expect(picks[1].$1.id, 'sub-1');
      expect(picks[1].$2.tag, 'subs-alpha');
      expect(reloaded.getProfile('sub-1')!.selectedServer, '');
    },
  );

  testWidgets(
    'a ?serverDescription tag renders the clean title, decoded description and a right-aligned protocol subtitle',
    (WidgetTester tester) async {
      final List<ProfileServer> delayTargets = <ProfileServer>[];
      await seedDescribedSubscription();
      await pumpBareView(
        tester,
        onServerDelayTest: (Profile profile, ProfileServer server) async {
          delayTargets.add(server);
        },
      );

      // The collapsed header label carries only the DISPLAY tag.
      expect(find.text('Название - 2 servers'), findsOneWidget);
      expect(find.textContaining('?serverDescription='), findsNothing);

      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();

      // The row shows the clean name, the decoded description and the
      // protocol - never the raw marker/Base64.
      expect(find.text('Название'), findsOneWidget);
      expect(find.text('Описание сервера'), findsOneWidget);
      expect(find.text('vless'), findsOneWidget);
      expect(find.text('trojan'), findsOneWidget);
      expect(find.textContaining('?serverDescription='), findsNothing);

      // Row structure of the described row: Expanded description + gap +
      // right subtitle Text.
      final Finder describedSubtitleRow = find.byWidgetPredicate(
        (Widget widget) =>
            widget is Row &&
            widget.children.length == 3 &&
            widget.children[0] is Expanded &&
            widget.children[1] is SizedBox &&
            widget.children[2] is Text,
      );
      expect(describedSubtitleRow, findsOneWidget);
      final Rect describedSubtitle = tester.getRect(describedSubtitleRow);
      final Rect description = tester.getRect(find.text('Описание сервера'));
      final Rect protocol = tester.getRect(find.text('vless'));
      // The description hugs the LEFT edge of the subtitle row and sits
      // horizontally left of the protocol...
      expect(description.left, closeTo(describedSubtitle.left, 2));
      expect(description.right, lessThan(protocol.left));
      // ... the protocol hugs the RIGHT edge: nothing renders right of it.
      expect(protocol.right, closeTo(describedSubtitle.right, 2));

      // The sibling WITHOUT a description shows only a gap + protocol
      // subtitle row, and the protocol is still flush right.
      final Finder plainSubtitleRow = find.byWidgetPredicate(
        (Widget widget) =>
            widget is Row &&
            widget.children.length == 2 &&
            widget.children[0] is Spacer &&
            widget.children[1] is Text,
      );
      expect(plainSubtitleRow, findsOneWidget);
      final Rect plainSubtitle = tester.getRect(plainSubtitleRow);
      final Rect plainProtocol = tester.getRect(find.text('trojan'));
      expect(plainProtocol.right, closeTo(plainSubtitle.right, 2));

      // Delay-key identity: the button - and the fired callback - key on
      // the RAW tag, not the display title.
      final Finder delayButton = find.byKey(
        ValueKey<String>('server-delay-sub-1-$_describedServerTag'),
      );
      expect(delayButton, findsOneWidget);
      await tester.tap(delayButton);
      await tester.pumpAndSettle();
      expect(delayTargets, hasLength(1));
      expect(delayTargets.single.tag, _describedServerTag);

      // Selection identity: the DEFAULT persistence still stores the RAW
      // tag - the display title is only what the label shows.
      await tester.tap(find.text('Название'));
      await tester.pumpAndSettle();
      expect(
        profiles.profiles
            .singleWhere((Profile profile) => profile.id == 'sub-1')
            .selectedServer,
        _describedServerTag,
      );
      final ProfileStore reloaded = ProfileStore(preferences: preferences);
      expect(reloaded.getProfile('sub-1')!.selectedServer, _describedServerTag);
      // The header label still shows the display tag of the stored pick.
      expect(find.text('Название - 2 servers'), findsOneWidget);
    },
  );

  testWidgets('empty state when no profile exists', (
    WidgetTester tester,
  ) async {
    await pumpPicker(tester);

    expect(find.byType(ServerSelectionView), findsOneWidget);
    expect(find.text('No servers to choose yet.'), findsOneWidget);
    expect(
      find.text('Add a config or subscription on the Profiles page.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.expand_more), findsNothing);
    expect(find.byIcon(Icons.circle_outlined), findsNothing);
  });

  testWidgets('profiles whose config offers no servers keep the empty state', (
    WidgetTester tester,
  ) async {
    await store.saveProfiles(<Profile>[
      Profile(
        id: 'hollow-1',
        name: 'Hollow',
        rawConfig: '{}',
        updatedAt: DateTime(2026, 1, 3),
      ),
      Profile(
        id: 'hollow-2',
        name: 'Malformed',
        rawConfig: 'not json',
        updatedAt: DateTime(2026, 1, 3),
      ),
    ]);
    profiles = ProfilesController(store: store);
    await profiles.load();
    await pumpPicker(tester);

    // Both profiles are skipped: title and hint still show, and none of the
    // profile names surface as groups.
    expect(find.text('No servers to choose yet.'), findsOneWidget);
    expect(
      find.text('Add a config or subscription on the Profiles page.'),
      findsOneWidget,
    );
    expect(find.text('Hollow'), findsNothing);
    expect(find.text('Malformed'), findsNothing);
  });

  testWidgets('a large subscription virtualizes its server rows', (
    WidgetTester tester,
  ) async {
    // ~500 selectable outbounds behind the standard generated profile
    // shape (the JSON is generated here - a 500-line literal would bury
    // the test). Tag sequence: node-0 .. node-499.
    const int nodeCount = 500;
    final StringBuffer selectorMembers = StringBuffer();
    final StringBuffer serverOutbounds = StringBuffer();
    for (int i = 0; i < nodeCount; i++) {
      if (i > 0) {
        selectorMembers.write(',');
        serverOutbounds.write(',');
      }
      selectorMembers.write('"node-$i"');
      serverOutbounds.write(
        '{"type":"vless","tag":"node-$i","server":"s$i.example","port":443}',
      );
    }
    final String hugeConfig =
        '{"outbounds":['
        '{"type":"selector","tag":"proxy","outbounds":[$selectorMembers]},'
        '$serverOutbounds,'
        '{"type":"direct","tag":"direct"}],'
        '"route":{"final":"proxy"}}';

    await store.saveProfiles(<Profile>[
      Profile(
        id: 'big-sub',
        name: 'BigSub',
        remoteUrl: 'https://example.com/big.json',
        rawConfig: hugeConfig,
        updatedAt: DateTime(2026, 1, 1),
      ),
    ]);
    profiles = ProfilesController(store: store);
    await profiles.load();
    await pumpPicker(tester);

    // Expand the only card. The first row builds into the visible window;
    // the last one is far outside it and cannot have been built.
    await tester.tap(find.text('BigSub'));
    await tester.pumpAndSettle();
    expect(find.text('node-0'), findsOneWidget);
    expect(find.text('node-499'), findsNothing);

    // Group headers and rows share ONE CustomScrollView / SliverList. Far
    // fewer ListTiles than the 500 members are built: only the visible
    // window plus cache extent; there is no nested ListView.
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byType(ListView), findsNothing);
    final int builtListTiles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .length;
    expect(builtListTiles, lessThan(60));
    expect(builtListTiles, greaterThan(1));

    // Scroll the one outer viewport to its end. The late row becomes visible
    // and early rows are disposed while the built count remains bounded.
    await tester.scrollUntilVisible(
      find.text('node-499'),
      800,
      scrollable: find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
      maxScrolls: 100,
    );

    // The late row is now visible, the early rows are disposed out of the
    // viewport's cache extent, and the built count is STILL bounded even
    // after the scrolled rebuild.
    expect(find.text('node-499'), findsOneWidget);
    expect(find.text('node-0'), findsNothing);
    expect(find.text('node-1'), findsNothing);
    expect(
      tester.widgetList<ListTile>(find.byType(ListTile)).length,
      lessThan(60),
    );
  });

  testWidgets(
    'a small group renders every row inline without an inner ListView',
    (WidgetTester tester) async {
      await seedBoth();
      await pumpPicker(tester);

      // Expand the 2-row Ungrouped card: both rows are siblings in the same
      // outer SliverList, with no nested ListView or scrollbar.
      await tester.tap(find.text('Ungrouped'));
      await tester.pumpAndSettle();
      expect(find.text('plain-solo'), findsOneWidget);
      expect(find.text('plain-second'), findsOneWidget);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.byType(ListView), findsNothing);
    },
  );

  testWidgets('no callback keeps every header free of update buttons', (
    WidgetTester tester,
  ) async {
    await seedBoth();
    await pumpBareView(tester);

    // Standalone (GroupsPage-style) usage: no Icons.sync anywhere - not
    // on the subscription header, not on the Ungrouped header.
    expect(find.byIcon(Icons.sync), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('subscription-update-sub-1')),
      findsNothing,
    );
  });

  testWidgets(
    'a supplied update callback shows the sync button on subscription headers only and fires with the profile',
    (WidgetTester tester) async {
      await seedBoth();
      final List<Profile> updated = <Profile>[];
      await pumpBareView(
        tester,
        onSubscriptionUpdate: (Profile profile) async {
          updated.add(profile);
        },
      );

      // Exactly one sync button (subscription header); keyed per profile
      // id; it carries the localized "Update subscription" tooltip.
      expect(find.byIcon(Icons.sync), findsOneWidget);
      final Finder syncButton = find.byKey(
        const ValueKey<String>('subscription-update-sub-1'),
      );
      expect(syncButton, findsOneWidget);
      expect(find.byTooltip('Update subscription'), findsOneWidget);

      // Tapping the sync button does NOT expand the subscription card...
      await tester.tap(syncButton);
      await tester.pumpAndSettle();
      expect(find.text('subs-alpha'), findsNothing);
      expect(find.text('subs-beta'), findsNothing);

      // ... it fires the callback with the tapped header's profile.
      expect(updated, hasLength(1));
      expect(updated.single.id, 'sub-1');

      // Expansion still works through the rest of the header.
      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();
      expect(find.text('subs-alpha'), findsOneWidget);
      expect(find.text('subs-beta'), findsOneWidget);
      // The expansion fired nothing extra.
      expect(updated, hasLength(1));
    },
  );

  testWidgets(
    'per-subscription sort menu reorders only its own rows by display name',
    (WidgetTester tester) async {
      await store.saveProfiles(<Profile>[
        Profile(
          id: 'sub-1',
          name: 'NetSub',
          remoteUrl: 'https://example.com/sub.json',
          rawConfig: _sortableConfig,
          updatedAt: DateTime(2026, 1, 1),
        ),
        Profile(
          id: 'sub-2',
          name: 'OtherSub',
          remoteUrl: 'https://example.com/sub2.json',
          rawConfig: _sortableConfigOther,
          updatedAt: DateTime(2026, 1, 2),
        ),
        Profile(
          id: 'plain-1',
          name: 'Local config',
          rawConfig: _ordinaryConfig,
          updatedAt: DateTime(2026, 1, 3),
        ),
      ]);
      profiles = ProfilesController(store: store);
      await profiles.load();
      await pumpBareView(tester);

      // Both subscriptions start collapsed; expand each one.
      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OtherSub'));
      await tester.pumpAndSettle();

      void expectRenderedOrder(String first, String second, String third) {
        final double firstY = tester.getTopLeft(find.text(first)).dy;
        final double secondY = tester.getTopLeft(find.text(second)).dy;
        final double thirdY = tester.getTopLeft(find.text(third)).dy;
        expect(firstY, lessThan(secondY));
        expect(secondY, lessThan(thirdY));
      }

      // Default origin mode renders provider order on both subscriptions.
      expectRenderedOrder('zeta', 'alpha', 'mike');
      expectRenderedOrder('zulu2', 'alpha2', 'mike2');

      // The sort menu exists once per subscription card - never on the
      // Ungrouped card.
      expect(find.byTooltip('Sort servers'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey<String>('subscription-sort-sub-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('subscription-sort-plain-1')),
        findsNothing,
      );

      final Finder sortButton = find.byKey(
        const ValueKey<String>('subscription-sort-sub-1'),
      );
      await tester.tap(sortButton);
      await tester.pumpAndSettle();

      // Three entries, provider order checked by default.
      expect(find.text('Provider order'), findsOneWidget);
      expect(find.text('By ping'), findsOneWidget);
      expect(find.text('By name'), findsOneWidget);
      ServerSortMode checkedMode() {
        return tester
            .widget<CheckedPopupMenuItem<ServerSortMode>>(
              find.byWidgetPredicate(
                (Widget widget) =>
                    widget is CheckedPopupMenuItem<ServerSortMode> &&
                    widget.checked,
              ),
            )
            .value!;
      }

      expect(checkedMode(), ServerSortMode.origin);

      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<ServerSortMode>, 'By name'),
      );
      await tester.pumpAndSettle();

      // sub-1's rows follow display-name order; the sibling subscription
      // keeps provider order.
      expectRenderedOrder('alpha', 'mike', 'zeta');
      expectRenderedOrder('zulu2', 'alpha2', 'mike2');

      // The menu reopens with the selected mode marked, and switching back
      // restores provider order.
      await tester.tap(sortButton);
      await tester.pumpAndSettle();
      expect(checkedMode(), ServerSortMode.name);
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<ServerSortMode>,
          'Provider order',
        ),
      );
      await tester.pumpAndSettle();
      expectRenderedOrder('zeta', 'alpha', 'mike');
    },
  );

  testWidgets(
    'per-subscription ping sort moves measured rows first and keeps unmeasured ones after them',
    (WidgetTester tester) async {
      await store.saveProfiles(<Profile>[
        Profile(
          id: 'sub-1',
          name: 'NetSub',
          remoteUrl: 'https://example.com/sub.json',
          rawConfig: _sortableConfig,
          updatedAt: DateTime(2026, 1, 1),
        ),
      ]);
      profiles = ProfilesController(store: store);
      await profiles.load();
      await pumpBareView(
        tester,
        delayResults: <String, DelayResult>{
          'zeta': const DelayResult(success: true, delayMs: 400),
          'alpha': const DelayResult(success: true, delayMs: 25),
          'mike': const DelayResult(success: true, delayMs: 100),
        },
      );

      await tester.tap(find.text('NetSub'));
      await tester.pumpAndSettle();

      void expectRenderedOrder(String first, String second, String third) {
        final double firstY = tester.getTopLeft(find.text(first)).dy;
        final double secondY = tester.getTopLeft(find.text(second)).dy;
        final double thirdY = tester.getTopLeft(find.text(third)).dy;
        expect(firstY, lessThan(secondY));
        expect(secondY, lessThan(thirdY));
      }

      // Measurements alone never reorder: origin stays the default.
      expectRenderedOrder('zeta', 'alpha', 'mike');

      await tester.tap(
        find.byKey(const ValueKey<String>('subscription-sort-sub-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<ServerSortMode>, 'By ping'),
      );
      await tester.pumpAndSettle();

      // Fastest first: alpha (25), mike (100), zeta (400).
      expectRenderedOrder('alpha', 'mike', 'zeta');
    },
  );
}
