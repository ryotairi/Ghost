// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for RoutingRule: the persisted user routing rule value type
// (Exclave-style). Covers toJson/fromJson normalization (unknown action,
// network/protocol whitelists, per-rule WARP mode whitelist, string list
// cleanup, non-map garbage ->
// null), copyWith and structural equality, and the sing-box 1.14 emit
// shape (toSingboxRule): full:/keyword:/plain domain entry mapping,
// ip_cidr, port / port_range parsing, network/protocol/package_name
// pass-through, the reject shape for 'block', the match-all degenerate
// case, and the proxy/direct outbound tag resolution.
//
// The merge side (ensureUserRouteRules, prepend order, outbound
// resolution against the profile) is covered in test/routing_rules_test.dart,
// the Android split-tunnel package filters in test/split_tunnel_test.dart.
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';

void main() {
  group('RoutingRule - defaults & whitelists', () {
    test('defaults: enabled, unnamed, proxy action, no matchers', () {
      const RoutingRule rule = RoutingRule();
      expect(rule.enabled, isTrue);
      expect(rule.name, '');
      expect(rule.action, RoutingRule.defaultAction);
      expect(rule.action, 'proxy');
      expect(rule.domains, isEmpty);
      expect(rule.ipCidrs, isEmpty);
      expect(rule.ports, '');
      expect(rule.network, '');
      expect(rule.protocol, '');
      expect(rule.packages, isEmpty);
      expect(rule.profileId, '');
      expect(rule.warpMode, RoutingRule.defaultWarpMode);
      expect(rule.warpMode, 'default');
    });

    test('exposes the action/network/protocol/warp value sets', () {
      expect(RoutingRule.actions, <String>['proxy', 'direct', 'block']);
      expect(RoutingRule.warpModes, <String>['default', 'off', 'on']);
      expect(RoutingRule.warpModes, contains(RoutingRule.defaultWarpMode));
      expect(RoutingRule.networks.toSet().toList()..sort(), <String>[
        '',
        'tcp',
        'udp',
      ]);
      expect(RoutingRule.protocols.toSet().toList()..sort(), <String>[
        '',
        'dns',
        'http',
        'quic',
        'tls',
      ]);
    });
  });

  group('RoutingRule - toSingboxRule matchers', () {
    test('full shape: every matcher kind is emitted under its key', () {
      final Map<String, Object?> rule = const RoutingRule(
        name: 'web', // never emitted
        domains: <String>['full:example.com', 'keyword:ads', 'example.org'],
        ipCidrs: <String>['10.0.0.0/8', '192.168.1.0/24'],
        ports: '80,443,8000-9000',
        network: 'tcp',
        protocol: 'tls',
        packages: <String>['com.example.app'],
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'domain': <String>['example.com'],
        'domain_keyword': <String>['ads'],
        'domain_suffix': <String>['example.org'],
        'ip_cidr': <String>['10.0.0.0/8', '192.168.1.0/24'],
        'port': <int>[80, 443],
        'port_range': <String>['8000-9000'],
        'network': 'tcp',
        'protocol': 'tls',
        'package_name': <String>['com.example.app'],
        'outbound': 'proxy',
      });
      // The display name is user data only.
      expect(rule.containsKey('name'), isFalse);
    });

    test('domain entry semantics: full: -> domain, keyword: -> domain_keyword, '
        'plain -> domain_suffix; spaces after prefixes are trimmed', () {
      final Map<String, Object?> rule = const RoutingRule(
        domains: <String>[
          'full: exact.example.com',
          'keyword: bank',
          'suffix.example.com',
        ],
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'domain': <String>['exact.example.com'],
        'domain_keyword': <String>['bank'],
        'domain_suffix': <String>['suffix.example.com'],
        'outbound': 'proxy',
      });
    });

    test('a prefix-only entry (blank value) is skipped, not emitted', () {
      final Map<String, Object?> rule = const RoutingRule(
        domains: <String>['full:', 'keyword:', 'example.com'],
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'domain_suffix': <String>['example.com'],
        'outbound': 'proxy',
      });
    });

    test('ports: comma/space separated, ints -> port, a-b -> port_range', () {
      final Map<String, Object?> rule = const RoutingRule(
        ports: '  80, 443 , 8000-9000 ,53 65535',
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'port': <int>[80, 443, 53, 65535],
        'port_range': <String>['8000-9000'],
        'outbound': 'proxy',
      });
    });

    test('ports: garbage, out-of-range and broken bounds are skipped', () {
      final Map<String, Object?> rule = const RoutingRule(
        ports: '0,70000,abc,-90,80-,8000-9000 , 8000-9000, 1-65535',
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'port_range': <String>['8000-9000', '1-65535'],
        'outbound': 'proxy',
      });
    });

    test('unparseable ports text emits no port keys at all', () {
      final Map<String, Object?> rule = const RoutingRule(ports: 'abc, - , --,')
          .toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule.containsKey('port'), isFalse);
      expect(rule.containsKey('port_range'), isFalse);
    });

    test('network "any" (empty) is omitted, tcp/udp pass verbatim', () {
      expect(
        const RoutingRule(network: '')
            .toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct')
            .containsKey('network'),
        isFalse,
      );
      expect(
        const RoutingRule(
          network: 'udp',
          ports: '53',
        ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct'),
        <String, Object?>{
          'port': <int>[53],
          'network': 'udp',
          'outbound': 'proxy',
        },
      );
    });

    test(
      'protocol "any" (empty) is omitted, known protocols pass verbatim',
      () {
        for (final String protocol in <String>['http', 'tls', 'quic', 'dns']) {
          expect(
            RoutingRule(
              protocol: protocol,
            ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct'),
            <String, Object?>{'protocol': protocol, 'outbound': 'proxy'},
          );
        }
      },
    );
  });

  group('RoutingRule - toSingboxRule actions', () {
    test("action 'block' emits action reject and no outbound key", () {
      final Map<String, Object?> rule = const RoutingRule(
        action: 'block',
        domains: <String>['ads.example.com'],
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'domain_suffix': <String>['ads.example.com'],
        'action': 'reject',
      });
      expect(rule.containsKey('outbound'), isFalse);
    });

    test("action 'direct' resolves to the passed direct outbound tag", () {
      final Map<String, Object?> rule = const RoutingRule(
        action: 'direct',
        ipCidrs: <String>['10.0.0.0/8'],
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{
        'ip_cidr': <String>['10.0.0.0/8'],
        'outbound': 'direct',
      });
    });

    test("unknown action values route through the proxy tag like 'proxy'", () {
      final Map<String, Object?> rule = const RoutingRule(action: 'weird')
          .toSingboxRule(proxyOutbound: 'my-proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{'outbound': 'my-proxy'});
    });

    test('match-all rule: no matcher fields -> no matcher keys', () {
      expect(
        const RoutingRule().toSingboxRule(
          proxyOutbound: 'proxy',
          directOutbound: 'direct',
        ),
        <String, Object?>{'outbound': 'proxy'},
      );
      expect(
        const RoutingRule(action: 'block')
            .toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct'),
        <String, Object?>{'action': 'reject'},
      );
      expect(
        const RoutingRule(action: 'direct')
            .toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct'),
        <String, Object?>{'outbound': 'direct'},
      );
    });

    test('whitespace/blank matcher entries do not count as matchers', () {
      final Map<String, Object?> rule = const RoutingRule(
        domains: <String>['  '],
        ipCidrs: <String>['   '],
        packages: <String>[' '],
        ports: '   ',
      ).toSingboxRule(proxyOutbound: 'proxy', directOutbound: 'direct');

      expect(rule, <String, Object?>{'outbound': 'proxy'});
    });
  });

  group('RoutingRule - fromJson', () {
    test('non-map garbage yields null (the list loader skips it)', () {
      expect(RoutingRule.fromJson(null), isNull);
      expect(RoutingRule.fromJson('rule'), isNull);
      expect(RoutingRule.fromJson(3), isNull);
      expect(RoutingRule.fromJson(<Object?>[]), isNull);
    });

    test('unknown actions normalize to proxy; network/protocol whitelists', () {
      final RoutingRule rule = RoutingRule.fromJson(const <String, Object?>{
        'action': 'drop',
        'network': 'TCP',
        'protocol': 'icmp',
      })!;
      expect(rule.action, 'proxy');
      expect(rule.network, '');
      expect(rule.protocol, '');
      expect(rule.warpMode, RoutingRule.defaultWarpMode);
      // Named values pass through.
      expect(
        RoutingRule.fromJson(<String, Object?>{'network': 'udp'})!.network,
        'udp',
      );
      expect(
        RoutingRule.fromJson(<String, Object?>{'protocol': 'quic'})!.protocol,
        'quic',
      );
      // The empty string is a valid "any" value.
      expect(
        RoutingRule.fromJson(<String, Object?>{'network': ''})!.network,
        '',
      );
    });

    test('warpMode: named values pass through, unknown ones normalize', () {
      // Every listed mode is kept verbatim.
      for (final String mode in RoutingRule.warpModes) {
        expect(
          RoutingRule.fromJson(<String, Object?>{'warpMode': mode})!.warpMode,
          mode,
        );
      }
      // Missing, non-string and unknown values fall back to the default.
      expect(
        RoutingRule.fromJson(const <String, Object?>{})!.warpMode,
        RoutingRule.defaultWarpMode,
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{'warpMode': 'bypass'})!
            .warpMode,
        RoutingRule.defaultWarpMode,
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{
          'warpMode': 'DEFAULT', // Case-sensitive whitelist.
        })!.warpMode,
        RoutingRule.defaultWarpMode,
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{'warpMode': 42})!.warpMode,
        RoutingRule.defaultWarpMode,
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{
          'warpMode': <Object?>['off'],
        })!.warpMode,
        RoutingRule.defaultWarpMode,
      );
    });

    test(
      'string lists are trimmed, blank/non-string entries dropped, deduped',
      () {
        final RoutingRule rule = RoutingRule.fromJson(const <String, Object?>{
          'domains': <Object?>[
            ' example.com ',
            'example.com',
            '  ',
            42,
            'keyword:ads',
          ],
          'packages': <Object?>['com.a.b', 'com.a.b', '', 7],
        })!;
        expect(rule.domains, <String>['example.com', 'keyword:ads']);
        expect(rule.packages, <String>['com.a.b']);
      },
    );

    test('missing/garbage fields fall back to the defaults', () {
      final RoutingRule rule = RoutingRule.fromJson(const <String, Object?>{
        'enabled': 'yes',
        'name': 42,
        'ports': 53,
        'domains': 'example.com',
      })!;
      expect(rule.enabled, isTrue);
      expect(rule.name, '');
      expect(rule.ports, '');
      expect(rule.domains, isEmpty);
    });

    test('toJson/fromJson round trip preserves every field', () {
      const RoutingRule original = RoutingRule(
        enabled: false,
        name: 'block ads',
        action: 'block',
        domains: <String>['ads.example.com', 'full:ex.com'],
        ipCidrs: <String>['10.0.0.0/8'],
        ports: '80,8000-9000',
        network: 'udp',
        protocol: 'dns',
        packages: <String>['com.example.app'],
        warpMode: 'on',
      );
      final RoutingRule restored = RoutingRule.fromJson(original.toJson())!;
      expect(restored, original);
      expect(restored.enabled, isFalse);
      expect(restored.name, 'block ads');
      expect(restored.action, 'block');
      expect(restored.domains, original.domains);
      expect(restored.ports, '80,8000-9000');
      expect(restored.network, 'udp');
      expect(restored.protocol, 'dns');
      expect(restored.packages, original.packages);
      expect(restored.warpMode, 'on');
      // round-trip twice to prove persistence stability.
      expect(RoutingRule.fromJson(restored.toJson())! == restored, isTrue);
    });

    test('toJson carries every field under its storage key', () {
      const RoutingRule rule = RoutingRule(
        enabled: false,
        name: 'dns leak stop',
        action: 'direct',
        domains: <String>['example.com'],
        ipCidrs: <String>['10.0.0.0/8'],
        ports: '53',
        network: 'tcp',
        protocol: 'dns',
        packages: <String>['com.example.app'],
        profileId: '',
        warpMode: 'off',
      );
      expect(rule.toJson(), <String, Object?>{
        'enabled': false,
        'name': 'dns leak stop',
        'action': 'direct',
        'domains': <Object?>['example.com'],
        'ipCidrs': <Object?>['10.0.0.0/8'],
        'ports': '53',
        'network': 'tcp',
        'protocol': 'dns',
        'packages': <Object?>['com.example.app'],
        'profileId': '',
        'warpMode': 'off',
      });
    });
  });

  group('RoutingRule - copyWith & equality', () {
    test('copyWith replaces only the given fields', () {
      const RoutingRule rule = RoutingRule(
        enabled: true,
        name: 'a',
        action: 'proxy',
        domains: <String>['a.com'],
        ipCidrs: <String>['10.0.0.0/8'],
        ports: '80',
        network: 'tcp',
        protocol: 'http',
        packages: <String>['com.a.b'],
      );
      final RoutingRule copy = rule.copyWith(
        enabled: false,
        name: 'b',
        action: 'block',
        domains: <String>['b.com'],
        ipCidrs: <String>['10.1.0.0/16'],
        ports: '443',
        network: 'udp',
        protocol: 'quic',
        packages: <String>['com.c.d'],
        warpMode: 'off',
      );
      expect(copy.enabled, isFalse);
      expect(copy.name, 'b');
      expect(copy.action, 'block');
      expect(copy.domains, <String>['b.com']);
      expect(copy.ipCidrs, <String>['10.1.0.0/16']);
      expect(copy.ports, '443');
      expect(copy.network, 'udp');
      expect(copy.protocol, 'quic');
      expect(copy.packages, <String>['com.c.d']);
      expect(copy.warpMode, 'off');

      // Unspecified fields keep their values.
      final RoutingRule other = rule.copyWith(name: 'renamed');
      expect(other.name, 'renamed');
      expect(other.enabled, rule.enabled);
      expect(other.action, rule.action);
      expect(other.domains, rule.domains);
      expect(other.ipCidrs, rule.ipCidrs);
      expect(other.ports, rule.ports);
      expect(other.network, rule.network);
      expect(other.protocol, rule.protocol);
      expect(other.packages, rule.packages);
      expect(other.warpMode, rule.warpMode);
    });

    test('structural equality and hash', () {
      const RoutingRule a = RoutingRule(
        name: 'x',
        domains: <String>['a.com'],
        packages: <String>['com.a.b'],
      );
      const RoutingRule b = RoutingRule(
        name: 'x',
        domains: <String>['a.com'],
        packages: <String>['com.a.b'],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(a.copyWith(action: 'block')));
      expect(a, isNot(a.copyWith(enabled: false)));
    });

    test('warpMode participates in equality and hash', () {
      expect(
        const RoutingRule(warpMode: 'off'),
        const RoutingRule(warpMode: 'off'),
      );
      expect(
        const RoutingRule(warpMode: 'off').hashCode,
        const RoutingRule(warpMode: 'off').hashCode,
      );
      expect(
        const RoutingRule(warpMode: 'off'),
        isNot(const RoutingRule(warpMode: 'on')),
      );
      expect(const RoutingRule(warpMode: 'off'), isNot(const RoutingRule()));
    });
  });

  group('RoutingRule - profile selection (profileId)', () {
    test('defaults: empty profileId (route through the active profile)', () {
      expect(const RoutingRule().profileId, '');
      const RoutingRule rule = RoutingRule(profileId: 'profile-b');
      expect(rule.profileId, 'profile-b');
    });

    test('toJson/fromJson round trip preserves profileId', () {
      const RoutingRule original = RoutingRule(
        action: 'proxy',
        name: 'work via B',
        profileId: 'profile-b',
      );
      final RoutingRule restored = RoutingRule.fromJson(original.toJson())!;
      expect(restored.profileId, 'profile-b');
      expect(restored, original);
      // Round-trip twice to prove persistence stability.
      expect(RoutingRule.fromJson(restored.toJson())! == restored, isTrue);
    });

    test('fromJson with garbage/missing profileId yields an empty one', () {
      expect(RoutingRule.fromJson(const <String, Object?>{})!.profileId, '');
      expect(
        RoutingRule.fromJson(const <String, Object?>{'profileId': 42})!
            .profileId,
        '',
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{
          'profileId': <Object?>['profile-b'],
        })!.profileId,
        '',
      );
      expect(
        RoutingRule.fromJson(const <String, Object?>{'profileId': true})!
            .profileId,
        '',
      );
    });

    test('copyWith replaces only profileId', () {
      const RoutingRule rule = RoutingRule(
        enabled: true,
        name: 'a',
        action: 'proxy',
        domains: <String>['a.com'],
        ipCidrs: <String>['10.0.0.0/8'],
        ports: '80',
        network: 'tcp',
        protocol: 'http',
        packages: <String>['com.a.b'],
        profileId: 'profile-a',
      );
      final RoutingRule copy = rule.copyWith(profileId: 'profile-b');
      expect(copy.profileId, 'profile-b');
      expect(copy.enabled, rule.enabled);
      expect(copy.name, rule.name);
      expect(copy.action, rule.action);
      expect(copy.domains, rule.domains);
      expect(copy.ipCidrs, rule.ipCidrs);
      expect(copy.ports, rule.ports);
      expect(copy.network, rule.network);
      expect(copy.protocol, rule.protocol);
      expect(copy.packages, rule.packages);

      // Unspecified fields keep their values.
      expect(rule.copyWith(name: 'renamed').profileId, 'profile-a');
    });

    test(
      'toSingboxRule maps a known profileId through proxyOutboundsByProfile',
      () {
        final Map<String, Object?> rule =
            const RoutingRule(
              profileId: 'profile-b',
              domains: <String>['example.com'],
            ).toSingboxRule(
              proxyOutbound: 'proxy',
              directOutbound: 'direct',
              proxyOutboundsByProfile: <String, String>{
                'profile-b': 'ghost-prof-profile-b-proxy',
              },
            );
        expect(rule, <String, Object?>{
          'domain_suffix': <String>['example.com'],
          'outbound': 'ghost-prof-profile-b-proxy',
        });
      },
    );

    test('unknown/absent profile ids fall back to the default proxy tag', () {
      // The id is not in the map (profile deleted / injection skipped).
      expect(
        const RoutingRule(profileId: 'profile-b').toSingboxRule(
          proxyOutbound: 'proxy',
          directOutbound: 'direct',
          proxyOutboundsByProfile: <String, String>{
            'profile-a': 'ghost-prof-profile-a-proxy',
          },
        ),
        <String, Object?>{'outbound': 'proxy'},
      );
      // An empty profileId (active profile) ignores the map entirely.
      expect(
        const RoutingRule().toSingboxRule(
          proxyOutbound: 'my-proxy',
          directOutbound: 'direct',
          proxyOutboundsByProfile: <String, String>{
            'profile-a': 'ghost-prof-profile-a-proxy',
          },
        ),
        <String, Object?>{'outbound': 'my-proxy'},
      );
      // 'direct' rules resolve through the direct tag regardless.
      expect(
        const RoutingRule(
          action: 'direct',
          profileId: 'profile-b',
        ).toSingboxRule(
          proxyOutbound: 'proxy',
          directOutbound: 'direct',
          proxyOutboundsByProfile: <String, String>{
            'profile-b': 'ghost-prof-profile-b-proxy',
          },
        ),
        <String, Object?>{'outbound': 'direct'},
      );
    });

    test('profileId participates in equality and hash', () {
      expect(
        const RoutingRule(profileId: 'profile-a'),
        const RoutingRule(profileId: 'profile-a'),
      );
      expect(
        const RoutingRule(profileId: 'profile-a').hashCode,
        const RoutingRule(profileId: 'profile-a').hashCode,
      );
      expect(
        const RoutingRule(profileId: 'profile-a'),
        isNot(const RoutingRule(profileId: 'profile-b')),
      );
    });
  });
}
