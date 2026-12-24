// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/profile_sharing.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/subscription_parser.dart';

/// A 64-hex-character dnstt public key (SHA-256 of "test").
const String _dnsttKey =
    '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';

Profile _profile({
  String? remoteUrl,
  String selectedServer = '',
  required String config,
}) => Profile(
  id: 'p',
  name: 'Profile',
  remoteUrl: remoteUrl,
  rawConfig: config,
  selectedServer: selectedServer,
  updatedAt: DateTime(2026),
);

void main() {
  test('remote profile shares its exact subscription link', () {
    const String link = 'https://example.com/subscription.json';
    expect(shareLinkForProfile(_profile(remoteUrl: link, config: '{}')), link);
  });

  test('local profile shares the explicitly selected vless outbound', () {
    final Profile profile = _profile(
      selectedServer: 'second',
      config: '''
      {"outbounds":[
        {"type":"selector","tag":"proxy","outbounds":["first","second"]},
        {"type":"trojan","tag":"first","server":"one.example","server_port":443,"password":"pw"},
        {"type":"vless","tag":"second","server":"two.example","server_port":8443,"uuid":"u-2","flow":"xtls-rprx-vision","tls":{"enabled":true,"server_name":"sni.example"}}
      ]}''',
    );

    expect(
      shareLinkForProfile(profile),
      'vless://u-2@two.example:8443?security=tls&sni=sni.example&flow=xtls-rprx-vision#second',
    );
  });

  test(
    'local profile without selection shares its first concrete outbound',
    () {
      final String? link = shareLinkForProfile(
        _profile(
          config: '{"outbounds":[{"type":"hysteria2","tag":"hy","server":"hy.example","server_port":443,"password":"secret"}]}',
        ),
      );
      expect(link, 'hysteria2://secret@hy.example:443#hy');
    },
  );

  test('shadowsocks is encoded in SIP002 form', () {
    final String? link = shareLinkForProfile(
      _profile(
        config: '{"outbounds":[{"type":"shadowsocks","tag":"ss","server":"ss.example","server_port":8388,"method":"aes-256-gcm","password":"secret"}]}',
      ),
    );
    expect(link, startsWith('ss://YWVzLTI1Ni1nY206c2VjcmV0@ss.example:8388'));
    expect(link, endsWith('#ss'));
  });

  test('dnstt local outbounds share a dnstt link', () {
    final Profile profile = _profile(
      config:
          '''
      {"outbounds":[{"type":"dnstt","tag":"Tunnel","server":"203.0.113.2",
        "server_port":5300,"domain":"t.example.com","public_key":"$_dnsttKey",
        "transport":"dot","idle_timeout":"2m","setup_timeout":"10s",
        "tls":{"enabled":true,"server_name":"dns.example.com","insecure":true}}]}''',
    );

    final String? link = shareLinkForProfile(profile);
    expect(link, isNotNull);
    expect(link, startsWith('dnstt://203.0.113.2:5300?'));
    expect(link, contains('domain=t.example.com'));
    expect(link, contains('public_key=$_dnsttKey'));
    expect(link, contains('transport=dot'));
    expect(link, contains('insecure=1'));
    expect(link, isNot(contains('security=')));
    expect(link, endsWith('#Tunnel'));

    final ParseResult parsed = parseSubscriptionContent(link!);
    expect(parsed.warnings, isEmpty);
    final Map<String, Object?> outbound = parsed.proxies.single.outbound;
    expect(outbound['type'], 'dnstt');
    expect(outbound['server'], '203.0.113.2');
    expect(outbound['server_port'], 5300);
    expect(outbound['domain'], 't.example.com');
    expect(outbound['public_key'], _dnsttKey);
    expect(outbound['idle_timeout'], '2m');
    expect(outbound['setup_timeout'], '10s');
    expect(outbound['tls'], <String, Object?>{
      'enabled': true,
      'server_name': 'dns.example.com',
      'insecure': true,
    });
  });

  test('ssh local outbounds share an ssh link', () {
    final Profile profile = _profile(
      config: '''
      {"outbounds":[{"type":"ssh","tag":"Box","server":"203.0.113.2",
        "user":"tunnel","password":"s3cret",
        "private_key_path":"/etc/sing-box/id_ed25519"}]}''',
    );

    final String? link = shareLinkForProfile(profile);
    expect(link, isNotNull);
    expect(link, startsWith('ssh://tunnel:s3cret@203.0.113.2:22?'));
    expect(link, contains('private_key_path='));
    expect(link, endsWith('#Box'));

    final ParseResult parsed = parseSubscriptionContent(link!);
    expect(parsed.warnings, isEmpty);
    final Map<String, Object?> outbound = parsed.proxies.single.outbound;
    expect(outbound['type'], 'ssh');
    expect(outbound['server'], '203.0.113.2');
    expect(outbound['server_port'], 22);
    expect(outbound['user'], 'tunnel');
    expect(outbound['password'], 's3cret');
    expect(outbound['private_key_path'], '/etc/sing-box/id_ed25519');
  });

  test('unsupported or malformed local configs cannot be shared', () {
    expect(shareLinkForProfile(_profile(config: 'not json')), isNull);
    expect(
      shareLinkForProfile(
        _profile(config: '{"outbounds":[{"type":"direct","tag":"direct"}]}'),
      ),
      isNull,
    );
  });
}
