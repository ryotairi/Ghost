// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the Android split tunneling merge: AppSettings
// splitTunnelMode/splitTunnelPackages persistence and the package filters
// `ensureAndroidVpnConfig` writes into the tun inbound it injected.
//
// Behavior under test (config_merge.dart _ensureSplitTunnel):
// - the tunneling app's own package id (appPackageName,
//   `pw.rustyraven.ghost`) is ALWAYS excluded from the tunnel, in every
//   mode: it is either written into `exclude_package` or deliberately
//   omitted from `include_package` (an app missing from the include list
//   is Android-disallowed). Safe with the default gvisor tun stack - the
//   userspace netstack terminates TCP in-process, so the app owns no
//   kernel listener that could be routed out of tun0 once its uid is
//   disallowed (unlike the historical system/mixed stacks);
// - mode 'off' (the default) and unknown mode values write
//   `exclude_package` = the app's own package id alone: the
//   self-exclusion applies even with the feature off;
// - mode 'proxy' writes `include_package` from the picked apps WITHOUT
//   the app's own package id (self is excluded by omission); when nothing
//   else was picked, `exclude_package` = the app's own package id is
//   written instead (an empty include list would mean no per-app filter
//   at all, which would wrongly let self through);
// - mode 'bypass' writes `exclude_package` from the picked apps with the
//   app's own package id kept (force-appended when not listed);
// - exactly ONE of include_package/exclude_package is ever written (the
//   Android VpnService.Builder throws when allowed and disallowed
//   applications are mixed);
// - a profile that carries its OWN tun inbound is never rewritten - no
//   package filter is added to user tun setups at all;
// - only the injected tun entry gains the filter; every other config part
//   (outbounds, route, existing rules) survives unchanged (the
//   settings-driven dns section may still rewrite `dns`, but that step is
//   independent of split tunneling - see test/dns_settings_test.dart).
//
// The persisted package-list loader (AppSettings._splitTunnelPackagesFromJson)
// keeps only `com.example.name`-shaped entries (trimmed, deduped preserving
// order) and, per the settings-layer contract for the NEW list settings, an
// EMPTY list is a valid persisted value that is returned as-is (no
// non-empty fallback).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';
import 'package:ghost_proxy/backend/subscription_parser.dart';

/// A mixed-inbound profile with the usual surrounding sections.
const String _rawConfig =
    '{"log":{"level":"info"},'
    '"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1",'
    '"listen_port":2080}],'
    '"outbounds":[{"type":"selector","tag":"proxy","outbounds":["direct"]},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}],'
    '"final":"proxy"},'
    '"dns":{"servers":[{"type":"local"}]}}';

/// A profile that already carries its own tun inbound (never rewritten).
const String _userTunConfig =
    '{"inbounds":[{"type":"tun","tag":"user-tun","address":["10.0.0.1/24"],'
    '"mtu":1280,"auto_route":true,"strict_route":false,"stack":"system"}],'
    '"outbounds":[{"type":"direct","tag":"direct"}]}';

/// A profile with tun inbound, route flag and dns section all present - the
/// case where every NON-dns step is a no-op with every setting at its
/// default (only the settings-driven dns replacement rewrites the section).
const String _fullyShapedConfig =
    '{"inbounds":[{"type":"tun","tag":"tun-in",'
    '"address":["172.19.0.1/30","fdfe:dcba:9876::1/126"],"mtu":9000,'
    '"auto_route":true,"strict_route":true,"stack":"gvisor"},'
    '{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1",'
    '"listen_port":2080}],'
    '"outbounds":[{"type":"selector","tag":"proxy","outbounds":["direct"]},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"auto_detect_interface":true,'
    '"rules":[{"protocol":"dns","outbound":"dns-out"}],"final":"proxy"},'
    '"dns":{"servers":[{"type":"local"}]}}';

/// Decodes [json0] so tests can assert on the structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// The parsed `inbounds` list of [json0] as plain maps.
List<Map<String, Object?>> _inboundsOf(String json0) {
  final List<Object?> raw = _decode(json0)['inbounds']! as List<Object?>;
  return <Map<String, Object?>>[
    for (final Object? entry in raw) Map<String, Object?>.from(entry! as Map),
  ];
}

/// [ensureAndroidVpnConfig] with the app-default dns settings and a
/// non-empty split-tunnel package list (default dns keeps this file focused
/// on the package filters; the dns shapes are covered elsewhere).
String _resolveAndroid(
  String config, {
  required String splitTunnelMode,
  required List<String> splitTunnelPackages,
  List<RoutingRule> routingRules = const <RoutingRule>[],
}) {
  return ensureAndroidVpnConfig(
    config,
    dnsServers: AppSettings.defaultDnsServers,
    dnsStrategy: AppSettings.defaultDnsStrategy,
    splitTunnelMode: splitTunnelMode,
    splitTunnelPackages: splitTunnelPackages,
    routingRules: routingRules,
  );
}

