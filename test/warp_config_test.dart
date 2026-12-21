// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the persisted WARP exit feature:
// - WarpSettings (lib/backend/app_settings.dart): defaults, normalization
//   (unknown modes -> defaults, out-of-range port/generation -> 0,
//   generation lift on configured states, enabled forced off when
//   configured is false, trimmed strings) and AppSettings JSON round-trip;
// - ensureWarpConfig (lib/backend/config_merge.dart): disabled/
//   unconfigured/malformed input verbatim, WireGuard and MASQUE wrapper
//   emission (fields, detours, cache flags, no listen_port), per-upstream
//   wrappers for rules targeting other injected profiles, untouched
//   direct/reject rules and selector membership, no double-wrapping of
//   existing warp/masque/direct finals, idempotence and tag collision
//   handling, cache_file custom key survival, and invalid-shape
//   pass-through; the per-rule opt-out block (routingRules with warpMode
//   'off', built via ensureUserRouteRules) is covered in the
//   "ensureWarpConfig - per-rule opt-out (routingRules)" group.
//
// Pure Dart tests: no network, no engine.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/routing_rule.dart';

/// Decodes [json0] so tests can assert on the structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// A minimal config shaped like the effective config after the connect
/// merge: mixed inbound, selector `proxy` + `direct` outbounds, a dns rule,
/// final -> proxy.
const String _baseConfig =
    '{"log":{"level":"info"},'
    '"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1",'
    '"listen_port":2080}],'
    '"outbounds":[{"type":"selector","tag":"proxy","outbounds":["direct"]},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}],'
    '"final":"proxy"}}';

/// The default wireguard WARP settings, enabled.
const WarpSettings _wgEnabled = WarpSettings(
  enabled: true,
  configured: true,
  generation: 3,
);

/// The default masque WARP settings, enabled (h3).
const WarpSettings _masqueH3 = WarpSettings(
  enabled: true,
  configured: true,
  generation: 1,
  mode: 'masque',
);

/// The masque WARP settings with the h2 HTTP mode.
const WarpSettings _masqueH2 = WarpSettings(
  enabled: true,
  configured: true,
  generation: 1,
  mode: 'masque',
  masqueHttpMode: 'h2',
);

/// The `endpoints` list of [json0] as plain maps.
List<Map<String, Object?>> _endpointsOf(String json0) {
  final Object? raw = _decode(json0)['endpoints'];
  expect(raw, isA<List>());
  return <Map<String, Object?>>[
    for (final Object? entry in raw! as List<Object?>)
      Map<String, Object?>.from(entry! as Map),
  ];
}

/// The `outbounds` list of [json0] as plain maps.
List<Map<String, Object?>> _outboundsOf(String json0) {
  final Object? raw = _decode(json0)['outbounds'];
  expect(raw, isA<List>());
  return <Map<String, Object?>>[
    for (final Object? entry in raw! as List<Object?>)
      Map<String, Object?>.from(entry! as Map),
  ];
}

/// The `experimental.cache_file` object of [json0].
Map<String, Object?> _cacheFileOf(String json0) {
  final Map<String, Object?> experimental =
      _decode(json0)['experimental']! as Map<String, Object?>;
  return Map<String, Object?>.from(
    experimental['cache_file']! as Map<String, Object?>,
  );
}

