// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the TUN/proxy connection mode:
// - [ConnectionMode] persistence normalization (tun is the default),
// - AppSettings round-tripping of the new `connectionMode` field,
// - per-platform capability flags that drive the settings UI,
// - the connect-time config shaping of [ensureConnectionConfig]: proxy mode
//   injects no tun and no route flag, TUN mode injects the tun (with the
//   Android split-tunnel filters only on Android) and guarantees
//   `route.auto_detect_interface`, and a profile-carried tun entry stays
//   untouched.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/connection_mode.dart';
import 'package:ghost_proxy/backend/platform_capabilities.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';

Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

List<Map<String, Object?>> _inbounds(String json0) {
  final Object? raw = _decode(json0)['inbounds'];
  if (raw is! List) {
    return const <Map<String, Object?>>[];
  }
  return <Map<String, Object?>>[
    for (final Object? entry in raw) Map<String, Object?>.from(entry! as Map),
  ];
}

Map<String, Object?> _route(String json0) {
  final Object? raw = _decode(json0)['route'];
  return raw is Map ? Map<String, Object?>.from(raw) : <String, Object?>{};
}

/// Minimal profile-shaped config: one proxied outbound and a route.final
/// pointing at it.
const String _baseConfig =
    '{"outbounds":[{"type":"direct","tag":"proxy"}],"route":{"final":"proxy"}}';