void main() {
  group('split tunneling - mode off (default)', () {
    test(
      'the default mode is off and the empty default package list applies',
      () {
        const AppSettings settings = AppSettings();
        expect(settings.splitTunnelMode, AppSettings.defaultSplitTunnelMode);
        expect(settings.splitTunnelMode, 'off');
        expect(settings.splitTunnelPackages, isEmpty);
        expect(AppSettings.defaultSplitTunnelPackages, isEmpty);
        expect(AppSettings.splitTunnelModes, <String>[
          'off',
          'proxy',
          'bypass',
        ]);
      },
    );

    test('off mode writes the self-only exclude_package filter', () {
      final String plain = ensureAndroidVpnConfig(
        _rawConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
      );

      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'off',
        splitTunnelPackages: const <String>['com.example.app'],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      expect(tun['type'], 'tun');
      expect(tun.containsKey('include_package'), isFalse);
      // The self-exclusion applies even with the feature off: the app's
      // own package id is the whole exclude list (the user's package list
      // is ignored in off mode).
      expect(tun['exclude_package'], <Object?>[appPackageName]);
      // The default settings (off, empty list) produce the exact same
      // self-exclusion filter, so both outputs stay identical.
      expect(result, plain);
    });

    test('verbatim input: only the settings-driven dns step rewrites', () {
      // Tun, route flag and dns all present: the (default) split-tunnel and
      // rules steps are true no-ops, and the settings-driven dns step swaps
      // the profile-carried dns section for the app-default one (the user's
      // DNS settings always win).
      final Map<String, Object?> expected = _decode(_fullyShapedConfig)
        ..['dns'] = buildDefaultDnsSection();
      expect(
        _decode(
          ensureAndroidVpnConfig(
            _fullyShapedConfig,
            dnsServers: AppSettings.defaultDnsServers,
            dnsStrategy: AppSettings.defaultDnsStrategy,
          ),
        ),
        expected,
      );
    });
  });

  group('split tunneling - mode proxy', () {
    test('include_package = picked apps, the self package stripped', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b', 'com.c.d'],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      // The picked apps only: the tunneling app's own package is excluded
      // from the tunnel by omission (outside the include list means
      // Android-disallowed).
      expect(tun['include_package'], <Object?>['com.a.b', 'com.c.d']);
      expect(tun.containsKey('exclude_package'), isFalse);
    });

    test('the self package is stripped even when the user picked it', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b', appPackageName],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      expect(tun['include_package'], <Object?>['com.a.b']);
      expect(tun.containsKey('exclude_package'), isFalse);
    });

    test('proxy with only the self package picked writes the '
        'self-only exclude_package', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>[appPackageName],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      // With nothing else picked the include list would be empty (no
      // per-app filter at all, which would let self back into the tunnel),
      // so the self-exclusion is written as an exclude list instead.
      expect(tun['exclude_package'], <Object?>[appPackageName]);
      expect(tun.containsKey('include_package'), isFalse);
    });

    test('proxy with an empty package list writes the '
        'self-only exclude_package', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>[],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      expect(tun['exclude_package'], <Object?>[appPackageName]);
      expect(tun.containsKey('include_package'), isFalse);
    });

    test('only the tun entry changes: everything else survives', () {
      final String withOff = ensureAndroidVpnConfig(
        _rawConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
      );
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b'],
      );

      final Map<String, Object?> withOffDecoded = _decode(withOff);
      final Map<String, Object?> resultDecoded = _decode(result);
      // route (rules + final + auto_detect_interface), dns, outbounds and
      // log all survive identically.
      expect(resultDecoded['route'], withOffDecoded['route']);
      expect(resultDecoded['dns'], withOffDecoded['dns']);
      expect(resultDecoded['outbounds'], withOffDecoded['outbounds']);
      expect(resultDecoded['log'], withOffDecoded['log']);
      // The non-tun inbound keeps its exact shape too.
      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      expect(inbounds[1]['type'], 'mixed');
      expect(inbounds[1]['listen_port'], 2080);
    });
  });

  group('split tunneling - mode bypass', () {
    test('exclude_package = picked apps, self kept even when listed', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'bypass',
        splitTunnelPackages: const <String>['com.a.b', appPackageName],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      // The app's own package is force-kept in the exclude list (the
      // tunneling app always bypasses the tunnel), deduped in place.
      expect(tun['exclude_package'], <Object?>['com.a.b', appPackageName]);
      expect(tun.containsKey('include_package'), isFalse);
    });

    test('the self package is force-appended when not listed', () {
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'bypass',
        splitTunnelPackages: const <String>['com.a.b', 'com.c.d'],
      );

      final Map<String, Object?> tun = _inboundsOf(result).first;
      expect(tun['exclude_package'], <Object?>[
        'com.a.b',
        'com.c.d',
        appPackageName,
      ]);
    });
  });

  group('split tunneling - user tun inbound is never touched', () {
    test('proxy mode adds NO package filter to the user tun entry', () {
      final String withOff = ensureAndroidVpnConfig(
        _userTunConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
      );
      final String result = _resolveAndroid(
        _userTunConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b'],
      );

      // The user's tun setup round-trips the same as with the feature off
      // (its own stack kept, no second tun injected, no filters added).
      expect(result, withOff);
      final Map<String, Object?> tun = _inboundsOf(result).single;
      expect(tun['tag'], 'user-tun');
      expect(tun.containsKey('include_package'), isFalse);
      expect(tun.containsKey('exclude_package'), isFalse);
    });

    test('bypass mode adds NO package filter to the user tun entry', () {
      final String withOff = ensureAndroidVpnConfig(
        _userTunConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
      );
      final String result = _resolveAndroid(
        _userTunConfig,
        splitTunnelMode: 'bypass',
        splitTunnelPackages: const <String>['com.a.b'],
      );

      expect(result, withOff);
    });

    test('the route/dns guarantees still apply alongside (not verbatim)', () {
      final String result = _resolveAndroid(
        _userTunConfig,
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b'],
      );

      expect(
        (_decode(result)['route']! as Map)['auto_detect_interface'],
        isTrue,
      );
      expect(_decode(result)['dns'], isNotNull);
    });
  });

  group('split tunneling - garbage input', () {
    test('non-JSON and non-object input stays verbatim', () {
      for (final String raw in <String>['not json', '', '{broken', '3', '[]']) {
        expect(
          _resolveAndroid(
            raw,
            splitTunnelMode: 'proxy',
            splitTunnelPackages: const <String>['com.a.b'],
          ),
          raw,
        );
      }
    });

    test('an unknown mode value behaves like off', () {
      final String plain = ensureAndroidVpnConfig(
        _rawConfig,
        dnsServers: AppSettings.defaultDnsServers,
        dnsStrategy: AppSettings.defaultDnsStrategy,
      );
      final String result = _resolveAndroid(
        _rawConfig,
        splitTunnelMode: 'sideways',
        splitTunnelPackages: const <String>['com.a.b'],
      );
      expect(result, plain);
      // Even a sideways mode still writes the self-exclusion filter (its
      // user package list is ignored).
      final Map<String, Object?> tun = _inboundsOf(result).first;
      expect(tun['exclude_package'], <Object?>[appPackageName]);
    });
  });

  group('AppSettings split tunnel fields', () {
    test('round-trips mode and packages through toJson/fromJson', () {
      const AppSettings original = AppSettings(
        splitTunnelMode: 'bypass',
        splitTunnelPackages: <String>['com.a.b', 'com.c.d'],
      );
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(restored.splitTunnelMode, 'bypass');
      expect(restored.splitTunnelPackages, <String>['com.a.b', 'com.c.d']);
    });

    test('missing mode normalizes to off; garbage modes too', () {
      expect(AppSettings.fromJson(<String, Object?>{}).splitTunnelMode, 'off');
      expect(
        AppSettings.fromJson(<String, Object?>{'splitTunnelMode': 'PROXY'})
            .splitTunnelMode,
        'off',
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'splitTunnelMode': 42})
            .splitTunnelMode,
        'off',
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'splitTunnelMode': null})
            .splitTunnelMode,
        'off',
      );
    });

    test('package list keeps only `com.example.name`-shaped entries, '
        'trimmed, deduped preserving order', () {
      final List<String> packages = AppSettings.fromJson(<String, Object?>{
        'splitTunnelPackages': <Object?>[
          '  com.a.b ',
          'com.a.b',
          '1com.invalid', // letter-leading required
          'com', // a bare segment: the dot is required
          'com.a..b', // empty segment
          'com-.a-b', // dash not allowed
          'lower.with09_',
          'Upper.With',
          42,
          '',
        ],
      }).splitTunnelPackages;

      expect(packages, <String>['com.a.b', 'lower.with09_', 'Upper.With']);
    });

    test('an EMPTY package list persists and stays empty (no fallback)', () {
      final AppSettings empty = AppSettings.fromJson(const <String, Object?>{
        'splitTunnelPackages': <Object?>[],
      });
      expect(empty.splitTunnelPackages, isEmpty);
      // Round trip keeps the empty list (feature off).
      expect(AppSettings.fromJson(empty.toJson()).splitTunnelPackages, isEmpty);
      // A non-list raw value falls back to the (equally empty) default.
      expect(
        AppSettings.fromJson(<String, Object?>{
          'splitTunnelPackages': 'com.a.b',
        }).splitTunnelPackages,
        isEmpty,
      );
    });

    test('copyWith of split fields touches only the split fields', () {
      const AppSettings settings = AppSettings();
      final AppSettings updated = settings.copyWith(
        splitTunnelMode: 'proxy',
        splitTunnelPackages: const <String>['com.a.b'],
      );
      expect(updated.splitTunnelMode, 'proxy');
      expect(updated.splitTunnelPackages, <String>['com.a.b']);
      expect(updated.dnsServers, settings.dnsServers);
      expect(updated.tunStack, settings.tunStack);
      expect(updated.routingRules, settings.routingRules);
      // Unrelated copyWith leaves the split fields untouched.
      final AppSettings other = settings.copyWith(clashSecret: 's');
      expect(other.splitTunnelMode, settings.splitTunnelMode);
      expect(other.splitTunnelPackages, settings.splitTunnelPackages);
    });
  });
}