void main() {
  group('WarpSettings model', () {
    test('defaults: off, wireguard, h3, empty endpoint, automatic port', () {
      const WarpSettings settings = WarpSettings();
      expect(settings.enabled, isFalse);
      expect(settings.configured, isFalse);
      expect(settings.generation, 0);
      expect(settings.mode, 'wireguard');
      expect(settings.mode, WarpSettings.defaultMode);
      expect(settings.masqueHttpMode, 'h3');
      expect(settings.masqueHttpMode, WarpSettings.defaultMasqueHttpMode);
      expect(settings.endpoint, '');
      expect(settings.port, 0);
      expect(settings.masqueSni, '');
      expect(settings.isMasque, isFalse);
      expect(settings.useHttp2, isFalse);
      expect(WarpSettings.modes, <String>['wireguard', 'masque']);
      expect(WarpSettings.masqueHttpModes, <String>['h3', 'h2']);
    });

    test('isMasque and useHttp2 getters', () {
      const WarpSettings masque = WarpSettings(mode: 'masque');
      expect(masque.isMasque, isTrue);
      expect(masque.useHttp2, isFalse); // h3 default
      const WarpSettings h2 = WarpSettings(
        mode: 'masque',
        masqueHttpMode: 'h2',
      );
      expect(h2.useHttp2, isTrue);
      // Only h2 is http2.
      const WarpSettings weird = WarpSettings(masqueHttpMode: 'h1');
      expect(weird.useHttp2, isFalse);
    });

    test('copyWith touches only the given fields', () {
      const WarpSettings settings = WarpSettings();
      final WarpSettings updated = settings.copyWith(
        enabled: true,
        configured: true,
        generation: 5,
        mode: 'masque',
        masqueHttpMode: 'h2',
        endpoint: 'engage.cloudflareclient.com',
        port: 2408,
        masqueSni: 'example.com',
      );
      expect(updated.enabled, isTrue);
      expect(updated.configured, isTrue);
      expect(updated.generation, 5);
      expect(updated.mode, 'masque');
      expect(updated.masqueHttpMode, 'h2');
      expect(updated.endpoint, 'engage.cloudflareclient.com');
      expect(updated.port, 2408);
      expect(updated.masqueSni, 'example.com');
      // Nothing else changed.
      final WarpSettings other = settings.copyWith(enabled: true);
      expect(other.configured, settings.configured);
      expect(other.mode, settings.mode);
      expect(other.endpoint, settings.endpoint);
      expect(updated == updated.copyWith(), isTrue);
      expect(updated.hashCode, updated.copyWith().hashCode);
    });

    test('fromJson: unknown modes fall back, port/generation clamped', () {
      final WarpSettings loaded = WarpSettings.fromJson(<String, Object?>{
        'enabled': true,
        'configured': true,
        'generation': 7,
        'mode': 'openvpn', // unknown -> wireguard
        'masqueHttpMode': 'ws', // unknown -> h3
        'endpoint': ' foo.example ', // trimmed
        'port': 70000, // out of range -> 0
        'masqueSni': ' bar.example ', // trimmed
      });
      expect(loaded.mode, 'wireguard');
      expect(loaded.masqueHttpMode, 'h3');
      expect(loaded.endpoint, 'foo.example');
      expect(loaded.port, 0);
      expect(loaded.masqueSni, 'bar.example');
      expect(loaded.enabled, isTrue);

      final WarpSettings negative = WarpSettings.fromJson(<String, Object?>{
        'configured': true,
        'generation': -4,
        'port': -1,
      });
      expect(negative.generation, 1); // configured lift: -4 <= 0 -> 1
      expect(negative.port, 0);

      final WarpSettings portTypes = WarpSettings.fromJson(<String, Object?>{
        'port': '2408',
      });
      expect(portTypes.port, 0); // non-int -> 0
    });

    test('generation: 0 stays 0 when unconfigured, lifts to 1 when '
        'configured', () {
      final WarpSettings unset = WarpSettings.fromJson(<String, Object?>{});
      expect(unset.generation, 0);
      final WarpSettings configured = WarpSettings.fromJson(<String, Object?>{
        'configured': true,
      });
      expect(configured.generation, 1);
      // An explicit 0 (or negative) generation lifts to 1 when configured:
      // every configured state carries a positive generation.
      final WarpSettings zero = WarpSettings.fromJson(<String, Object?>{
        'configured': true,
        'generation': 0,
      });
      expect(zero.generation, 1);
      final WarpSettings negative = WarpSettings.fromJson(<String, Object?>{
        'configured': true,
        'generation': -4,
      });
      expect(negative.generation, 1);
      final WarpSettings explicit = WarpSettings.fromJson(<String, Object?>{
        'configured': true,
        'generation': 42,
      });
      expect(explicit.generation, 42);
      // A non-int generation on an unconfigured state stays 0.
      final WarpSettings garbage = WarpSettings.fromJson(<String, Object?>{
        'generation': '5',
      });
      expect(garbage.generation, 0);
    });

    test('enabled is forced false when configured is false', () {
      final WarpSettings loaded = WarpSettings.fromJson(<String, Object?>{
        'enabled': true,
        'configured': false,
      });
      expect(loaded.enabled, isFalse);
      expect(loaded.configured, isFalse);
      // Both true round-trips enabled.
      final WarpSettings on = WarpSettings.fromJson(<String, Object?>{
        'enabled': true,
        'configured': true,
      });
      expect(on.enabled, isTrue);
      expect(on.configured, isTrue);
    });

    test('fromJson tolerates non-map input', () {
      expect(WarpSettings.fromJson(null), const WarpSettings());
      expect(WarpSettings.fromJson('warp'), const WarpSettings());
      expect(WarpSettings.fromJson(42), const WarpSettings());
      expect(WarpSettings.fromJson(<Object?>['enabled']), const WarpSettings());
    });

    test('toJson uses the documented keys', () {
      const WarpSettings settings = WarpSettings(
        enabled: true,
        configured: true,
        generation: 2,
        mode: 'masque',
        masqueHttpMode: 'h2',
        endpoint: 'warp.example',
        port: 443,
        masqueSni: 'sni.example',
      );
      expect(settings.toJson(), <String, Object?>{
        'enabled': true,
        'configured': true,
        'generation': 2,
        'mode': 'masque',
        'masqueHttpMode': 'h2',
        'endpoint': 'warp.example',
        'port': 443,
        'masqueSni': 'sni.example',
      });
    });

    test('AppSettings JSON round-trips the warp field', () {
      const AppSettings original = AppSettings(
        warp: WarpSettings(
          enabled: true,
          configured: true,
          generation: 9,
          mode: 'masque',
          masqueHttpMode: 'h2',
          endpoint: 'host.example',
          port: 8443,
          masqueSni: 'sni.example',
        ),
      );
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(restored.warp, original.warp);
      expect(restored.warp.enabled, isTrue);
      expect(restored.warp.generation, 9);
      expect(restored.warp.mode, 'masque');
      expect(restored.warp.masqueHttpMode, 'h2');
      expect(restored.warp.endpoint, 'host.example');
      expect(restored.warp.port, 8443);
      expect(restored.warp.masqueSni, 'sni.example');

      // Defaults round-trip too.
      const AppSettings defaults = AppSettings();
      final AppSettings restoredDefaults = AppSettings.fromJson(
        defaults.toJson(),
      );
      expect(restoredDefaults.warp, const WarpSettings());
      // Pre-existing blobs without the key load the default.
      expect(
        AppSettings.fromJson(<String, Object?>{
          'clashApiUrl': 'http://127.0.0.1:9090',
        }).warp,
        const WarpSettings(),
      );
      // A non-map warp value is tolerated (defaults).
      expect(
        AppSettings.fromJson(<String, Object?>{'warp': 'broken'}).warp,
        const WarpSettings(),
      );
    });

    test('AppSettings copyWith(warp:) touches only warp', () {
      const AppSettings settings = AppSettings();
      final WarpSettings warp = WarpSettings(
        enabled: true,
        configured: true,
        generation: 4,
      );
      final AppSettings updated = settings.copyWith(warp: warp);
      expect(updated.warp, warp);
      expect(updated.dnsServers, settings.dnsServers);
      expect(updated.sniffEnabled, settings.sniffEnabled);
      // Unrelated copyWith leaves warp untouched.
      final AppSettings other = settings.copyWith(clashSecret: 's');
      expect(other.warp, settings.warp);
    });
  });

  group('ensureWarpConfig - off/unconfigured/malformed passthrough', () {
    test('disabled settings return the input verbatim', () {
      const WarpSettings off = WarpSettings(
        enabled: false,
        configured: true,
        generation: 2,
      );
      expect(ensureWarpConfig(_baseConfig, warp: off), _baseConfig);
      // Configured-but-disabled behaves like off.
      const WarpSettings unset = WarpSettings(enabled: false);
      expect(ensureWarpConfig(_baseConfig, warp: unset), _baseConfig);
    });

    test('enabled-but-unconfigured returns the input verbatim', () {
      const WarpSettings notConfigured = WarpSettings(
        enabled: true,
        configured: false,
        generation: 1,
      );
      expect(ensureWarpConfig(_baseConfig, warp: notConfigured), _baseConfig);
    });

    test('non-JSON and non-object input return verbatim', () {
      for (final String raw in <String>[
        'not json',
        '',
        '{broken',
        '3',
        '[]',
        '"str"',
      ]) {
        expect(ensureWarpConfig(raw, warp: _wgEnabled), raw);
      }
    });
  });

  group('ensureWarpConfig - wireguard mode', () {
    test('wraps the default proxy: fields, detours, final, cache flag', () {
      final String result = ensureWarpConfig(_baseConfig, warp: _wgEnabled);

      final List<Map<String, Object?>> endpoints = _endpointsOf(result);
      expect(endpoints, hasLength(1));
      final Map<String, Object?> endpoint = endpoints.single;
      expect(endpoint['type'], 'warp');
      expect(endpoint['tag'], 'ghost-warp-g3-wireguard-0');
      expect(endpoint['detour'], 'proxy');
      expect(endpoint['persistent_keepalive_interval'], 10);
      final Map<String, Object?> profile =
          endpoint['profile']! as Map<String, Object?>;
      expect(profile, <String, Object?>{'detour': 'proxy'});
      // Address/port only emitted when configured; here neither is set.
      expect(endpoint.containsKey('address'), isFalse);
      expect(endpoint.containsKey('port'), isFalse);
      // Never a listen_port, never a credential recreation.
      expect(endpoint.containsKey('listen_port'), isFalse);

      // route.final repointed at the wrapper.
      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      // The dns rule is untouched.
      final List<Object?> rules = route['rules']! as List<Object?>;
      expect(rules, hasLength(1));
      final Map<String, Object?> dnsRule = Map<String, Object?>.from(
        rules.first! as Map,
      );
      expect(dnsRule['protocol'], 'dns');
      expect(dnsRule['outbound'], 'dns-out');

      // Outbounds unchanged: the wrapper lives in endpoints.
      expect(_outboundsOf(result), _outboundsOf(_baseConfig));

      // Cache flag for the wireguard transport.
      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['enabled'], isTrue);
      expect(cacheFile['store_warp_config'], isTrue);
      expect(cacheFile.containsKey('store_masque_config'), isFalse);
    });

    test('optional endpoint address and port are emitted when set', () {
      final String result = ensureWarpConfig(
        _baseConfig,
        warp: _wgEnabled.copyWith(endpoint: '162.159.192.1', port: 2408),
      );
      final Map<String, Object?> endpoint = _endpointsOf(result).single;
      expect(endpoint['address'], '162.159.192.1');
      expect(endpoint['port'], 2408);
    });

    test('no listen_port is ever emitted even with an explicit port', () {
      final String result = ensureWarpConfig(
        _baseConfig,
        warp: _wgEnabled.copyWith(port: 500),
      );
      final Map<String, Object?> endpoint = _endpointsOf(result).single;
      expect(endpoint['port'], 500);
      expect(endpoint.containsKey('listen_port'), isFalse);
    });
  });

  group('ensureWarpConfig - masque mode', () {
    test('h3: use_http2 false, store_masque_config, outbounds placement', () {
      final String result = ensureWarpConfig(_baseConfig, warp: _masqueH3);

      // MASQUE wrappers live in outbounds; no endpoints key is created.
      final Map<String, Object?> decoded = _decode(result);
      expect(decoded.containsKey('endpoints'), isFalse);
      final List<Map<String, Object?>> outbounds = _outboundsOf(result);
      expect(outbounds, hasLength(_outboundsOf(_baseConfig).length + 1));
      final Map<String, Object?> masque = outbounds.last;
      expect(masque['type'], 'masque');
      expect(masque['tag'], 'ghost-warp-g1-masque-0');
      expect(masque['detour'], 'proxy');
      expect(masque['use_http2'], isFalse);
      expect(masque['profile'], <String, Object?>{'detour': 'proxy'});
      expect(masque.containsKey('address'), isFalse);
      expect(masque.containsKey('port'), isFalse);
      expect(masque.containsKey('tls'), isFalse);

      final Map<String, Object?> route =
          decoded['route']! as Map<String, Object?>;
      expect(route['final'], 'ghost-warp-g1-masque-0');

      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['enabled'], isTrue);
      expect(cacheFile['store_masque_config'], isTrue);
      expect(cacheFile.containsKey('store_warp_config'), isFalse);
    });

    test('h2: use_http2 true', () {
      final String result = ensureWarpConfig(_baseConfig, warp: _masqueH2);
      final Map<String, Object?> masque = _outboundsOf(result).last;
      expect(masque['tag'], 'ghost-warp-g1-masque-0');
      expect(masque['use_http2'], isTrue);
      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['store_masque_config'], isTrue);
    });

    test('optional endpoint address, port and SNI are emitted when set', () {
      final String result = ensureWarpConfig(
        _baseConfig,
        warp: _masqueH2.copyWith(
          endpoint: 'warp.example',
          port: 8443,
          masqueSni: 'sni.example',
        ),
      );
      final Map<String, Object?> masque = _outboundsOf(result).last;
      expect(masque['address'], 'warp.example');
      expect(masque['port'], 8443);
      final Map<String, Object?> tls = masque['tls']! as Map<String, Object?>;
      expect(tls, <String, Object?>{'server_name': 'sni.example'});
    });

    test('a blank SNI emits no tls object', () {
      final String result = ensureWarpConfig(
        _baseConfig,
        warp: _masqueH3.copyWith(masqueSni: '   '),
      );
      final Map<String, Object?> masque = _outboundsOf(result).last;
      expect(masque.containsKey('tls'), isFalse);

      final String trimmed = ensureWarpConfig(
        _baseConfig,
        warp: _masqueH3.copyWith(masqueSni: ' sni.example '),
      );
      expect(
        (_outboundsOf(trimmed).last['tls']! as Map)['server_name'],
        'sni.example',
      );
    });
  });

  group('ensureWarpConfig - multiple upstreams and per-profile rules', () {
    /// A config as the connect merge produces BEFORE the WARP step when a
    /// user rule routes another domain through the injected
    /// `ghost-prof-p1-shadowsocks` selector: the default selector `proxy`
    /// is final, and a second rule targets the injected profile selector.
    const String withProfileRule =
        '{"inbounds":[{"type":"mixed","tag":"mixed-in"}],'
        '"outbounds":['
        '{"type":"selector","tag":"proxy","outbounds":["direct"]},'
        '{"type":"shadowsocks","tag":"ghost-prof-p1-shadowsocks",'
        '"server":"1.2.3.4","server_port":8388},'
        '{"type":"direct","tag":"direct"}],'
        '"route":{"rules":['
        '{"protocol":"dns","outbound":"dns-out"},'
        '{"domain_suffix":[".work.example"],'
        '"outbound":"ghost-prof-p1-shadowsocks"}'
        '],"final":"proxy"}}';

    test('each upstream gets its own wrapper; rules keep their first hop', () {
      final String result = ensureWarpConfig(withProfileRule, warp: _wgEnabled);

      final List<Map<String, Object?>> endpoints = _endpointsOf(result);
      // route.final (proxy) first, then the rule target in rule order.
      expect(endpoints, hasLength(2));
      final Map<String, Object?> first = endpoints[0];
      final Map<String, Object?> second = endpoints[1];
      expect(first['tag'], 'ghost-warp-g3-wireguard-0');
      expect(first['detour'], 'proxy');
      expect(first['profile'], <String, Object?>{'detour': 'proxy'});
      expect(second['tag'], 'ghost-warp-g3-wireguard-1');
      expect(second['detour'], 'ghost-prof-p1-shadowsocks');
      expect(second['profile'], <String, Object?>{
        'detour': 'ghost-prof-p1-shadowsocks',
      });

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      final List<Object?> rules = route['rules']! as List<Object?>;
      expect(rules, hasLength(2));
      final Map<String, Object?> dnsRule = rules[0]! as Map<String, Object?>;
      final Map<String, Object?> profileRule =
          rules[1]! as Map<String, Object?>;
      // direct/reject (here dns-out) rules are unchanged.
      expect(dnsRule['outbound'], 'dns-out');
      expect(dnsRule['protocol'], 'dns');
      // The profile rule keeps its matcher and points at its own wrapper.
      expect(profileRule['domain_suffix'], <Object?>['.work.example']);
      expect(profileRule['outbound'], 'ghost-warp-g3-wireguard-1');

      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['store_warp_config'], isTrue);
    });

    test('selector member lists are untouched (no wrapper inside)', () {
      final String result = ensureWarpConfig(withProfileRule, warp: _wgEnabled);
      final List<Map<String, Object?>> outbounds = _outboundsOf(result);
      final Map<String, Object?> proxy = outbounds.firstWhere(
        (Map<String, Object?> e) => e['tag'] == 'proxy',
      );
      expect(proxy['outbounds'], <Object?>['direct']);
      // The injected profile selector... is a leaf shadowsocks here; the
      // default selector's membership must not have gained a wrapper.
      expect(
        outbounds.any(
          (Map<String, Object?> e) =>
              e['type'] == 'selector' &&
              (e['outbounds']! as List<Object?>).contains(
                'ghost-warp-g3-wireguard-0',
              ),
        ),
        isFalse,
      );
    });

    test('a selector TARGET of a route gets its own wrapper but keeps '
        'its members and default', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["direct"],'
          '"default":"direct"},'
          '{"type":"selector","tag":"ghost-prof-p1",'
          '"outbounds":["ghost-prof-p1-ss","ghost-prof-p1-direct"],'
          '"default":"ghost-prof-p1-ss"},'
          '{"type":"shadowsocks","tag":"ghost-prof-p1-ss"},'
          '{"type":"direct","tag":"ghost-prof-p1-direct"},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"rules":['
          '{"domain_suffix":[".p1.example"],"outbound":"ghost-prof-p1"}'
          '],"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      // final (proxy) is the main/default: index 0; the rule target comes
      // next: index 1.
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      expect(
        (route['rules']! as List<Object?>).first! as Map<String, Object?>,
        <String, Object?>{
          'domain_suffix': <Object?>['.p1.example'],
          'outbound': 'ghost-warp-g3-wireguard-1',
        },
      );
      // The selector's members/default are untouched.
      final List<Map<String, Object?>> outbounds = _outboundsOf(result);
      final Map<String, Object?> selector = outbounds.firstWhere(
        (Map<String, Object?> e) => e['tag'] == 'ghost-prof-p1',
      );
      expect(selector['outbounds'], <Object?>[
        'ghost-prof-p1-ss',
        'ghost-prof-p1-direct',
      ]);
      expect(selector['default'], 'ghost-prof-p1-ss');
      // Exactly two wrappers, both in endpoints.
      expect(_endpointsOf(result), hasLength(2));
    });

    test('duplicate targets across final and rules create ONE wrapper', () {
      const String config =
          '{"outbounds":[{"type":"shadowsocks","tag":"proxy"}],'
          '"route":{"rules":['
          '{"domain":["a.example"],"outbound":"proxy"},'
          '{"domain":["b.example"],"outbound":"proxy"}'
          '],"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);
      // Only `proxy` is referenced: exactly one wrapper.
      expect(_endpointsOf(result), hasLength(1));
      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      final List<Object?> rules = route['rules']! as List<Object?>;
      expect((rules[0]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect((rules[1]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
    });
  });

  group('ensureWarpConfig - per-rule opt-out (routingRules)', () {
    /// A config as the connect merge produces BEFORE the WARP step: a
    /// selector `proxy` plus `direct` outbound, an existing dns rule,
    /// final -> direct.
    const String sharedTargetConfig =
        '{"inbounds":[{"type":"mixed","tag":"mixed-in"}],'
        '"outbounds":['
        '{"type":"selector","tag":"proxy","outbounds":["direct"]},'
        '{"type":"direct","tag":"direct"}],'
        '"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}],'
        '"final":"direct"}}';

    /// Enabled rules sharing ONE proxy target across all three WARP
    /// modes: off / default / on.
    const List<RoutingRule> mixedWarpRules = <RoutingRule>[
      RoutingRule(
        name: 'off rule',
        domains: <String>['off.example'],
        warpMode: 'off',
      ),
      RoutingRule(name: 'default rule', domains: <String>['default.example']),
      RoutingRule(
        name: 'on rule',
        domains: <String>['on.example'],
        warpMode: 'on',
      ),
    ];

    test('mixed off/default/on sharing proxy with final direct: only the '
        'non-off rules wrap, final stays direct', () {
      final String merged = ensureUserRouteRules(
        sharedTargetConfig,
        mixedWarpRules,
      );
      final String result = ensureWarpConfig(
        merged,
        warp: _wgEnabled,
        routingRules: mixedWarpRules,
      );

      // Exactly ONE wrapper (for the shared `proxy` target); the off rule
      // keeps its raw outbound and final direct is untouched.
      expect(_endpointsOf(result), hasLength(1));
      final Map<String, Object?> endpoint = _endpointsOf(result).single;
      expect(endpoint['tag'], 'ghost-warp-g3-wireguard-0');
      expect(endpoint['detour'], 'proxy');

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'direct');
      final List<Object?> rules = route['rules']! as List<Object?>;
      // [off(raw), default(wrapped), on(wrapped), dns]
      expect(rules, hasLength(4));
      expect(rules[0], <String, Object?>{
        'domain_suffix': <Object?>['off.example'],
        'outbound': 'proxy',
      });
      expect(rules[1], <String, Object?>{
        'domain_suffix': <Object?>['default.example'],
        'outbound': 'ghost-warp-g3-wireguard-0',
      });
      expect(rules[2], <String, Object?>{
        'domain_suffix': <Object?>['on.example'],
        'outbound': 'ghost-warp-g3-wireguard-0',
      });
      expect(rules[3], <String, Object?>{
        'protocol': 'dns',
        'outbound': 'dns-out',
      });

      // Second run with the SAME routingRules is byte-identical: the
      // block is still located (the wrapper tags match once the outbound
      // keys are dropped) and nothing new wraps.
      expect(
        ensureWarpConfig(
          result,
          warp: _wgEnabled,
          routingRules: mixedWarpRules,
        ),
        result,
      );
    });

    test('sniff + dns-hijack entries ABOVE the block need no offset', () {
      final String merged = ensureUserRouteRules(
        sharedTargetConfig,
        mixedWarpRules,
      );
      final String shaped = ensureSniffRule(
        ensureDnsHijack(merged, dnsHijack: true),
        sniff: true,
      );
      final String result = ensureWarpConfig(
        shaped,
        warp: _wgEnabled,
        routingRules: mixedWarpRules,
      );

      final List<Object?> rules =
          (_decode(result)['route']! as Map)['rules']! as List<Object?>;
      // [sniff, hijack, off(raw), default(wrapped), on(wrapped), dns]
      expect(rules, hasLength(6));
      expect(rules[0], <String, Object?>{'action': 'sniff'});
      expect(rules[1], <String, Object?>{
        'protocol': 'dns',
        'action': 'hijack-dns',
      });
      expect((rules[2]! as Map)['outbound'], 'proxy');
      expect((rules[3]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect((rules[4]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect(_endpointsOf(result), hasLength(1));
    });

    test('an OFF-only proxy target with final direct produces NO wrapper '
        'and no orphan', () {
      const List<RoutingRule> offRules = <RoutingRule>[
        RoutingRule(
          name: 'kept raw',
          domains: <String>['off.example'],
          warpMode: 'off',
        ),
      ];
      final String merged = ensureUserRouteRules(sharedTargetConfig, offRules);
      final String result = ensureWarpConfig(
        merged,
        warp: _wgEnabled,
        routingRules: offRules,
      );

      // Byte-identical: `proxy` is referenced only by the excluded rule,
      // so it gains no wrapper at all (no orphan endpoint/outbound) and
      // no cache flag is written.
      expect(result, merged);
      expect(_decode(result).containsKey('endpoints'), isFalse);
      expect(_outboundsOf(result), _outboundsOf(merged));
      expect(_decode(result).containsKey('experimental'), isFalse);
    });

    test('global WARP off leaves warpMode-on rules verbatim', () {
      const List<RoutingRule> onRules = <RoutingRule>[
        RoutingRule(
          name: 'on rule',
          domains: <String>['on.example'],
          warpMode: 'on',
        ),
      ];
      final String merged = ensureUserRouteRules(sharedTargetConfig, onRules);
      // The per-rule value alone never triggers wrapping.
      expect(
        ensureWarpConfig(
          merged,
          warp: const WarpSettings(),
          routingRules: onRules,
        ),
        merged,
      );
      // ...neither does enabled-without-configured nor vice versa.
      expect(
        ensureWarpConfig(
          merged,
          warp: const WarpSettings(enabled: true),
          routingRules: onRules,
        ),
        merged,
      );
      expect(
        ensureWarpConfig(
          merged,
          warp: const WarpSettings(configured: true),
          routingRules: onRules,
        ),
        merged,
      );
    });

    test('without routingRules the historical behavior wraps every rule '
        '(including off ones)', () {
      final String merged = ensureUserRouteRules(
        sharedTargetConfig,
        mixedWarpRules,
      );
      final String legacy = ensureWarpConfig(merged, warp: _wgEnabled);
      final List<Object?> rules =
          (_decode(legacy)['route']! as Map)['rules']! as List<Object?>;
      expect(rules, hasLength(4));
      expect((rules[0]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect((rules[1]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect((rules[2]! as Map)['outbound'], 'ghost-warp-g3-wireguard-0');
      expect((_decode(legacy)['route']! as Map)['final'], 'direct');
      expect(_endpointsOf(legacy), hasLength(1));
    });

    test('a disabled off-mode rule is not excluded (it was never emitted '
        'into the block)', () {
      const List<RoutingRule> disabledOff = <RoutingRule>[
        RoutingRule(
          enabled: false,
          name: 'disabled off',
          domains: <String>['disabled.example'],
          warpMode: 'off',
        ),
        RoutingRule(
          name: 'on rule',
          domains: <String>['on.example'],
          warpMode: 'on',
        ),
      ];
      final String merged = ensureUserRouteRules(
        sharedTargetConfig,
        disabledOff,
      );
      final String result = ensureWarpConfig(
        merged,
        warp: _wgEnabled,
        routingRules: disabledOff,
      );
      // Only the enabled 'on' rule was emitted into the block; it wraps.
      final List<Object?> rules =
          (_decode(result)['route']! as Map)['rules']! as List<Object?>;
      expect(rules, hasLength(2));
      expect(rules[0], <String, Object?>{
        'domain_suffix': <Object?>['on.example'],
        'outbound': 'ghost-warp-g3-wireguard-0',
      });
      expect(_endpointsOf(result), hasLength(1));
    });

    test('rules never emitted into the config exclude nothing', () {
      final String result = ensureWarpConfig(
        sharedTargetConfig,
        warp: _wgEnabled,
        routingRules: mixedWarpRules,
      );
      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      // Block absent: no exclusions, but there was nothing to wrap anyway
      // (dns-out is unknown, final direct is a skipped type).
      expect(route['rules'], hasLength(1));
      expect(route['final'], 'direct');
      expect(_decode(result).containsKey('endpoints'), isFalse);
      expect(_decode(result).containsKey('experimental'), isFalse);
    });
  });

  group('ensureWarpConfig - no double wrapping, skipped types', () {
    test('a DIRECT final is not converted to WARP (verbatim)', () {
      const String config =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"final":"direct"}}';
      expect(ensureWarpConfig(config, warp: _wgEnabled), config);
    });

    test('a rule targeting direct stays untouched', () {
      const String config =
          '{"outbounds":[{"type":"selector","tag":"proxy"},'
          '{"type":"direct","tag":"direct"}],'
          '"route":{"rules":['
          '{"domain":["a.example"],"outbound":"direct"}'
          '],"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);
      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      final Map<String, Object?> rule =
          (route['rules']! as List<Object?>).first! as Map<String, Object?>;
      expect(rule['outbound'], 'direct');
      // Only the proxy wrapper exists.
      expect(_endpointsOf(result), hasLength(1));
    });

    test('existing warp/masque targets and unknown tags are not wrapped', () {
      const String config =
          '{"outbounds":['
          '{"type":"masque","tag":"existing-masque","detour":"x"},'
          '{"type":"selector","tag":"proxy","outbounds":["direct"]}],'
          '"endpoints":[{"type":"warp","tag":"existing-warp",'
          '"detour":"proxy"}],'
          '"route":{"rules":['
          '{"domain":["a.example"],"outbound":"unknown-garbage"},'
          '{"domain":["b.example"],"outbound":"existing-masque"},'
          '{"domain":["c.example"],"outbound":"existing-warp"}'
          '],"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      // final -> proxy gets wrapped, but nothing else does (the rule
      // targets are unknown/masque/warp types).
      // Proxy IS referenced by the existing-warp endpoint's detour only,
      // not by any route: it gets exactly one wrapper via final.
      expect(route['final'], 'ghost-warp-g3-wireguard-0');
      final List<Object?> rules = route['rules']! as List<Object?>;
      expect((rules[0]! as Map)['outbound'], 'unknown-garbage');
      expect((rules[1]! as Map)['outbound'], 'existing-masque');
      expect((rules[2]! as Map)['outbound'], 'existing-warp');
      final List<Map<String, Object?>> endpoints = _endpointsOf(result);
      // The pre-existing warp endpoint plus the one new wrapper.
      expect(endpoints, hasLength(2));
      expect(endpoints[0]['tag'], 'existing-warp');
      expect(endpoints[1]['tag'], 'ghost-warp-g3-wireguard-0');
      // The existing masque outbound was not touched or retagged.
      expect(
        _outboundsOf(result)
            .any((Map<String, Object?> e) => e['tag'] == 'existing-masque'),
        isTrue,
      );
    });

    test('a route.final pointing at a selector of an existing WARP chain '
        'stays untouched', () {
      // final targets a selector that itself detours through warp: the
      // selector gets wrapped... unless it IS of warp type. Test the warp
      // type final: skipped entirely.
      const String config =
          '{"endpoints":[{"type":"warp","tag":"w1","detour":"proxy"}],'
          '"route":{"final":"w1"}}';
      expect(ensureWarpConfig(config, warp: _wgEnabled), config);
    });
  });

  group('ensureWarpConfig - idempotence and tags', () {
    test('re-running on its own output is byte-identical', () {
      for (final WarpSettings warp in <WarpSettings>[
        _wgEnabled,
        _masqueH3,
        _masqueH2,
      ]) {
        final String once = ensureWarpConfig(_baseConfig, warp: warp);
        final String twice = ensureWarpConfig(once, warp: warp);
        expect(twice, once, reason: 'mode: ${warp.mode}');
      }
    });

    test('re-running with profile rules in play is byte-identical', () {
      const String config =
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["direct"]},'
          '{"type":"shadowsocks","tag":"ghost-prof-p1-ss"}],'
          '"route":{"rules":[{"outbound":"ghost-prof-p1-ss"}],'
          '"final":"proxy"}}';
      final String once = ensureWarpConfig(config, warp: _masqueH2);
      final String twice = ensureWarpConfig(once, warp: _masqueH2);
      expect(twice, once);
      expect(_outboundsOf(once).last['tag'], 'ghost-warp-g1-masque-1');
    });

    test('tag collision gains a numeric suffix', () {
      const String config =
          '{"inbounds":[{"type":"mixed","tag":'
          '"ghost-warp-g3-wireguard-0"}],'
          '"outbounds":[{"type":"selector","tag":"proxy"},'
          '{"type":"direct","tag":"ghost-warp-g3-wireguard-1"}],'
          '"route":{"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);
      final List<Map<String, Object?>> endpoints = _endpointsOf(result);
      expect(endpoints.single['tag'], 'ghost-warp-g3-wireguard-0-2');
      // Second call: the new tag is now taken; the merger skips (idempotent
      // byte-identity, so this must still hold).
      final String result2 = ensureWarpConfig(result, warp: _wgEnabled);
      expect(result2, result);
    });

    test('wireguard and masque tags do not collide between modes', () {
      final String wg = ensureWarpConfig(_baseConfig, warp: _wgEnabled);
      expect(_endpointsOf(wg).single['tag'], 'ghost-warp-g3-wireguard-0');
      final String masque = ensureWarpConfig(_baseConfig, warp: _masqueH3);
      expect(_outboundsOf(masque).last['tag'], 'ghost-warp-g1-masque-0');
      // Different generations also produce distinct tags.
      final String otherGen = ensureWarpConfig(
        _baseConfig,
        warp: _wgEnabled.copyWith(generation: 4),
      );
      expect(_endpointsOf(otherGen).single['tag'], 'ghost-warp-g4-wireguard-0');
    });
  });

  group('ensureWarpConfig - experimental/cache survival and bad shapes', () {
    test('existing experimental/cache_file custom keys survive', () {
      const String config =
          '{"experimental":{"cache_file":{"enabled":false,'
          '"path":"custom.db","my_key":7},"other_section":{"a":1}},'
          '"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"route":{"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _wgEnabled);
      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['enabled'], isTrue); // ensured
      expect(cacheFile['path'], 'custom.db');
      expect(cacheFile['my_key'], 7);
      expect(cacheFile['store_warp_config'], isTrue);
      final Map<String, Object?> experimental =
          _decode(result)['experimental']! as Map<String, Object?>;
      expect(experimental['other_section'], <String, Object?>{'a': 1});
    });

    test('a missing cache_file is created with the store flag', () {
      const String config =
          '{"experimental":{"other":"data"},'
          '"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"route":{"final":"proxy"}}';
      final String result = ensureWarpConfig(config, warp: _masqueH3);
      final Map<String, Object?> cacheFile = _cacheFileOf(result);
      expect(cacheFile['enabled'], isTrue);
      expect(cacheFile['store_masque_config'], isTrue);
      expect(
        _decode(result)['experimental']! as Map<String, Object?>,
        containsPair('other', 'data'),
      );
    });

    test('nothing is wrapped -> cache flag untouched, verbatim output', () {
      // No route.final, no proxy outbound, no rules: nothing to wrap.
      const String config = '{"outbounds":[{"type":"direct","tag":"direct"}]}';
      expect(ensureWarpConfig(config, warp: _wgEnabled), config);
    });

    test('invalid shapes pass through verbatim', () {
      const WarpSettings warp = _wgEnabled;
      // Non-list outbounds.
      const String badOutbounds =
          '{"outbounds":"proxy","route":{"final":"proxy"}}';
      expect(ensureWarpConfig(badOutbounds, warp: warp), badOutbounds);
      // Non-list endpoints.
      const String badEndpoints =
          '{"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"endpoints":"w","route":{"final":"proxy"}}';
      expect(ensureWarpConfig(badEndpoints, warp: warp), badEndpoints);
      // Non-object route.
      const String badRoute =
          '{"outbounds":[{"type":"selector","tag":"proxy"}],"route":"x"}';
      expect(ensureWarpConfig(badRoute, warp: warp), badRoute);
      // Non-list route.rules.
      const String badRules =
          '{"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"route":{"final":"proxy","rules":"nope"}}';
      expect(ensureWarpConfig(badRules, warp: warp), badRules);
      // Non-object experimental.
      const String badExperimental =
          '{"experimental":"x",'
          '"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"route":{"final":"proxy"}}';
      expect(ensureWarpConfig(badExperimental, warp: warp), badExperimental);
      // Non-object cache_file.
      const String badCacheFile =
          '{"experimental":{"cache_file":"x"},'
          '"outbounds":[{"type":"selector","tag":"proxy"}],'
          '"route":{"final":"proxy"}}';
      expect(ensureWarpConfig(badCacheFile, warp: warp), badCacheFile);
    });

    test('no empty endpoints key appears for masque-only merges', () {
      final String result = ensureWarpConfig(_baseConfig, warp: _masqueH3);
      expect(_decode(result).containsKey('endpoints'), isFalse);
      // And no empty outbounds key for wireguard-only merges on a config
      // that never had outbounds.
      const String noOutbounds =
          '{"endpoints":[{"type":"wireguard","tag":"w0"}],'
          '"route":{"final":"w0"}}';
      // w0 is wireguard-typed: not a skip type... it gets wrapped.
      final String result2 = ensureWarpConfig(noOutbounds, warp: _masqueH3);
      expect(
        _decode(result2).containsKey('outbounds'),
        isTrue, // The masque wrapper itself went into outbounds.
      );
      // But a config with NO wrappable target and no pre-existing outbounds
      // never gains an outbounds key.
      const String noTargets = '{"route":{"final":"missing-out"}}';
      expect(ensureWarpConfig(noTargets, warp: _masqueH3), noTargets);
    });

    test('unrelated top-level data survives the merge', () {
      final String result = ensureWarpConfig(_baseConfig, warp: _wgEnabled);
      final Map<String, Object?> decoded = _decode(result);
      expect(decoded['log'], <String, Object?>{'level': 'info'});
      // The inbound list survives unchanged.
      expect(_decode(result)['inbounds'], _decode(_baseConfig)['inbounds']);
      // The proxy selector survives.
      expect(
        _outboundsOf(result)
            .any((Map<String, Object?> e) => e['tag'] == 'proxy'),
        isTrue,
      );
    });
  });
}
