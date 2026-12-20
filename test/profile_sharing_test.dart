// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/profile_sharing.dart';
import 'package:ghost_proxy/backend/profile_store.dart';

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
  test('remote profile shares its exact subscription/crypt link', () {
    const String link = 'happ://crypt5/AbCdEf';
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
