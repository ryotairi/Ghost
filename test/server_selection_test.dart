// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the per-profile server selection feature.
//
// Coverage: the Profile.selectedServer field (legacy load, JSON
// round-trip, copyWith/clear), ProfilesController.selectServer (persistence,
// active id, notify-once, unknown/blank no-ops via mock SharedPreferences),
// the pure config helpers serversFromConfig, ensureSelectedServer and
// selectorTagForSelected (lib/backend/server_selection.dart), the
// display-only tag helpers serverDisplayTag/serverDescriptionOf
// (?serverDescription= splitting and strict Base64/Base64URL decoding), and
// the injection integration: a REFERENCED profile's selected selector default
// survives the ghost-prof retagging of injectRouteProfileOutbounds
// (lib/backend/config_merge.dart).
//
// The config helpers operate on hand-written JSON strings shaped like the
// app's two config forms: the standard generated profile (a `proxy`
// selector listing every concrete server, `route.final` = "proxy") and
// custom full configs (concrete entries, optionally no selector).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';
import 'package:ghost_proxy/backend/server_selection.dart';
import 'package:ghost_proxy/backend/subscription_info.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Standard generated-profile shape: a `proxy` selector listing its members
/// (the second is a `trojan`, the third an `endpoints` wireguard), the
/// concrete outbounds, a pseudo `direct`, and `route.final` = "proxy".
const String _generatedShape = '''
{
  "outbounds": [
    {"type": "selector", "tag": "proxy", "outbounds": ["alpha-node", "beta-node", "delta-wg"]},
    {"type": "vless", "tag": "alpha-node", "server": "a.example", "port": 443},
    {"type": "trojan", "tag": "beta-node", "server": "b.example", "port": 8443},
    {"type": "direct", "tag": "direct"}
  ],
  "endpoints": [
    {"type": "wireguard", "tag": "delta-wg", "address": "10.0.0.1/32"}
  ],
  "route": {"final": "proxy"}
}
''';

/// A custom full config: a lone selector named by `route.final` (no
/// `proxy` selector).
const String _finalSelectorShape = '''
{
  "outbounds": [
    {"type": "selector", "tag": "picks", "outbounds": ["alpha-node", "beta-node"]},
    {"type": "vless", "tag": "alpha-node", "server": "a.example", "port": 443},
    {"type": "trojan", "tag": "beta-node", "server": "b.example", "port": 8443}
  ],
  "route": {"final": "picks"}
}
''';

/// The source profile used by the injection-retagging integration test: the
/// generated profile shape (selector `proxy`, members alpha/beta, no
/// explicit default key).
const String _sourceRawConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
    '{"type":"vless","tag":"alpha-node","server":"a.example","port":443},'
    '{"type":"trojan","tag":"beta-node","server":"b.example","port":8443}],'
    '"route":{"final":"proxy"}}';

/// The ACTIVE profile used by the injection-retagging integration test.
const String _activeRawConfig =
    '{"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}';

Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// Finds the first outbound entry tagged [tag] inside [json0].
Map<String, Object?> _outbound(String json0, String tag) {
  return Map<String, Object?>.from(
    (_decode(json0)['outbounds']! as List)
        .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
        .firstWhere((Map<String, Object?> entry) => entry['tag'] == tag),
  );
}

Profile _profile({String selectedServer = '', DateTime? updatedAt}) {
  return Profile(
    id: 'p-1',
    name: 'name',
    rawConfig: '{}',
    updatedAt: updatedAt ?? DateTime(2024, 1, 2),
    selectedServer: selectedServer,
  );
}

