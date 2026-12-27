// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for ensureUserRouteRules: the Exclave-style user routing
// rules prepended to the effective sing-box config's `route.rules` at
// connect time on BOTH platforms (Android via ensureAndroidVpnConfig,
// desktop directly from ConnectionController._writeActiveConfig).
//
// Behavior under test:
// - enabled rules only, emitted via RoutingRule.toSingboxRule, PREPENDED
//   to existing `route.rules` (existing entries preserved verbatim behind
//   them, every other route key preserved, route.final never invented);
// - outbound tag resolution: profile `proxy` outbound -> route.final
//   fallback -> 'proxy'; profile `direct` outbound -> fresh
//   `{"type":"direct","tag":"ghost-direct"}` appended when missing;
// - garbage input never gets worse: non-JSON / non-object configs,
//   non-object route sections, non-list route.rules or outbounds all come
//   back verbatim;
// - with an empty (or all-disabled) list the config is returned verbatim -
//   the off-by-default byte-identity guarantee.
//
// The AppSettings.routingRules list loader is covered here too: empty list
// persistence (an empty list is a valid value, no non-empty fallback),
// garbage-entry skipping and the toJson/fromJson round trip.
//
// The per-profile outbound injection behind the rule routing is covered in
// the injectRouteProfileOutbounds group at the bottom: referencing another
// saved profile injects its outbounds retagged behind a ghost-prof-... tag,
// garbage input never gets worse and collisions skip the whole profile.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';
import 'package:ghost_proxy/backend/subscription_parser.dart';

/// A subscription-shaped profile: selector `proxy` + `direct` outbounds,
/// `route.final = 'proxy'` and an existing rule sing-box would reject
/// nothing of (the fixed dns-out block the generated configs carry).
const String _subscriptionConfig =
    '{"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1",'
    '"listen_port":2080}],'
    '"outbounds":[{"type":"selector","tag":"proxy","outbounds":["direct"]},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}],'
    '"final":"proxy"}}';

/// A profile WITHOUT `proxy`/`direct` outbound tags (hand-written configs
/// may lack both), only a custom final.
const String _bareConfig =
    '{"inbounds":[{"type":"socks","tag":"socks-in","listen":"127.0.0.1",'
    '"listen_port":2080}],'
    '"outbounds":[{"type":"vless","tag":"warp","server":"198.51.100.5"}],'
    '"route":{"final":"warp"}}';

/// A NON-active profile referenced by a routing rule: its own selector
/// `proxy` + `direct` outbounds, `route.final = 'proxy'`.
const String _profileBConfig =
    '{"outbounds":[{"type":"selector","tag":"proxy","outbounds":["direct"]},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"proxy"}}';

/// Decodes [json0] so tests can assert on the structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// The parsed `route.rules` list of [json0] as plain maps.
List<Map<String, Object?>> _rulesOf(String json0) {
  final Map<String, Object?> route =
      _decode(json0)['route']! as Map<String, Object?>;
  final List<Object?> rules = route['rules']! as List<Object?>;
  return <Map<String, Object?>>[
    for (final Object? entry in rules) Map<String, Object?>.from(entry! as Map),
  ];
}

/// A rule matching [example.com] and everything below it.
const RoutingRule _exampleRule = RoutingRule(
  name: 'example',
  domains: <String>['example.com'],
);

/// A proxy rule targeting the OTHER (referenced) profile 'profile-b'.
const RoutingRule _ruleOnProfileB = RoutingRule(
  name: 'via B',
  domains: <String>['example.com'],
  profileId: 'profile-b',
);

