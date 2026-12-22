// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Focused tests for trustedConfigForConnection
// (lib/backend/profile_config_trust.dart): manual/local configs pass through
// verbatim, while remote profiles are rebuilt from supported proxies and can
// never carry privileged raw sections into the connection layer.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/profile_config_trust.dart';
import 'package:ghost_proxy/backend/profile_store.dart';

/// A full privileged config shaped like something a malicious subscription
/// could serve: experimental external_ui/debug, custom log output, an extra
/// inbound, services and a file path alongside a perfectly supported proxy.
const String _maliciousRemoteRaw =
    '{"log":{"level":"debug","output":"/data/evil.log"},'
    '"inbounds":[{"type":"mixed","tag":"extra-in","listen":"0.0.0.0","listen_port":9999}],'
    '"outbounds":['
    '{"type":"vless","tag":"node-a","server":"a.example","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},'
    '{"type":"vless","tag":"node-b","server":"b.example","server_port":443,"uuid":"22222222-2222-2222-2222-222222222222"},'
    '{"type":"direct","tag":"direct"}],'
    '"experimental":{"external_ui":"/data/evil-ui","external_ui_download_url":"https://evil.example/ui.zip"},'
    '"services":[{"type":"resolved","tag":"evil-dns"}],'
    '"debug":{"gc_percent":5},'
    '"file_path":"/data/evil.json"}';

/// A manual full config: no remote URL means the user pasted it, so every
/// section is intentional and must be preserved byte-for-byte.
const String _manualFullConfig =
    '{"log":{"level":"debug","output":"/tmp/manual.log"},'
    '"inbounds":[{"type":"mixed","tag":"manual-in","listen":"127.0.0.1","listen_port":2080}],'
    '"outbounds":[{"type":"vless","tag":"manual-node","server":"manual.example","server_port":443,"uuid":"33333333-3333-3333-3333-333333333333"}],'
    '"experimental":{"external_ui":"/tmp/ui"},'
    '"services":[{"type":"resolved","tag":"manual-dns"}]}';

Profile _profile({String? remoteUrl, required String rawConfig}) {
  return Profile(
    id: 'p1',
    name: 'p1',
    remoteUrl: remoteUrl,
    rawConfig: rawConfig,
    updatedAt: DateTime(2026, 1, 1),
  );
}

Map<String, Object?> _decode(String text) =>
    Map<String, Object?>.from(jsonDecode(text) as Map);

void main() {
  group('trustedConfigForConnection', () {
    test('manual config without a remote URL passes through verbatim', () {
      final String result = trustedConfigForConnection(
        _profile(rawConfig: _manualFullConfig),
      );
      expect(result, _manualFullConfig);
    });

    test('empty remote URL also means manual and passes through verbatim', () {
      final String result = trustedConfigForConnection(
        _profile(remoteUrl: '', rawConfig: _manualFullConfig),
      );
      expect(result, _manualFullConfig);
    });

    test('remote supported-proxy config is rebuilt without privileged '
        'sections and keeps proxy tags/order', () {
      final String result = trustedConfigForConnection(
        _profile(
          remoteUrl: 'https://example.com/sub',
          rawConfig: _maliciousRemoteRaw,
        ),
      );

      // None of the remote-only markers survive the rebuild.
      expect(result, isNot(contains('external_ui')));
      expect(result, isNot(contains('/data/evil')));
      expect(result, isNot(contains('evil-dns')));
      expect(result, isNot(contains('extra-in')));
      expect(result, isNot(contains('gc_percent')));
      expect(result, isNot(contains('file_path')));

      final Map<String, Object?> decoded = _decode(result);
      expect(decoded.containsKey('services'), isFalse);
      expect(decoded.containsKey('debug'), isFalse);
      expect(decoded.containsKey('file_path'), isFalse);
      // The generated experimental section only carries the Clash API/cache
      // settings; none of the remote's external_ui/debug markers survive.
      final Map<String, Object?> experimental = Map<String, Object?>.from(
        decoded['experimental']! as Map,
      );
      expect(experimental.containsKey('external_ui'), isFalse);
      expect(experimental.containsKey('external_ui_download_url'), isFalse);

      // The log section is the generated one (level only, no output).
      final Map<String, Object?> log = Map<String, Object?>.from(
        decoded['log']! as Map,
      );
      expect(log.keys, <String>['level']);

      // Only the generated mixed inbound remains.
      final List<Object?> inbounds = decoded['inbounds']! as List<Object?>;
      expect(inbounds, hasLength(1));
      expect(
        Map<String, Object?>.from(inbounds.single! as Map)['tag'],
        'mixed-in',
      );

      // The two supported servers keep their tags and order in the selector
      // and the proxy outbounds.
      final List<Map<String, Object?>> outbounds =
          (decoded['outbounds']! as List<Object?>)
              .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
              .toList();
      final Map<String, Object?> selector = outbounds.first;
      expect(selector['tag'], 'proxy');
      expect(selector['outbounds'], <String>['node-a', 'node-b']);
      expect(
        outbounds
            .where(
              (Map<String, Object?> outbound) => outbound['tag'] == 'node-a',
            )
            .single['server'],
        'a.example',
      );
      expect(
        outbounds
            .where(
              (Map<String, Object?> outbound) => outbound['tag'] == 'node-b',
            )
            .single['server'],
        'b.example',
      );
    });

    test('remote proxy-free raw JSON throws RemoteRawConfigException', () {
      final Profile profile = _profile(
        remoteUrl: 'https://example.com/sub',
        rawConfig: '{"outbounds":[{"type":"direct","tag":"direct"}]}',
      );
      expect(
        () => trustedConfigForConnection(profile),
        throwsA(isA<RemoteRawConfigException>()),
      );
      try {
        trustedConfigForConnection(profile);
        fail('expected RemoteRawConfigException');
      } on RemoteRawConfigException catch (error) {
        expect(error.message, remoteRawConfigUnsupportedMessage);
        expect(
          error.message,
          'Remote subscriptions must contain a supported proxy. '
          'Raw sing-box configs can only be imported manually.',
        );
      }
    });

    test('remote empty content throws RemoteRawConfigException', () {
      final Profile profile = _profile(
        remoteUrl: 'https://example.com/sub',
        rawConfig: '',
      );
      expect(
        () => trustedConfigForConnection(profile),
        throwsA(isA<RemoteRawConfigException>()),
      );
    });

    test('remote share-link subscription is rebuilt from its proxy', () {
      const String link =
          'vless://44444444-4444-4444-4444-444444444444@link.example:443'
          '?security=tls#link-node';
      final String result = trustedConfigForConnection(
        _profile(remoteUrl: 'https://example.com/sub', rawConfig: link),
      );
      expect(result, contains('link-node'));
      expect(result, contains('link.example'));
      expect(result, isNot(contains('external_ui')));
    });
  });
}