/// [encoded] re-encoded as unpadded Base64URL: `+`/`/` become `-`/`_` and
/// trailing `=` padding is stripped - the payload shape a link can carry
/// when its author skipped the padding.
String _base64UrlUnpadded(String encoded) {
  return encoded.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Profile.selectedServer', () {
    test('defaults to empty (no explicit pick)', () {
      expect(_profile().selectedServer, '');
    });

    test('legacy/missing and non-string stored values fall back to empty', () {
      final Profile legacy = Profile.fromJson(<String, Object?>{
        'id': 'p-1',
        'name': 'name',
        'rawConfig': '{}',
        'updatedAt': '2024-01-02T00:00:00.000',
      });
      expect(legacy.selectedServer, '');
      final Profile garbage = Profile.fromJson(<String, Object?>{
        'id': 'p-1',
        'name': 'name',
        'rawConfig': '{}',
        'updatedAt': '2024-01-02T00:00:00.000',
        'selectedServer': 42,
      });
      expect(garbage.selectedServer, '');
    });

    test('toJson/fromJson round-trips a stored selection', () {
      final Profile back = Profile.fromJson(
        _profile(selectedServer: 'beta-node').toJson(),
      );
      expect(back.selectedServer, 'beta-node');
    });

    test('copyWith replaces the selection', () {
      expect(
        _profile(selectedServer: 'a')
            .copyWith(selectedServer: 'b')
            .selectedServer,
        'b',
      );
    });

    test('copyWith(selectedServer: \'\') clears it', () {
      expect(
        _profile(selectedServer: 'a')
            .copyWith(selectedServer: '')
            .selectedServer,
        '',
      );
    });

    test('copyWith without the argument keeps the selection', () {
      expect(
        _profile(selectedServer: 'a').copyWith(name: 'renamed').selectedServer,
        'a',
      );
    });
  });

  group('Profile subscription metadata', () {
    Profile profileWith({SubscriptionInfo? subscription, bool? sendHwid}) {
      return Profile(
        id: 'p-1',
        name: 'name',
        rawConfig: '{}',
        updatedAt: DateTime(2024, 1, 2),
        subscription: subscription ?? SubscriptionInfo.none,
        sendHwid: sendHwid ?? true,
      );
    }

    test('defaults: SubscriptionInfo.none and sendHwid true', () {
      final Profile profile = _profile();
      expect(profile.subscription.isEmpty, isTrue);
      expect(identical(profile.subscription, SubscriptionInfo.none), isTrue);
      expect(profile.sendHwid, isTrue);
    });

    test('legacy JSON without the new keys loads with the defaults', () {
      final Profile legacy = Profile.fromJson(<String, Object?>{
        'id': 'p-1',
        'name': 'name',
        'rawConfig': '{}',
        'updatedAt': '2024-01-02T00:00:00.000',
      });
      expect(legacy.subscription.isEmpty, isTrue);
      expect(legacy.sendHwid, isTrue);
    });

    test('corrupt non-map subscription and non-bool sendHwid fall back defensively', () {
      final Profile garbage = Profile.fromJson(<String, Object?>{
        'id': 'p-1',
        'name': 'name',
        'rawConfig': '{}',
        'updatedAt': '2024-01-02T00:00:00.000',
        'subscription': 'garbage',
        'sendHwid': 'not-a-bool',
      });
      expect(garbage.subscription.isEmpty, isTrue);
      expect(garbage.sendHwid, isTrue);
    });

    test('toJson omits subscription when empty but always stores sendHwid', () {
      final Map<String, Object?> without = _profile().toJson();
      expect(without.containsKey('subscription'), isFalse);
      expect(without['sendHwid'], isTrue);
      final Map<String, Object?> toggled = profileWith(sendHwid: false)
          .toJson();
      expect(toggled['sendHwid'], isFalse);
      expect(toggled.containsKey('subscription'), isFalse);
    });

    test('round-trip preserves subscription and sendHwid', () {
      final Profile original = profileWith(
        subscription: const SubscriptionInfo(
          upload: 10,
          download: 20,
          total: 100,
          portalUrl: 'https://portal.example',
        ),
        sendHwid: false,
      );
      final Profile back = Profile.fromJson(original.toJson());
      expect(back.subscription.upload, 10);
      expect(back.subscription.download, 20);
      expect(back.subscription.total, 100);
      expect(back.subscription.portalUrl, 'https://portal.example');
      expect(back.sendHwid, isFalse);
    });

    test('copyWith(subscription:) replaces and none clears', () {
      final Profile withInfo = _profile().copyWith(
        subscription: const SubscriptionInfo(upload: 10),
      );
      expect(withInfo.subscription.upload, 10);
      // SubscriptionInfo.none passed explicitly clears.
      expect(
        withInfo
            .copyWith(subscription: SubscriptionInfo.none)
            .subscription
            .isEmpty,
        isTrue,
      );
      // Omitted keeps.
      expect(withInfo.copyWith(name: 'renamed').subscription.upload, 10);
    });

    test('copyWith(sendHwid:) toggles and keeps', () {
      expect(_profile().copyWith(sendHwid: false).sendHwid, isFalse);
      expect(
        profileWith(sendHwid: false).copyWith(sendHwid: true).sendHwid,
        isTrue,
      );
      expect(
        profileWith(sendHwid: false).copyWith(name: 'x').sendHwid,
        isFalse,
      );
    });
  });

  group('ProfilesController.selectServer', () {
    test(
      'stores a trimmed selection, makes the profile active, and persists both',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final SharedPreferences preferences =
            await SharedPreferences.getInstance();
        final ProfileStore store = ProfileStore(preferences: preferences);
        final ProfilesController controller = ProfilesController(store: store);
        await controller.load();
        await controller.addProfile(name: 'first', rawConfig: '{}');
        await Future<void>.delayed(const Duration(milliseconds: 2));
        final Profile second = await controller.addProfile(
          name: 'second',
          rawConfig: '{}',
        );
        // The first add made ITS profile active; the second stayed passive.
        expect(controller.activeProfileId, isNot(second.id));

        int notifies = 0;
        controller.addListener(() => notifies++);

        // A padded tag is stored trimmed.
        await controller.selectServer(second.id, ' beta-node ');

        expect(
          controller.profiles
              .singleWhere((Profile profile) => profile.id == second.id)
              .selectedServer,
          'beta-node',
        );
        expect(
          controller.profiles
              .singleWhere((Profile profile) => profile.id != second.id)
              .selectedServer,
          '',
        );
        expect(controller.activeProfileId, second.id);
        // Exactly one notification, after the in-memory state is updated.
        expect(notifies, 1);
        // Both the profile list and the active id are persisted.
        expect(store.getProfile(second.id)!.selectedServer, 'beta-node');
        expect(store.loadActiveProfileId(), second.id);
      },
    );

    test('an unknown profile id is a no-op', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final ProfileStore store = ProfileStore(preferences: preferences);
      final ProfilesController controller = ProfilesController(store: store);
      await controller.load();
      final Profile profile = await controller.addProfile(
        name: 'only',
        rawConfig: '{}',
      );

      int notifies = 0;
      controller.addListener(() => notifies++);

      await controller.selectServer('missing-id', 'beta-node');

      expect(controller.activeProfileId, profile.id);
      expect(controller.profiles.single.selectedServer, '');
      expect(store.loadActiveProfileId(), profile.id);
      expect(notifies, 0);
    });

    test('an empty/blank server tag is a no-op', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final ProfileStore store = ProfileStore(preferences: preferences);
      final ProfilesController controller = ProfilesController(store: store);
      await controller.load();
      final Profile profile = await controller.addProfile(
        name: 'only',
        rawConfig: '{}',
      );

      int notifies = 0;
      controller.addListener(() => notifies++);

      // Neither the empty tag nor a blank one stores anything, notifies,
      // or changes the persisted state.
      await controller.selectServer(profile.id, '');
      await controller.selectServer(profile.id, '   ');

      expect(controller.profiles.single.selectedServer, '');
      expect(controller.activeProfileId, profile.id);
      expect(notifies, 0);
      expect(store.loadProfiles().single.selectedServer, '');
      expect(store.loadActiveProfileId(), profile.id);
    });
  });

  group('serversFromConfig', () {
    test('offers the proxy selector members in order, endpoints included, pseudo types excluded', () {
      final List<ProfileServer> servers = serversFromConfig(_generatedShape);
      expect(
        servers.map((ProfileServer server) => (server.tag, server.type)),
        <(String, String)>[
          ('alpha-node', 'vless'),
          ('beta-node', 'trojan'),
          ('delta-wg', 'wireguard'),
        ],
      );
    });

    test('falls back to the selector route.final names', () {
      final List<ProfileServer> servers = serversFromConfig(
        _finalSelectorShape,
      );
      expect(servers.map((ProfileServer server) => server.tag), <String>[
        'alpha-node',
        'beta-node',
      ]);
    });

    test(
      'a custom config without any selector offers all concrete entries',
      () {
        const String custom =
            '{"outbounds":['
            '{"type":"vless","tag":"solo-node","server":"a.example"},'
            '{"type":"dns","tag":"dns-in"}],'
            '"endpoints":[{"type":"wireguard","tag":"wg-node"}],'
            '"route":{"final":"solo-node"}}';
        expect(
          serversFromConfig(custom)
              .map((ProfileServer server) => (server.tag, server.type)),
          <(String, String)>[('solo-node', 'vless'), ('wg-node', 'wireguard')],
        );
      },
    );

    test('excludes envelope and pseudo types everywhere', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["group-a","reject-node","block-node","real-node"]},'
          '{"type":"urltest","tag":"group-a","outbounds":["real-node"]},'
          '{"type":"reject","tag":"reject-node"},'
          '{"type":"block","tag":"block-node"},'
          '{"type":"vless","tag":"real-node","server":"a.example"}],'
          '"route":{"final":"proxy"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['real-node'],
      );
    });

    test('offers the selector route.final actually enters through', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"selector","tag":"picks","outbounds":["beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
          '"route":{"final":"picks"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['beta-node'],
      );
    });

    test('limiter wrappers are offered after the selector members', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['alpha-node', 'bw'],
      );
    });

    test('tags ending with -hidden are never offered', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","alpha-hidden","bw-hidden"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"vless","tag":"alpha-hidden","server":"h.example"},'
          '{"type":"bandwidth-limiter","tag":"bw-hidden","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['alpha-node', 'bw'],
      );
    });

    test('members not resolving to a concrete entry are skipped', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["gone-node","alpha-node","direct"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"}],'
          '"route":{"final":"proxy"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['alpha-node'],
      );
    });

    test('a repeated member appears once', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","alpha-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"}],'
          '"route":{"final":"proxy"}}';
      expect(
        serversFromConfig(config).map((ProfileServer server) => server.tag),
        <String>['alpha-node'],
      );
    });

    test('malformed or non-object input yields an empty list', () {
      expect(serversFromConfig('not json'), isEmpty);
      expect(serversFromConfig('[{"type":"vless"}]'), isEmpty);
      expect(serversFromConfig('"just a string"'), isEmpty);
      expect(serversFromConfig('{"route":{"final":"proxy"}}'), isEmpty);
    });

    test(
      'an empty selection surface never throws on a selector without members',
      () {
        const String config =
            '{"outbounds":['
            '{"type":"selector","tag":"proxy","outbounds":["gone-node"]},'
            '{"type":"vless","tag":"alpha-node","server":"a.example"}],'
            '"route":{"final":"proxy"}}';
        expect(serversFromConfig(config), isEmpty);
      },
    );
  });

  group('server display helpers', () {
    test('tags without a marker pass through verbatim with no description', () {
      expect(serverDisplayTag('alpha-node'), 'alpha-node');
      expect(serverDisplayTag(''), '');
      expect(serverDescriptionOf('alpha-node'), isNull);
      expect(serverDescriptionOf(''), isNull);
    });

    test('ordinary Base64 with a Cyrillic payload decodes', () {
      final String payload = base64.encode(utf8.encode('Описание сервера'));
      final String tag = 'Название?serverDescription=$payload';
      expect(serverDisplayTag(tag), 'Название');
      expect(serverDescriptionOf(tag), 'Описание сервера');
    });

    test('unpadded Base64URL decodes like standard Base64', () {
      final String payload = _base64UrlUnpadded(
        base64.encode(utf8.encode('Описание сервера')),
      );
      final String tag = 'Node-1?serverDescription=$payload';
      expect(serverDisplayTag(tag), 'Node-1');
      expect(serverDescriptionOf(tag), 'Описание сервера');
    });

    test('the payload is cut at the first ampersand', () {
      final String payload = base64.encode(utf8.encode('Описание'));
      final String tag = 'Название?serverDescription=$payload&other=1';
      expect(serverDisplayTag(tag), 'Название');
      expect(serverDescriptionOf(tag), 'Описание');
    });

    test('empty payloads yield no description', () {
      expect(serverDescriptionOf('Название?serverDescription='), isNull);
      expect(serverDescriptionOf('Название?serverDescription=   '), isNull);
      expect(
        serverDescriptionOf('Название?serverDescription=&other=1'),
        isNull,
      );
      // The bare-name display transform still applies to marker tags.
      expect(serverDisplayTag('Название?serverDescription='), 'Название');
    });

    test('invalid payloads yield no description and never throw', () {
      // Length % 4 == 1, with and without (unstrip-able) padding.
      expect(serverDescriptionOf('N?serverDescription=A'), isNull);
      expect(serverDescriptionOf('N?serverDescription=AAAAA'), isNull);
      expect(serverDescriptionOf('N?serverDescription=AAAAA='), isNull);
      // Characters outside both Base64 alphabets.
      expect(serverDescriptionOf('N?serverDescription=Not!Base64@'), isNull);
      // A mid-string "=" is not strip-able padding.
      expect(serverDescriptionOf('N?serverDescription=AB=C'), isNull);
      // Valid Base64 whose bytes are not well-formed UTF-8.
      expect(
        serverDescriptionOf(
          'N?serverDescription=${base64.encode(const <int>[0xFF, 0xFE, 0xFB])}',
        ),
        isNull,
      );
    });

    test('only the FIRST marker splits the name from the payload', () {
      final String payload = base64.encode(utf8.encode('Описание'));
      final String tag = 'Node?meta=1?serverDescription=$payload';
      expect(serverDisplayTag(tag), 'Node?meta=1');
      expect(serverDescriptionOf(tag), 'Описание');
      // A second marker lives inside the FIRST payload: its bytes are not
      // valid Base64, so there is no description but the name still cuts
      // only at the first marker.
      const String doubleMarker = 'A?serverDescription=x?serverDescription=y';
      expect(serverDisplayTag(doubleMarker), 'A');
      expect(serverDescriptionOf(doubleMarker), isNull);
    });
  });

  group('effectiveServerTag', () {
    test('prefers a persisted offered selection', () {
      expect(effectiveServerTag(_generatedShape, 'beta-node'), 'beta-node');
    });

    test('follows a concrete route.final over an unused proxy default', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"],"default":"alpha-node"},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
          '"route":{"final":"beta-node"}}';
      expect(effectiveServerTag(config, ''), 'beta-node');
    });

    test('follows the selector route.final names', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"selector","tag":"picks","outbounds":["beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
          '"route":{"final":"picks"}}';
      expect(effectiveServerTag(config, ''), 'beta-node');
    });

    test('shows the limiter wrapper for a concrete inner hop', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"alpha-node"}}],'
          '"route":{"final":"bw"}}';
      expect(effectiveServerTag(config, ''), 'bw');
    });
  });

  group('ensureSelectedServer', () {
    test(
      'overrides the proxy selector default, preserving members and other data',
      () {
        final String merged = ensureSelectedServer(
          _generatedShape,
          selectedServer: 'beta-node',
        );
        expect(merged, isNot(equals(_generatedShape)));
        // Pretty-printed like every merge helper.
        expect(merged, contains('\n'));
        final Map<String, Object?> proxy = _outbound(merged, 'proxy');
        expect(proxy['default'], 'beta-node');
        expect(proxy['outbounds'], <Object?>[
          'alpha-node',
          'beta-node',
          'delta-wg',
        ]);
        // route.final and everything else untouched.
        expect((_decode(merged)['route']! as Map)['final'], 'proxy');
        expect(
          _outbound(merged, 'alpha-node'),
          _outbound(_generatedShape, 'alpha-node'),
        );
        expect(
          _outbound(merged, 'beta-node'),
          _outbound(_generatedShape, 'beta-node'),
        );
      },
    );

    test('adds a default when the selector had none', () {
      final Map<String, Object?> proxy = _outbound(
        ensureSelectedServer(_generatedShape, selectedServer: 'delta-wg'),
        'proxy',
      );
      // The endpoint member is selectable too.
      expect(proxy['default'], 'delta-wg');
    });

    test('is a byte-identical no-op on already-selected and re-run input', () {
      final String once = ensureSelectedServer(
        _generatedShape,
        selectedServer: 'beta-node',
      );
      final String twice = ensureSelectedServer(
        once,
        selectedServer: 'beta-node',
      );
      expect(twice, once);

      // A config that already carries the selection is handed back
      // VERBATIM (the same string, not a re-encode).
      final Map<String, Object?> decoded = _decode(_generatedShape);
      final List<Object?> outbounds = decoded['outbounds']! as List;
      outbounds[0] = (Map<String, Object?>.from(outbounds[0]! as Map)
        ..['default'] = 'beta-node');
      final String preSelected = const JsonEncoder.withIndent('  ')
          .convert(decoded);
      expect(
        ensureSelectedServer(preSelected, selectedServer: 'beta-node'),
        preSelected,
      );
    });

    test(
      'writes the default of the selector route.final names, not final itself',
      () {
        final String merged = ensureSelectedServer(
          _finalSelectorShape,
          selectedServer: 'beta-node',
        );
        expect(_outbound(merged, 'picks')['default'], 'beta-node');
        expect((_decode(merged)['route']! as Map)['final'], 'picks');
        expect(_outbound(merged, 'picks')['outbounds'], <Object?>[
          'alpha-node',
          'beta-node',
        ]);
      },
    );

    test('a stale proxy tag never rewrites anything (verbatim)', () {
      expect(
        ensureSelectedServer(_generatedShape, selectedServer: 'gone-node'),
        _generatedShape,
      );
    });

    test('an envelope/pseudo tag is not selectable (verbatim)', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","direct"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"proxy"}}';
      // 'direct' is listed by the selector but not a concrete selectable
      // leaf: the selection is stale, the input is returned verbatim.
      expect(ensureSelectedServer(config, selectedServer: 'direct'), config);
    });

    test('points route.final at a concrete entry of a custom config', () {
      const String custom =
          '{"outbounds":['
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
          '"route":{"final":"alpha-node"}}';
      final String merged = ensureSelectedServer(
        custom,
        selectedServer: 'beta-node',
      );
      expect((_decode(merged)['route']! as Map)['final'], 'beta-node');
      expect((_decode(merged)['outbounds']! as List).length, 2);
      expect(merged, contains('\n'));
      // Idempotent.
      expect(ensureSelectedServer(merged, selectedServer: 'beta-node'), merged);
    });

    test('creates route when a route-less config selects a concrete entry', () {
      const String custom =
          '{"outbounds":[{"type":"vless","tag":"alpha-node","server":"a.example"}]}';
      final String merged = ensureSelectedServer(
        custom,
        selectedServer: 'alpha-node',
      );
      expect((_decode(merged)['route']! as Map)['final'], 'alpha-node');
      expect(_outbound(merged, 'alpha-node')['server'], 'a.example');
    });

    test('an already-correct route.final is a byte-identical no-op', () {
      const String custom =
          '{"outbounds":[{"type":"vless","tag":"alpha-node"}],"route":{"final":"alpha-node"}}';
      expect(
        ensureSelectedServer(custom, selectedServer: 'alpha-node'),
        custom,
      );
    });

    test('a limiter chain keeps route.final and rewires its innermost hop', () {
      const String custom =
          '{"outbounds":['
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"vless","tag":"beta-node","server":"b.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"alpha-node"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';
      final String merged = ensureSelectedServer(
        custom,
        selectedServer: 'beta-node',
      );
      final Map<String, Object?> config = _decode(merged);
      expect((config['route']! as Map)['final'], 'bw');
      expect(_outbound(merged, 'bw')['route'], <String, Object?>{
        'final': 'beta-node',
      });
      // Idempotent.
      expect(ensureSelectedServer(merged, selectedServer: 'beta-node'), merged);
    });

    test('an already-correct innermost limiter hop is a no-op', () {
      const String custom =
          '{"outbounds":['
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"rate-limiter","tag":"rl","strategy":"global","route":{"final":"alpha-node"}}],'
          '"route":{"final":"rl"}}';
      expect(
        ensureSelectedServer(custom, selectedServer: 'alpha-node'),
        custom,
      );
    });

    test('selecting a limiter wrapper repoints route.final at it', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"rate-limiter","tag":"rl","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';

      final String merged = ensureSelectedServer(
        generated,
        selectedServer: 'rl',
      );
      final Map<String, Object?> config = _decode(merged);
      expect((config['route']! as Map)['final'], 'rl');
      // The wrapper chain itself is untouched and the proxy selector keeps
      // its members.
      expect(_outbound(merged, 'rl')['route'], <String, Object?>{
        'final': 'proxy',
      });
      expect(_outbound(merged, 'proxy')['outbounds'], <Object?>['alpha-node']);
      // Idempotent.
      expect(ensureSelectedServer(merged, selectedServer: 'rl'), merged);
    });

    test('a proxy selection under a limiter goes into the proxy selector', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';

      final String merged = ensureSelectedServer(
        generated,
        selectedServer: 'beta-node',
      );
      final Map<String, Object?> config = _decode(merged);
      // route.final keeps the limiter; the choice is the selector default.
      expect((config['route']! as Map)['final'], 'bw');
      expect(_outbound(merged, 'proxy')['default'], 'beta-node');
      expect(_outbound(merged, 'bw')['route'], <String, Object?>{
        'final': 'proxy',
      });
    });

    test(
      'a preserved concrete route.final is retargeted, not the selector',
      () {
        const String generated =
            '{"outbounds":['
            '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
            '{"type":"vless","tag":"alpha-node","server":"a.example"},'
            '{"type":"trojan","tag":"beta-node","server":"b.example"},'
            '{"type":"direct","tag":"direct"}],'
            '"route":{"final":"alpha-node"}}';

        final String merged = ensureSelectedServer(
          generated,
          selectedServer: 'beta-node',
        );
        expect((_decode(merged)['route']! as Map)['final'], 'beta-node');
        // The proxy selector is not on the traffic path, so its default stays
        // untouched and the live engine needs a config-carried route change.
        expect(_outbound(merged, 'proxy')['default'], isNull);
        expect(selectorTagForSelected(generated, 'beta-node'), isNull);
        expect(
          ensureSelectedServer(merged, selectedServer: 'beta-node'),
          merged,
        );
      },
    );

    test('a concrete innermost limiter hop is rewired under the wrapper', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"alpha-node"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';

      final String merged = ensureSelectedServer(
        generated,
        selectedServer: 'beta-node',
      );
      final Map<String, Object?> config = _decode(merged);
      expect((config['route']! as Map)['final'], 'bw');
      expect(_outbound(merged, 'bw')['route'], <String, Object?>{
        'final': 'beta-node',
      });
      expect(_outbound(merged, 'proxy')['default'], isNull);
      expect(selectorTagForSelected(generated, 'beta-node'), isNull);
      expect(ensureSelectedServer(merged, selectedServer: 'beta-node'), merged);
    });

    test('a limiter chain ending at proxy is still a selector selection', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';

      expect(selectorTagForSelected(generated, 'beta-node'), 'proxy');
    });

    test('a -hidden tag is never selected (verbatim)', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","ghost-hidden"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"vless","tag":"ghost-hidden","server":"h.example"},'
          '{"type":"bandwidth-limiter","tag":"bw-hidden","strategy":"global","route":{"final":"proxy"}}],'
          '"route":{"final":"alpha-node"}}';

      expect(
        ensureSelectedServer(generated, selectedServer: 'ghost-hidden'),
        generated,
      );
      expect(
        ensureSelectedServer(generated, selectedServer: 'bw-hidden'),
        generated,
      );
    });

    test('empty/blank selections and malformed input are verbatim', () {
      expect(
        ensureSelectedServer(_generatedShape, selectedServer: ''),
        _generatedShape,
      );
      expect(
        ensureSelectedServer(_generatedShape, selectedServer: '   '),
        _generatedShape,
      );
      expect(
        ensureSelectedServer('not json', selectedServer: 'alpha'),
        'not json',
      );
      expect(ensureSelectedServer('[]', selectedServer: 'alpha'), '[]');
    });

    test('unsafe route and list shapes are user data: verbatim', () {
      expect(
        ensureSelectedServer(
          '{"outbounds":[{"type":"vless","tag":"alpha-node"}],"route":"garbage"}',
          selectedServer: 'alpha-node',
        ),
        '{"outbounds":[{"type":"vless","tag":"alpha-node"}],"route":"garbage"}',
      );
      expect(
        ensureSelectedServer(
          '{"outbounds":"garbage","route":{"final":"x"}}',
          selectedServer: 'alpha-node',
        ),
        '{"outbounds":"garbage","route":{"final":"x"}}',
      );
      expect(
        ensureSelectedServer(
          '{"outbounds":[{"type":"vless","tag":"alpha-node"}],"endpoints":"garbage"}',
          selectedServer: 'alpha-node',
        ),
        '{"outbounds":[{"type":"vless","tag":"alpha-node"}],"endpoints":"garbage"}',
      );
    });

    test(
      'route.final not naming a selector falls through to the direct retarget',
      () {
        // route.final names a selector that does NOT list the tag here; the
        // tag is still a concrete entry, so final is repointed at it.
        const String config =
            '{"outbounds":['
            '{"type":"selector","tag":"picks","outbounds":["alpha-node"]},'
            '{"type":"vless","tag":"alpha-node","server":"a.example"},'
            '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
            '"route":{"final":"picks"}}';
        final String merged = ensureSelectedServer(
          config,
          selectedServer: 'beta-node',
        );
        expect((_decode(merged)['route']! as Map)['final'], 'beta-node');
        // The untouched selector keeps shape: no default was added to it.
        expect(_outbound(merged, 'picks').containsKey('default'), isFalse);
      },
    );
  });

  group('selectorTagForSelected', () {
    test('resolves the proxy selector for the generated shape', () {
      expect(selectorTagForSelected(_generatedShape, 'beta-node'), 'proxy');
      // A padded tag is trimmed, like ensureSelectedServer does.
      expect(selectorTagForSelected(_generatedShape, ' beta-node '), 'proxy');
      // Any concrete member of the selector qualifies, endpoints included.
      expect(selectorTagForSelected(_generatedShape, 'delta-wg'), 'proxy');
    });

    test('resolves the selector route.final names when no proxy selector', () {
      expect(
        selectorTagForSelected(_finalSelectorShape, 'alpha-node'),
        'picks',
      );
      expect(selectorTagForSelected(_finalSelectorShape, 'beta-node'), 'picks');
    });

    test(
      'the selector route.final names wins over an unused proxy selector',
      () {
        // Generated shape with a second, route.final-named selector that also
        // contains the tag: the proxy selector is not on the traffic path, so
        // the live selector to update is the one route.final actually names.
        const String config =
            '{"outbounds":['
            '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
            '{"type":"selector","tag":"picks","outbounds":["beta-node"]},'
            '{"type":"vless","tag":"alpha-node","server":"a.example"},'
            '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
            '"route":{"final":"picks"}}';
        expect(selectorTagForSelected(config, 'beta-node'), 'picks');
      },
    );

    test('a custom route.final-to-leaf selection needs no API call (null)', () {
      // route.final points at the concrete leaf itself: the config already
      // carries the selection, mirroring ensureSelectedServer target 3.
      const String custom =
          '{"outbounds":['
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
          '"route":{"final":"alpha-node"}}';
      expect(selectorTagForSelected(custom, 'beta-node'), isNull);
    });

    test(
      'route.final naming a selector without the tag falls through (null)',
      () {
        // ensureSelectedServer would retarget route.final directly here; no
        // selector PUT applies to that shape.
        const String config =
            '{"outbounds":['
            '{"type":"selector","tag":"picks","outbounds":["alpha-node"]},'
            '{"type":"vless","tag":"alpha-node","server":"a.example"},'
            '{"type":"trojan","tag":"beta-node","server":"b.example"}],'
            '"route":{"final":"picks"}}';
        expect(selectorTagForSelected(config, 'beta-node'), isNull);
      },
    );

    test('empty/blank/stale/pseudo selections resolve to null', () {
      expect(selectorTagForSelected(_generatedShape, ''), isNull);
      expect(selectorTagForSelected(_generatedShape, '   '), isNull);
      // Stale: the tag is gone from the config.
      expect(selectorTagForSelected(_generatedShape, 'gone-node'), isNull);
      // Pseudo/envelope: 'direct' is listed by a selector but not concrete.
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node","direct"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"proxy"}}';
      expect(selectorTagForSelected(config, 'direct'), isNull);
    });

    test('malformed/non-object configs resolve to null', () {
      expect(selectorTagForSelected('not json', 'alpha-node'), isNull);
      expect(selectorTagForSelected('[{"type":"vless"}]', 'alpha'), isNull);
      expect(selectorTagForSelected('"just a string"', 'alpha'), isNull);
      expect(selectorTagForSelected(_generatedShape, ''), isNull);
    });

    test('a selector-only listing without a concrete entry is null', () {
      // The tag is listed but never backed by a concrete outbound/endpoint:
      // the leaf index misses it.
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["gone-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"}],'
          '"route":{"final":"proxy"}}';
      expect(selectorTagForSelected(config, 'gone-node'), isNull);
    });
  });

  group(
    'injectRouteProfileOutbounds honors the referenced profile selection',
    () {
      test('the selected selector default survives retagging', () async {
        final Profile active = Profile(
          id: 'act',
          name: 'active',
          rawConfig: _activeRawConfig,
          updatedAt: DateTime(2024, 1, 2),
        );
        final Profile selected = Profile(
          id: 'src',
          name: 'source',
          rawConfig: _sourceRawConfig,
          updatedAt: DateTime(2024, 1, 2),
          selectedServer: 'beta-node',
        );
        const List<RoutingRule> rules = <RoutingRule>[
          RoutingRule(
            enabled: true,
            name: 'via source',
            action: 'proxy',
            profileId: 'src',
          ),
        ];

        final (
          String config,
          Map<String, String> tags,
        ) = injectRouteProfileOutbounds(
          active.rawConfig,
          profiles: <Profile>[active, selected],
          activeProfileId: active.id,
          rules: rules,
        );

        expect(tags['src'], 'ghost-prof-src-proxy');
        final Map<String, Object?> injected = _outbound(config, tags['src']!);
        expect(injected['type'], 'selector');
        expect(injected['outbounds'], <Object?>[
          'ghost-prof-src-alpha-node',
          'ghost-prof-src-beta-node',
        ]);
        // The selected default was retagged along with every member: the
        // injection references the profile's CHOSEN server.
        expect(injected['default'], 'ghost-prof-src-beta-node');
      });

      test('a referenced profile without a selection keeps no default', () {
        final Profile active = Profile(
          id: 'act',
          name: 'active',
          rawConfig: _activeRawConfig,
          updatedAt: DateTime(2024, 1, 2),
        );
        final Profile unselected = Profile(
          id: 'src',
          name: 'source',
          rawConfig: _sourceRawConfig,
          updatedAt: DateTime(2024, 1, 2),
        );
        final (
          String config,
          Map<String, String> tags,
        ) = injectRouteProfileOutbounds(
          active.rawConfig,
          profiles: <Profile>[active, unselected],
          activeProfileId: active.id,
          rules: const <RoutingRule>[
            RoutingRule(
              enabled: true,
              name: 'via source',
              action: 'proxy',
              profileId: 'src',
            ),
          ],
        );
        expect(tags['src'], 'ghost-prof-src-proxy');
        expect(_outbound(config, tags['src']!).containsKey('default'), isFalse);
      });
    },
  );

  group('delayProbeTagForServer', () {
    test('concrete outbounds and unparsable configs resolve to themselves', () {
      expect(
        delayProbeTagForServer(_generatedShape, 'alpha-node'),
        'alpha-node',
      );
      expect(delayProbeTagForServer('not json', 'whatever'), 'whatever');
      expect(delayProbeTagForServer('{}', 'missing'), 'missing');
    });

    test('a wrapper probes the first non-wrapper hop of its chain', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"bw"}}';
      expect(delayProbeTagForServer(generated, 'bw'), 'proxy');

      const String chained =
          '{"outbounds":['
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"bandwidth-limiter","tag":"outer","strategy":"global","route":{"final":"inner"}},'
          '{"type":"bandwidth-limiter","tag":"inner","strategy":"global","route":{"final":"alpha-node"}}],'
          '"route":{"final":"outer"}}';
      expect(delayProbeTagForServer(chained, 'outer'), 'alpha-node');
      expect(delayProbeTagForServer(chained, 'inner'), 'alpha-node');

      const String toDirect =
          '{"outbounds":['
          '{"type":"rate-limiter","tag":"rl","strategy":"global","route":{"final":"direct"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"rl"}}';
      expect(delayProbeTagForServer(toDirect, 'rl'), 'direct');
    });

    test('unresolvable chains return null instead of a crash', () {
      const String missingHop =
          '{"outbounds":['
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"gone"}}],'
          '"route":{"final":"bw"}}';
      expect(delayProbeTagForServer(missingHop, 'bw'), isNull);

      const String noFinal =
          '{"outbounds":['
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global"}],'
          '"route":{"final":"bw"}}';
      expect(delayProbeTagForServer(noFinal, 'bw'), isNull);

      const String cycle =
          '{"outbounds":['
          '{"type":"bandwidth-limiter","tag":"a","strategy":"global","route":{"final":"b"}},'
          '{"type":"bandwidth-limiter","tag":"b","strategy":"global","route":{"final":"a"}}],'
          '"route":{"final":"a"}}';
      expect(delayProbeTagForServer(cycle, 'a'), isNull);

      const String toBlock =
          '{"outbounds":['
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","route":{"final":"block"}},'
          '{"type":"block","tag":"block"}],'
          '"route":{"final":"bw"}}';
      expect(delayProbeTagForServer(toBlock, 'bw'), isNull);
    });

    test('the batched variant decodes once and matches the single lookup', () {
      const String generated =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["alpha-node"]},'
          '{"type":"vless","tag":"alpha-node","server":"a.example"},'
          '{"type":"connection-limiter","tag":"cc","strategy":"global","route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"final":"cc"}}';
      final Map<String, String?> probes = delayProbeTagsForServers(
        generated,
        <String>['alpha-node', 'cc', 'missing'],
      );
      expect(probes, <String, String?>{
        'alpha-node': 'alpha-node',
        'cc': 'proxy',
        'missing': 'missing',
      });
    });
  });
}