void main() {
  group('ensureUserRouteRules - prepending', () {
    test('enabled rules are prepended ahead of the existing rules', () {
      final String result = ensureUserRouteRules(
        _subscriptionConfig,
        const <RoutingRule>[
          RoutingRule(name: 'first', ipCidrs: <String>['10.0.0.0/8']),
          RoutingRule(name: 'second', ports: '443'),
        ],
      );

      final List<Map<String, Object?>> rules = _rulesOf(result);
      // User rules FIRST (list order), the profile's own rule BELOW them.
      expect(rules[0], <String, Object?>{
        'ip_cidr': <String>['10.0.0.0/8'],
        'outbound': 'proxy',
      });
      expect(rules[1], <String, Object?>{
        'port': <int>[443],
        'outbound': 'proxy',
      });
      expect(rules[2], <String, Object?>{
        'protocol': 'dns',
        'outbound': 'dns-out',
      });
      // The rest of the route section survives (incl. final and the flag).
      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'proxy');
    });

    test('disabled rules are skipped (only enabled ones emitted)', () {
      final String result = ensureUserRouteRules(
        _subscriptionConfig,
        const <RoutingRule>[
          RoutingRule(
            name: 'off rule',
            ipCidrs: <String>['10.0.0.0/8'],
            enabled: false,
          ),
          RoutingRule(name: 'on rule', ports: '443'),
        ],
      );

      final List<Map<String, Object?>> rules = _rulesOf(result);
      expect(rules, hasLength(2));
      expect(rules[0]['port'], <int>[443]);
      expect(rules[1]['protocol'], 'dns');
    });

    test('empty rules list returns the config verbatim (off by default)', () {
      expect(
        ensureUserRouteRules(_subscriptionConfig, const <RoutingRule>[]),
        _subscriptionConfig,
      );
      // An all-disabled list behaves the same: no step touched anything.
      expect(
        ensureUserRouteRules(_subscriptionConfig, <RoutingRule>[
          _exampleRule.copyWith(enabled: false),
        ]),
        _subscriptionConfig,
      );
    });

    test('non-JSON and non-object input is returned verbatim', () {
      expect(
        ensureUserRouteRules('not json', const <RoutingRule>[_exampleRule]),
        'not json',
      );
      expect(ensureUserRouteRules('3', const <RoutingRule>[_exampleRule]), '3');
      expect(
        ensureUserRouteRules('[]', const <RoutingRule>[_exampleRule]),
        '[]',
      );
    });
  });

  group('ensureUserRouteRules - outbound tag resolution', () {
    test("profile 'proxy' outbound wins", () {
      final String result = ensureUserRouteRules(
        _subscriptionConfig,
        const <RoutingRule>[_exampleRule],
      );

      expect(_rulesOf(result).first['outbound'], 'proxy');
      // No outbounds were added.
      expect(_decode(result)['outbounds'], hasLength(2));
    });

    test("route.final is the fallback when no 'proxy' tag exists", () {
      final String result = ensureUserRouteRules(
        _bareConfig,
        const <RoutingRule>[_exampleRule],
      );

      expect(_rulesOf(result).first['outbound'], 'warp');
      // The direct outbound entry is appended unconditionally when missing
      // (part of the resolution step).
      final List<Object?> outbounds =
          _decode(result)['outbounds']! as List<Object?>;
      expect(outbounds, hasLength(2));
      expect(
        Map<String, Object?>.from(outbounds.last as Map),
        <String, Object?>{'type': 'direct', 'tag': 'ghost-direct'},
      );
    });

    test("'proxy' is the last fallback (no proxy tag, no string final)", () {
      const String raw =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"rules":[{"ip_is_private":true,"outbound":"direct"}]}}';

      final String result = ensureUserRouteRules(raw, const <RoutingRule>[
        _exampleRule,
        RoutingRule(action: 'direct', domains: <String>['fallback.example']),
      ]);

      expect(_rulesOf(result)[0]['outbound'], 'proxy');
      expect(_rulesOf(result)[1]['outbound'], 'direct');
    });

    test('a proxy rule targets the limiter wrapper route.final names', () {
      const String limited =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["node"]},'
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global",'
          '"route":{"final":"proxy"}},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"rules":[],"final":"bw"}}';

      final String result = ensureUserRouteRules(limited, const <RoutingRule>[
        _exampleRule,
      ]);

      // The rule stays beneath the limiter layer like the default route.
      expect(_rulesOf(result).first['outbound'], 'bw');
      expect((_decode(result)['route']! as Map)['final'], 'bw');
    });

    test('a direct rule uses the profile direct outbound when present', () {
      final String result = ensureUserRouteRules(
        _subscriptionConfig,
        const <RoutingRule>[
          RoutingRule(action: 'direct', domains: <String>['lan.example']),
        ],
      );

      expect(_decode(result)['outbounds'], hasLength(2));
      expect(_rulesOf(result).first, <String, Object?>{
        'domain_suffix': <String>['lan.example'],
        'outbound': 'direct',
      });
    });

    test(
      "a missing 'direct' outbound is appended as ghost-direct and used",
      () {
        final String result = ensureUserRouteRules(
          _bareConfig,
          const <RoutingRule>[
            RoutingRule(action: 'direct', domains: <String>['lan.example']),
            RoutingRule(
              name: 'block ads',
              action: 'block',
              domains: <String>['ads.example'],
            ),
          ],
        );

        final Map<String, Object?> decoded = _decode(result);
        final List<Object?> outbounds = decoded['outbounds']! as List<Object?>;
        expect(outbounds, hasLength(2)); // warp + the appended direct entry
        expect(
          Map<String, Object?>.from(outbounds.last as Map),
          <String, Object?>{'type': 'direct', 'tag': 'ghost-direct'},
        );
        expect(_rulesOf(result)[0]['outbound'], 'ghost-direct');
        // The block rule emits reject with its matchers, no outbound at all.
        expect(_rulesOf(result)[1], <String, Object?>{
          'domain_suffix': <String>['ads.example'],
          'action': 'reject',
        });
      },
    );

    test('a missing outbounds key gains exactly the appended direct entry', () {
      const String raw = '{"route":{"final":"warp"}}';

      final String result = ensureUserRouteRules(raw, const <RoutingRule>[
        RoutingRule(action: 'direct'),
      ]);

      final Map<String, Object?> decoded = _decode(result);
      expect(decoded['outbounds'], <Object?>[
        <String, Object?>{'type': 'direct', 'tag': 'ghost-direct'},
      ]);
      // The rule is emitted (route.final is a string here).
      expect(_rulesOf(result), <Map<String, Object?>>[
        <String, Object?>{'outbound': 'ghost-direct'},
      ]);
    });
  });

  group('ensureUserRouteRules - route section rules', () {
    test(
      'a missing route is created with ONLY the emitted rules (no final)',
      () {
        const String raw =
            '{"outbounds":[{"type":"selector","tag":"proxy"},'
            '{"type":"direct","tag":"direct"}]}';

        final String result = ensureUserRouteRules(raw, const <RoutingRule>[
          _exampleRule,
        ]);

        final Map<String, Object?> route =
            _decode(result)['route']! as Map<String, Object?>;
        // route.final is never invented here.
        expect(route.containsKey('final'), isFalse);
        expect(_rulesOf(result), <Map<String, Object?>>[
          <String, Object?>{
            'domain_suffix': <String>['example.com'],
            'outbound': 'proxy',
          },
        ]);
      },
    );

    test('a route with other keys keeps them exactly', () {
      const String raw =
          '{"outbounds":[{"type":"selector","tag":"proxy"},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"auto_detect_interface":true,"final":"proxy",'
          '"default_domain_resolver":"local"}}';

      final String result = ensureUserRouteRules(raw, const <RoutingRule>[
        _exampleRule,
      ]);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['auto_detect_interface'], isTrue);
      expect(route['final'], 'proxy');
      expect(route['default_domain_resolver'], 'local');
      expect(_rulesOf(result), hasLength(1));
    });

    test('route without a rules key gains the emitted rules', () {
      const String raw =
          '{"outbounds":[{"type":"selector","tag":"proxy"},'
          '{"type":"direct","tag":"direct"}],"route":{"final":"proxy"}}';

      final String result = ensureUserRouteRules(raw, const <RoutingRule>[
        _exampleRule,
      ]);

      expect(_rulesOf(result), hasLength(1));
      expect((_decode(result)['route']! as Map)['final'], 'proxy');
    });

    test(
      'a non-object route section is user data: config returns verbatim',
      () {
        const String raw = '{"outbounds":[],"route":"unexpected"}';

        expect(
          ensureUserRouteRules(raw, const <RoutingRule>[_exampleRule]),
          raw,
        );
      },
    );

    test(
      'a non-list route.rules value is user data: config returns verbatim',
      () {
        const String raw =
            '{"outbounds":[{"type":"selector","tag":"proxy"}],'
            '"route":{"rules":"broken"}}';

        expect(
          ensureUserRouteRules(raw, const <RoutingRule>[_exampleRule]),
          raw,
        );
      },
    );

    test(
      'a non-list outbounds value is user data: config returns verbatim',
      () {
        const String raw = '{"outbounds":"broken","route":{"final":"warp"}}';

        expect(
          ensureUserRouteRules(raw, const <RoutingRule>[_exampleRule]),
          raw,
        );
      },
    );
  });

  group('ensureUserRouteRules - Android chain wiring', () {
    test('ensureAndroidVpnConfig prepends the user rules too', () {
      final String result = ensureAndroidVpnConfig(
        _subscriptionConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        routingRules: const <RoutingRule>[_exampleRule],
      );

      final List<Map<String, Object?>> rules = _rulesOf(result);
      expect(rules, hasLength(2));
      final Map<String, Object?> first = rules.first;
      expect(first['domain_suffix'], <String>['example.com']);
      expect(first['outbound'], 'proxy');
      // The profile's own rules stay below the user rules; the tun inbound
      // was still injected and the route flag still set.
      expect(rules[1]['protocol'], 'dns');
      expect(
        (_decode(result)['route']! as Map)['auto_detect_interface'],
        isTrue,
      );
      final List<Object?> inbounds =
          _decode(result)['inbounds']! as List<Object?>;
      expect(Map.from(inbounds.first as Map)['type'], 'tun');
      expect(buildDefaultDnsSection(), _decode(result)['dns']);
    });
  });

  group('AppSettings routingRules persistence', () {
    test('round-trips a populated rule list through toJson/fromJson', () {
      const AppSettings original = AppSettings(
        routingRules: <RoutingRule>[
          RoutingRule(
            enabled: false,
            name: 'block ads',
            action: 'block',
            domains: <String>['ads.example', 'full:ex.com'],
            ports: '80',
            network: 'tcp',
            warpMode: 'off',
          ),
          RoutingRule(
            action: 'direct',
            ipCidrs: <String>['10.0.0.0/8'],
            warpMode: 'on',
          ),
        ],
      );
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(restored.routingRules.length, 2);
      expect(restored.routingRules[0], original.routingRules[0]);
      expect(restored.routingRules[1], original.routingRules[1]);
      expect(restored.routingRules[0].enabled, isFalse);
      expect(restored.routingRules[0].action, 'block');
      expect(restored.routingRules[0].warpMode, 'off');
      expect(restored.routingRules[1].action, 'direct');
      expect(restored.routingRules[1].warpMode, 'on');
    });

    test('an EMPTY rules list persists and stays empty (no fallback)', () {
      final AppSettings empty = AppSettings.fromJson(const <String, Object?>{
        'routingRules': <Object?>[],
      });
      expect(empty.routingRules, isEmpty);
      // Round trip keeps the empty list (no rules configured).
      expect(AppSettings.fromJson(empty.toJson()).routingRules, isEmpty);
      // A non-list raw value falls back to the (equally empty) default.
      expect(
        AppSettings.fromJson(<String, Object?>{'routingRules': 'broken'})
            .routingRules,
        isEmpty,
      );
      const AppSettings settings = AppSettings();
      expect(settings.routingRules, AppSettings.defaultRoutingRules);
      expect(settings.routingRules, isEmpty);
    });

    test('garbage rule entries are skipped during load', () {
      final AppSettings loaded = AppSettings.fromJson(const <String, Object?>{
        'routingRules': <Object?>[
          'garbage',
          42,
          <String, Object?>{'name': 'valid', 'ports': '443'},
          <String, Object?>{'action': 'drop'},
        ],
      });
      expect(loaded.routingRules, hasLength(2));
      expect(loaded.routingRules[0].name, 'valid');
      expect(loaded.routingRules[0].ports, '443');
      // The unnormalized second entry fell back to the default action.
      expect(loaded.routingRules[1].action, 'proxy');
    });

    test('toJson carries the routingRules key alongside the others', () {
      const AppSettings settings = AppSettings();
      final Map<String, Object?> json = settings.toJson();
      expect(json.containsKey('routingRules'), isTrue);
      expect(json['routingRules'], <Object?>[]);
      // Pre-existing keys survive.
      expect(json.containsKey('splitTunnelPackages'), isTrue);
      expect(json.containsKey('tunStack'), isTrue);
      expect(json['clashApiUrl'], AppSettings.defaultClashApiUrl);
    });

    test('copyWith of routingRules touches only routingRules', () {
      const AppSettings settings = AppSettings();
      final AppSettings updated = settings.copyWith(
        routingRules: const <RoutingRule>[_exampleRule],
      );
      expect(updated.routingRules, const <RoutingRule>[_exampleRule]);
      expect(updated.splitTunnelMode, settings.splitTunnelMode);
      expect(updated.dnsServers, settings.dnsServers);
      // Unrelated copyWith leaves routingRules untouched.
      final AppSettings other = settings.copyWith(clashSecret: 's');
      expect(other.routingRules, settings.routingRules);
    });
  });

  group('injectRouteProfileOutbounds', () {
    final Profile profileB = Profile(
      id: 'profile-b',
      name: 'B',
      rawConfig: _profileBConfig,
      updatedAt: DateTime(2026),
    );

    test('no profile references: config verbatim, empty tags', () {
      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[_exampleRule, _ruleOnProfileB],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );
      // Direct/block rules never reference a profile.
      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[profileB],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[
            RoutingRule(action: 'direct', profileId: 'profile-b'),
            RoutingRule(action: 'block', domains: <String>['ads.example']),
          ],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );
      // A reference to the ACTIVE profile is not an injection either (its
      // outbounds are already in the target config).
      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[profileB],
          activeProfileId: 'profile-b',
          rules: const <RoutingRule>[_ruleOnProfileB],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );
    });

    test('garbage target config is returned verbatim with empty tags', () {
      for (final String raw in <String>['not json', '3', '[]']) {
        expect(
          injectRouteProfileOutbounds(
            raw,
            profiles: <Profile>[profileB],
            activeProfileId: 'profile-a',
            rules: const <RoutingRule>[_ruleOnProfileB],
          ),
          (raw, const <String, String>{}),
        );
      }
      // A non-list outbounds value is user data: never replaced.
      const String broken = '{"outbounds":"broken","route":{"final":"warp"}}';
      expect(
        injectRouteProfileOutbounds(
          broken,
          profiles: <Profile>[profileB],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[_ruleOnProfileB],
        ),
        (broken, const <String, String>{}),
      );
    });

    test("referencing profile B injects B's retagged outbounds and routes the "
        'rule at them via ensureUserRouteRules', () {
      final (
        String config,
        Map<String, String> tags,
      ) = injectRouteProfileOutbounds(
        _subscriptionConfig,
        profiles: <Profile>[profileB],
        activeProfileId: 'profile-a',
        rules: const <RoutingRule>[_ruleOnProfileB],
      );

      // B keeps its own 'proxy'-tagged outbound, so no fresh selector is
      // built: the retag of that 'proxy' outbound IS the target tag.
      expect(tags, <String, String>{'profile-b': 'ghost-prof-profile-b-proxy'});
      final List<Object?> outbounds =
          _decode(config)['outbounds']! as List<Object?>;
      expect(outbounds, hasLength(4));
      // B's selector entry, retagged with its nested outbounds list and
      // left with its other fields intact.
      expect(Map<String, Object?>.from(outbounds[2] as Map), <String, Object?>{
        'type': 'selector',
        'tag': 'ghost-prof-profile-b-proxy',
        'outbounds': <Object?>['ghost-prof-profile-b-direct'],
      });
      expect(Map<String, Object?>.from(outbounds[3] as Map), <String, Object?>{
        'type': 'direct',
        'tag': 'ghost-prof-profile-b-direct',
      });
      // The target config's own route section is untouched.
      expect((_decode(config)['route']! as Map)['final'], 'proxy');

      // ensureUserRouteRules with the returned map points the emitted
      // rule at the injected tag.
      final String routed = ensureUserRouteRules(config, const <RoutingRule>[
        _ruleOnProfileB,
      ], profileOutboundTags: tags);
      expect(_rulesOf(routed).first, <String, Object?>{
        'domain_suffix': <String>['example.com'],
        'outbound': 'ghost-prof-profile-b-proxy',
      });
      // Without the map the rule falls back to the default proxy tag.
      final String fallback = ensureUserRouteRules(config, const <RoutingRule>[
        _ruleOnProfileB,
      ]);
      expect(_rulesOf(fallback).first['outbound'], 'proxy');
    });

    test('a source without proxy/final tags gains a fresh selector target', () {
      const String profileCConfig =
          '{"outbounds":[{"type":"vless","tag":"node-a","server":"198.51.100.7"},'
          '{"type":"vless","tag":"node-b","server":"198.51.100.8"}]}';
      final Profile profileC = Profile(
        id: 'profile-c',
        name: 'C',
        rawConfig: profileCConfig,
        updatedAt: DateTime(2026),
      );

      final (
        String config,
        Map<String, String> tags,
      ) = injectRouteProfileOutbounds(
        _subscriptionConfig,
        profiles: <Profile>[profileC],
        activeProfileId: 'profile-a',
        rules: const <RoutingRule>[RoutingRule(profileId: 'profile-c')],
      );

      expect(tags, <String, String>{'profile-c': 'ghost-prof-profile-c'});
      final List<Object?> outbounds =
          _decode(config)['outbounds']! as List<Object?>;
      expect(outbounds, hasLength(5));
      final Map<String, Object?> injected = Map<String, Object?>.from(
        outbounds.last as Map,
      );
      expect(injected['tag'], 'ghost-prof-profile-c');
      // The fresh selector targets the retags of the non-envelope entries
      // in original order, defaulting to the first of them.
      expect(injected['type'], 'selector');
      expect(injected['outbounds'], <Object?>[
        'ghost-prof-profile-c-node-a',
        'ghost-prof-profile-c-node-b',
      ]);
      expect(injected['default'], 'ghost-prof-profile-c-node-a');
      // The retagged leaf entries were appended ahead of the selector.
      expect(
        Map<String, Object?>.from(outbounds[2] as Map)['tag'],
        'ghost-prof-profile-c-node-a',
      );
      expect(
        Map<String, Object?>.from(outbounds[3] as Map)['tag'],
        'ghost-prof-profile-c-node-b',
      );
    });

    test('a limiter source is injected and reached at its wrapper', () {
      final ParseResult parsed = parseSubscriptionContent(
        '{"outbounds":['
        '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
        '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","speed":"1MB",'
        '"route":{"final":"node"}}'
        '],"route":{"final":"bw"}}',
      );
      final Profile limiterProfile = Profile(
        id: 'profile-b',
        name: 'B',
        rawConfig: buildSingboxConfig(
          parsed.proxies,
          wrappers: parsed.wrappers,
          wrapperEntryTag: parsed.wrapperEntryTag,
          routeFinal: parsed.routeFinal,
          routeRules: parsed.routeRules,
        ),
        updatedAt: DateTime(2026),
      );

      final (
        String config,
        Map<String, String> tags,
      ) = injectRouteProfileOutbounds(
        _subscriptionConfig,
        profiles: <Profile>[limiterProfile],
        activeProfileId: 'profile-a',
        rules: const <RoutingRule>[RoutingRule(profileId: 'profile-b')],
      );

      // The rule reaches the copied limiter, not the selector behind it.
      expect(tags, <String, String>{'profile-b': 'ghost-prof-profile-b-bw'});
      final List<Map<String, Object?>> entries =
          (_decode(config)['outbounds']! as List<Object?>)
              .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
              .toList();
      Map<String, Object?> entry(String tag) =>
          entries.firstWhere((Map<String, Object?> item) => item['tag'] == tag);
      // The wrapper's own hop follows the retag instead of dangling.
      expect(entry('ghost-prof-profile-b-bw')['route'], <String, Object?>{
        'final': 'ghost-prof-profile-b-node',
      });
      // The retagged generated selector and its member are present.
      expect(entry('ghost-prof-profile-b-proxy')['type'], 'selector');
      expect(entry('ghost-prof-profile-b-proxy')['outbounds'], <Object?>[
        'ghost-prof-profile-b-node',
      ]);
      expect(entry('ghost-prof-profile-b-node')['server'], 'a.example.com');
    });

    test('a colliding tag skips the whole profile (rules fall back)', () {
      const String target =
          '{"outbounds":[{"type":"selector","tag":"proxy"},'
          '{"type":"direct","tag":"ghost-prof-profile-b-proxy"}],'
          '"route":{"final":"proxy"}}';

      final (
        String config,
        Map<String, String> tags,
      ) = injectRouteProfileOutbounds(
        target,
        profiles: <Profile>[profileB],
        activeProfileId: 'profile-a',
        rules: const <RoutingRule>[_ruleOnProfileB],
      );

      // Nothing was injected: config verbatim, no map entry.
      expect(tags, isEmpty);
      expect(config, target);

      // The unmapped rule falls back to the default proxy tag upstream.
      final String routed = ensureUserRouteRules(target, const <RoutingRule>[
        _ruleOnProfileB,
      ], profileOutboundTags: tags);
      expect(_rulesOf(routed).first['outbound'], 'proxy');
    });

    test('an unparseable referenced profile leaves the config verbatim', () {
      final Profile broken = Profile(
        id: 'profile-b',
        name: 'broken',
        rawConfig: 'not json',
        updatedAt: DateTime(2026),
      );

      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[broken],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[_ruleOnProfileB],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );

      // A profile whose outbounds list carries no usable entry (no string
      // tag anywhere) is skipped just the same.
      final Profile noTags = Profile(
        id: 'profile-b',
        name: 'no tags',
        rawConfig: '{"outbounds":[{"type":"vless","server":"198.51.100.9"}]}',
        updatedAt: DateTime(2026),
      );
      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[noTags],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[_ruleOnProfileB],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );
    });

    test('a missing referenced profile (deleted) is skipped silently', () {
      expect(
        injectRouteProfileOutbounds(
          _subscriptionConfig,
          profiles: <Profile>[],
          activeProfileId: 'profile-a',
          rules: const <RoutingRule>[_ruleOnProfileB],
        ),
        (_subscriptionConfig, const <String, String>{}),
      );
    });
  });
}