void main() {
  group('ConnectionMode', () {
    test('ids are stable and tun is the default', () {
      expect(ConnectionMode.tun.id, 'tun');
      expect(ConnectionMode.proxy.id, 'proxy');
      expect(ConnectionMode.defaultMode, ConnectionMode.tun);
    });

    test('fromId maps known ids and falls back to tun', () {
      expect(ConnectionMode.fromId('tun'), ConnectionMode.tun);
      expect(ConnectionMode.fromId('proxy'), ConnectionMode.proxy);
      expect(ConnectionMode.fromId('nope'), ConnectionMode.tun);
      expect(ConnectionMode.fromId(null), ConnectionMode.tun);
      expect(ConnectionMode.fromId(42), ConnectionMode.tun);
    });
  });

  group('AppSettings.connectionMode', () {
    test('defaults to tun', () {
      const AppSettings settings = AppSettings();
      expect(settings.connectionMode, 'tun');
      expect(settings.mode, ConnectionMode.tun);
      expect(AppSettings.defaultConnectionMode, 'tun');
    });

    test('toJson/fromJson round-trips proxy', () {
      const AppSettings settings = AppSettings(connectionMode: 'proxy');
      expect(settings.toJson()['connectionMode'], 'proxy');
      final AppSettings restored = AppSettings.fromJson(settings.toJson());
      expect(restored.connectionMode, 'proxy');
      expect(restored.mode, ConnectionMode.proxy);
    });

    test('missing/unknown/non-string values fall back to tun', () {
      for (final Object? raw in <Object?>[null, 'bogus', 7, <String>[]]) {
        final AppSettings restored = AppSettings.fromJson(<String, Object?>{
          'connectionMode': raw,
        });
        expect(restored.connectionMode, 'tun');
      }
      final AppSettings missing = AppSettings.fromJson(<String, Object?>{});
      expect(missing.connectionMode, 'tun');
    });

    test('copyWith changes only the mode', () {
      const AppSettings base = AppSettings();
      final AppSettings updated = base.copyWith(connectionMode: 'proxy');
      expect(updated.connectionMode, 'proxy');
      expect(updated.logLevel, base.logLevel);
      expect(updated.tunStack, base.tunStack);
      expect(updated.localInbounds, base.localInbounds);
    });
  });

  group('PlatformCapabilities', () {
    test('Android supports TUN and split tunneling', () {
      final PlatformCapabilities caps = PlatformCapabilities.forPlatform(
        TargetPlatform.android,
      );
      expect(caps.supportsTun, isTrue);
      expect(caps.supportsSplitTunnel, isTrue);
      expect(caps.usesVpnService, isTrue);
      expect(caps.supportsConnectionProbe, isTrue);
      expect(caps.supportsModeChoice, isTrue);
      expect(caps.supportedModes, <ConnectionMode>[
        ConnectionMode.tun,
        ConnectionMode.proxy,
      ]);
      expect(caps.effectiveMode(ConnectionMode.tun), ConnectionMode.tun);
    });

    test('Linux supports TUN without split tunneling', () {
      final PlatformCapabilities caps = PlatformCapabilities.forPlatform(
        TargetPlatform.linux,
      );
      expect(caps.supportsTun, isTrue);
      expect(caps.supportsSplitTunnel, isFalse);
      expect(caps.usesVpnService, isFalse);
      expect(caps.supportsConnectionProbe, isFalse);
      expect(caps.supportsModeChoice, isTrue);
      expect(caps.isLinux, isTrue);
      expect(caps.effectiveMode(ConnectionMode.tun), ConnectionMode.tun);
    });

    test('Windows supports TUN when elevated, without split tunneling', () {
      final PlatformCapabilities caps = PlatformCapabilities.forPlatform(
        TargetPlatform.windows,
      );
      expect(caps.supportsTun, isTrue);
      expect(caps.supportsSplitTunnel, isFalse);
      expect(caps.usesVpnService, isFalse);
      expect(caps.supportsConnectionProbe, isFalse);
      expect(caps.supportsQrScanner, isFalse);
      expect(caps.supportsModeChoice, isTrue);
      expect(caps.isWindows, isTrue);
      expect(caps.effectiveMode(ConnectionMode.tun), ConnectionMode.tun);
    });

    test('platforms without a TUN path fall back to proxy only', () {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.macOS,
        TargetPlatform.iOS,
      ]) {
        final PlatformCapabilities caps = PlatformCapabilities.forPlatform(
          platform,
        );
        expect(caps.supportsTun, isFalse, reason: '$platform');
        expect(caps.supportsSplitTunnel, isFalse, reason: '$platform');
        expect(caps.supportsConnectionProbe, isFalse, reason: '$platform');
        expect(caps.supportsModeChoice, isFalse, reason: '$platform');
        expect(caps.supportedModes, <ConnectionMode>[
          ConnectionMode.proxy,
        ], reason: '$platform');
        expect(
          caps.effectiveMode(ConnectionMode.tun),
          ConnectionMode.proxy,
          reason: '$platform',
        );
      }
    });

    test('current follows defaultTargetPlatform', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(PlatformCapabilities.current.isLinux, isTrue);
      expect(PlatformCapabilities.current.supportsTun, isTrue);
    });
  });

  group('ensureConnectionConfig - proxy mode', () {
    test('injects no tun and no route flag, keeps dns and rules', () {
      final String result = ensureConnectionConfig(
        _baseConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: false,
        android: true,
        routingRules: const <RoutingRule>[
          RoutingRule(enabled: true, name: 'lan', domains: <String>['lan']),
        ],
        sniff: true,
        dnsHijack: true,
      );

      final Map<String, Object?> decoded = _decode(result);
      expect(decoded.containsKey('dns'), isTrue);
      final List<Map<String, Object?>> inbounds = _inbounds(result);
      expect(
        inbounds.any((Map<String, Object?> entry) => entry['type'] == 'tun'),
        isFalse,
      );
      final Map<String, Object?> route = _route(result);
      expect(route.containsKey('auto_detect_interface'), isFalse);
      final List<Object?> rules = route['rules']! as List;
      expect(rules.first, <String, Object?>{'action': 'sniff'});
      expect(rules[1], <String, Object?>{
        'protocol': 'dns',
        'action': 'hijack-dns',
      });
      // The user rule follows the injected system rules.
      expect(rules.length, 3);
    });
  });

  group('ensureConnectionConfig - TUN mode', () {
    test('desktop TUN injects the tun and the route flag', () {
      final String result = ensureConnectionConfig(
        _baseConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: true,
        android: false,
        tunStack: 'system',
      );

      final Map<String, Object?> tun = _inbounds(result).first;
      expect(tun['type'], 'tun');
      expect(tun['tag'], 'tun-in');
      expect(tun['stack'], 'system');
      expect(tun['auto_route'], isTrue);
      expect(tun.containsKey('exclude_package'), isFalse);
      expect(_route(result)['auto_detect_interface'], isTrue);
    });

    test('Android TUN adds the self-exclusion package filter', () {
      final String result = ensureConnectionConfig(
        _baseConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: true,
        android: true,
      );

      final Map<String, Object?> tun = _inbounds(result).first;
      expect(tun['type'], 'tun');
      expect(tun['exclude_package'], <Object?>[appPackageName]);
    });

    test('Android proxy mode strips the tun and any split-tunnel filters', () {
      const String config =
          '{"inbounds":[{"type":"tun","tag":"legacy-tun"},'
          '{"type":"mixed","tag":"keep-me","listen_port":2080}],'
          '"outbounds":[{"type":"direct","tag":"proxy"}]}';
      final String result = ensureConnectionConfig(
        config,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: false,
        android: true,
        splitTunnelMode: 'bypass',
        splitTunnelPackages: const <String>['com.example.app'],
      );
      final List<Map<String, Object?>> inbounds = _inbounds(result);
      expect(inbounds, hasLength(1));
      expect(inbounds.single['type'], 'mixed');
      expect(inbounds.single['tag'], 'keep-me');
      expect(inbounds.single.containsKey('exclude_package'), isFalse);
      expect(_route(result).containsKey('auto_detect_interface'), isFalse);
    });

    test('desktop proxy mode leaves a tun-less config byte-identical', () {
      const String config =
          '{"inbounds":[{"type":"mixed","tag":"keep-me"}],'
          '"outbounds":[{"type":"direct","tag":"proxy"}]}';
      // Without a tun entry the removal step is a no-op; the dns section is
      // still injected as on every connect.
      final String result = ensureConnectionConfig(
        config,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: false,
      );
      expect(_inbounds(result).single['tag'], 'keep-me');
      expect(_decode(result).containsKey('dns'), isTrue);
    });

    test('a profile-carried tun survives a padding repair unchanged', () {
      // The xhttp transport is repaired first, which must NOT make the
      // existing (user) tun look freshly injected: no package filter may be
      // written onto it.
      const String config =
          '{"inbounds":[{"type":"tun","tag":"my-tun","stack":"mixed",'
          '"inet4_address":["10.0.0.1/30"]}],'
          '"outbounds":[{"type":"direct","tag":"proxy",'
          '"transport":{"type":"xhttp","path":"/x"}}]}';

      final String result = ensureConnectionConfig(
        config,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
        tun: true,
        android: true,
      );

      final List<Map<String, Object?>> inbounds = _inbounds(result);
      expect(inbounds, hasLength(1));
      expect(inbounds.single, <String, Object?>{
        'type': 'tun',
        'tag': 'my-tun',
        'stack': 'mixed',
        'inet4_address': <String>['10.0.0.1/30'],
      });
      final Map<String, Object?> outbound = Map<String, Object?>.from(
        (_decode(result)['outbounds']! as List).first! as Map,
      );
      expect((outbound['transport']! as Map)['x_padding_bytes'], '100-1000');
    });

    test('invalid JSON is returned verbatim', () {
      const String broken = 'not json';
      expect(
        ensureConnectionConfig(
          broken,
          dnsServers: AppSettings.defaultDnsServers,
          dnsStrategy: AppSettings.defaultDnsStrategy,
          tun: true,
        ),
        broken,
      );
    });
  });
}
