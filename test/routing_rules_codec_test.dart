// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the routing-rules file codec
// (lib/backend/routing_rules_codec.dart): the ordered JSON round trip
// through the rule files the Routes settings tab exports/imports
// (including disabled rules and every per-rule WARP mode), the empty-list
// degenerate case, and the strict parse (invalid JSON, non-array top
// level and non-rule entries are rejected whole - entries are never
// silently skipped).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';
import 'package:ghost_proxy/backend/routing_rules_codec.dart';

void main() {
  group('encodeRoutingRules', () {
    test('produces a two-space-indented JSON array in list order', () {
      const List<RoutingRule> rules = <RoutingRule>[
        RoutingRule(name: 'first', ports: '443'),
        RoutingRule(name: 'second', ipCidrs: <String>['10.0.0.0/8']),
      ];
      final String encoded = encodeRoutingRules(rules);
      expect(
        encoded,
        '['
        '\n  {'
        '\n    "enabled": true,'
        '\n    "name": "first",'
        '\n    "action": "proxy",'
        '\n    "domains": [],'
        '\n    "ipCidrs": [],'
        '\n    "ports": "443",'
        '\n    "network": "",'
        '\n    "protocol": "",'
        '\n    "packages": [],'
        '\n    "profileId": "",'
        '\n    "warpMode": "default"'
        '\n  },'
        '\n  {'
        '\n    "enabled": true,'
        '\n    "name": "second",'
        '\n    "action": "proxy",'
        '\n    "domains": [],'
        '\n    "ipCidrs": ['
        '\n      "10.0.0.0/8"'
        '\n    ],'
        '\n    "ports": "",'
        '\n    "network": "",'
        '\n    "protocol": "",'
        '\n    "packages": [],'
        '\n    "profileId": "",'
        '\n    "warpMode": "default"'
        '\n  }'
        '\n]',
      );
    });

    test('encodes the empty list as an empty array', () {
      expect(encodeRoutingRules(const <RoutingRule>[]), '[]');
    });
  });

  group('decodeRoutingRules', () {
    test('round-trips an ordered list 1:1, disabled and all warp modes', () {
      const List<RoutingRule> rules = <RoutingRule>[
        RoutingRule(
          enabled: true,
          name: 'default wrap',
          domains: <String>['a.example'],
        ),
        RoutingRule(
          enabled: false,
          name: 'disabled off',
          action: 'block',
          domains: <String>['b.example'],
          ports: '80',
          warpMode: 'off',
        ),
        RoutingRule(
          enabled: true,
          name: 'direct on',
          action: 'direct',
          ipCidrs: <String>['10.0.0.0/8'],
          protocol: 'dns',
          warpMode: 'on',
        ),
      ];
      final String encoded = encodeRoutingRules(rules);
      final List<RoutingRule> decoded = decodeRoutingRules(encoded);
      expect(decoded, rules);
      expect(decoded.length, rules.length);
      // Order (the priority list) is preserved exactly.
      expect(decoded[0].name, 'default wrap');
      expect(decoded[1].name, 'disabled off');
      expect(decoded[2].name, 'direct on');
      // Round-trip twice: decode(encode(decode(encode))) is stable.
      expect(decodeRoutingRules(encodeRoutingRules(decoded)), rules);
    });

    test('a missing/unknown warpMode normalizes to default, not garbage', () {
      final List<RoutingRule> decoded = decodeRoutingRules(
        jsonEncode(<Object?>[
          <String, Object?>{'name': 'legacy', 'ports': '443'},
          <String, Object?>{'name': 'weird', 'warpMode': 'bypass'},
        ]),
      );
      expect(decoded[0].warpMode, RoutingRule.defaultWarpMode);
      expect(decoded[1].warpMode, RoutingRule.defaultWarpMode);
      expect(decoded[1].name, 'weird');
    });

    test('the empty array is a valid, empty rule file', () {
      expect(decodeRoutingRules('[]'), isEmpty);
      expect(
        decodeRoutingRules(encodeRoutingRules(const <RoutingRule>[])),
        isEmpty,
      );
    });

    test('invalid JSON throws', () {
      expect(() => decodeRoutingRules('{broken'), throwsFormatException);
      expect(() => decodeRoutingRules(''), throwsFormatException);
    });

    test('a non-array top level throws', () {
      for (final String source in <String>[
        '{}',
        'null',
        '42',
        '"rules"',
        'true',
        '{"routingRules": []}',
      ]) {
        expect(
          () => decodeRoutingRules(source),
          throwsFormatException,
          reason: source,
        );
      }
    });

    test('non-rule entries throw (nothing is silently skipped)', () {
      for (final String source in <String>[
        '["garbage"]',
        '[42]',
        '[null]',
        '[[]]',
        '[true]',
        '[{"name": "ok"}, "broken"]',
      ]) {
        expect(
          () => decodeRoutingRules(source),
          throwsFormatException,
          reason: source,
        );
      }
    });
  });
}
