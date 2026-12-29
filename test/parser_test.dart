// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the subscription/share-link parser: every supported scheme
// is converted into a sing-box outbound (or WireGuard endpoint) and the key
// fields are asserted.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/subscription_parser.dart';

/// Removes base64url padding, matching how real clients emit SIP002 userinfo.
String _base64UrlNoPad(String input) {
  return base64Url.encode(utf8.encode(input)).replaceAll('=', '');
}

/// A 64-hex-character dnstt public key (SHA-256 of "test").
const String _dnsttKey =
    '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';

const String _amneziaIni =
    '[Interface]\n'
    'PrivateKey = AMNEZIAKEY\n'
    'Address = 10.8.1.7/32, fd42::7/128\n'
    'DNS = \$PRIMARY_DNS, \$SECONDARY_DNS\n'
    'MTU = 1420\n'
    'Jc = 4\n'
    'Jmin = 40\n'
    'Jmax = 70\n'
    'S1 = 15\n'
    'S2 = 10\n'
    'H1 = 1234567\n'
    'H2 = 3-7\n'
    'I1 = <obfs template>\n'
    '[Peer]\n'
    'PublicKey = AMNEZIAPUB\n'
    'PresharedKey = AMNEZIAPSK\n'
    'AllowedIPs = 0.0.0.0/0, ::/0\n'
    'Endpoint = 1.2.3.4:443\n'
    'PersistentKeepalive = 25\n';

const String _plainIni =
    '[Interface]\n'
    'PrivateKey = WGKEY1\n'
    'Address = 10.6.0.2/32\n'
    '[Peer]\n'
    'PublicKey = WGPUB1\n'
    'Endpoint = 9.9.9.9:51820\n';

const String _plainIni2 =
    '[Interface]\n'
    'PrivateKey = WGKEY2\n'
    'Address = 10.6.0.3/32\n'
    '[Peer]\n'
    'PublicKey = WGPUB2\n'
    'Endpoint = 2.2.2.2:51820\n';

/// Packs [json] like the AmneziaVPN qCompress export: a 4-byte big-endian
/// UNCOMPRESSED length prefix (computed from the json text BEFORE encoding)
/// followed by the zlib-compressed body.
String _qCompressVpnLink(String json, {String label = 'AmneziaName'}) {
  final List<int> jsonBytes = utf8.encode(json);
  final List<int> body = ZLibEncoder().convert(jsonBytes);
  final List<int> packed = <int>[
    (jsonBytes.length >> 24) & 0xFF,
    (jsonBytes.length >> 16) & 0xFF,
    (jsonBytes.length >> 8) & 0xFF,
    jsonBytes.length & 0xFF,
    ...body,
  ];
  return 'vpn://${base64Url.encode(packed).replaceAll('=', '')}#$label';
}

/// Packs [json] as raw zlib without a qCompress length prefix.
String _zlibVpnLink(String json) {
  final List<int> body = ZLibEncoder().convert(utf8.encode(json));
  return 'vpn://${base64Url.encode(body).replaceAll('=', '')}';
}

void main() {
  group('vmess links', () {
    test('base64 v2rayN JSON body maps to a vmess outbound', () {
      const String vmessJson =
          '{"v":"2","ps":"VM Node","add":"vm.example.com","port":"443",'
          '"id":"b831381d-6324-4d53-ad4f-8cda48b30811","aid":"0","scy":"auto",'
          '"net":"ws","type":"","host":"cdn.example.com","path":"/vmws",'
          '"tls":"tls","sni":"sni.example.com"}';
      final String link =
          'vmess://${base64Encode(utf8.encode(vmessJson))}#ignored-fragment';

      final ParseResult result = parseSubscriptionContent(link);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'vmess');
      expect(proxy.name, 'VM Node');
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'vmess');
      expect(outbound['tag'], 'VM Node');
      expect(outbound['server'], 'vm.example.com');
      expect(outbound['server_port'], 443);
      expect(outbound['uuid'], 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(outbound['alter_id'], 0);
      expect(outbound['security'], 'auto');
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 'sni.example.com');
      final Map<Object?, Object?> transport =
          outbound['transport']! as Map<Object?, Object?>;
      expect(transport['type'], 'ws');
      expect(transport['path'], '/vmws');
      expect(
        (transport['headers']! as Map<Object?, Object?>)['Host'],
        'cdn.example.com',
      );
    });

    test('URL-style vmess link maps uuid and scy', () {
      final ParseResult result = parseSubscriptionContent(
        'vmess://b831381d-6324-4d53-ad4f-8cda48b30811@url.example.com:8443'
        '?scy=chacha20-poly1305&tls=1&sni=tls.example.com&type=tcp'
        '#UrlVmess',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'vmess');
      expect(outbound['tag'], 'UrlVmess');
      expect(outbound['server'], 'url.example.com');
      expect(outbound['server_port'], 8443);
      expect(outbound['uuid'], 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(outbound['security'], 'chacha20-poly1305');
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 'tls.example.com');
    });
  });

  group('vless links', () {
    test('vless with reality maps tls.reality and utls', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://b831381d-6324-4d53-ad4f-8cda48b30811@1.2.3.4:8443'
        '?security=reality&sni=www.example.com&pbk=PUBLICKEYSTRING&'
        'sid=0123abcd&fp=chrome&flow=xtls-rprx-vision&encryption=none'
        '#VLESS%20Reality',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'vless');
      expect(proxy.name, 'VLESS Reality');
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'vless');
      expect(outbound['tag'], 'VLESS Reality');
      expect(outbound['server'], '1.2.3.4');
      expect(outbound['server_port'], 8443);
      expect(outbound['uuid'], 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(outbound['flow'], 'xtls-rprx-vision');
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 'www.example.com');
      final Map<Object?, Object?> reality =
          tls['reality']! as Map<Object?, Object?>;
      expect(reality['enabled'], true);
      expect(reality['public_key'], 'PUBLICKEYSTRING');
      expect(reality['short_id'], '0123abcd');
      final Map<Object?, Object?> utls = tls['utls']! as Map<Object?, Object?>;
      expect(utls['enabled'], true);
      expect(utls['fingerprint'], 'chrome');
      expect(outbound.containsKey('transport'), isFalse);
    });

    test('vless xtls security is treated as tls', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://uuid@v.example.com?security=xtls&sni=s.example.com#V3',
      );

      expect(result.proxies, hasLength(1));
      final Map<Object?, Object?> tls =
          result.proxies.single.outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 's.example.com');
      expect(tls.containsKey('reality'), isFalse);
    });

    test('vless detour query parameter is imported', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://uuid@v.example.com:443?type=xhttp&detour=jitsi-out#V',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.outbound['detour'], 'jitsi-out');
    });
  });

  test('buildSingboxConfig follows detour tags through renames', () {
    final ParseResult parsed = parseSubscriptionContent(
      'ghost://${base64Url.encode(utf8.encode(jsonEncode(<String, Object?>{
        'outbounds': <Object?>[
          <String, Object?>{'type': 'vless', 'tag': 'A', 'server': 'a.example.com', 'server_port': 443, 'uuid': 'u', 'detour': 'proxy'},
          <String, Object?>{'type': 'jitsi', 'tag': 'proxy', 'room_url': 'https://meet.example.com/r'},
        ],
      }))).replaceAll('=', '')}',
    );

    final Map<String, Object?> config =
        jsonDecode(buildSingboxConfig(parsed.proxies)) as Map<String, Object?>;
    final List<Object?> outbounds = config['outbounds']! as List<Object?>;
    final Map<String, Object?> vless = outbounds
        .cast<Map<String, Object?>>()
        .firstWhere((outbound) => outbound['tag'] == 'A');
    final Map<String, Object?> jitsi = outbounds
        .cast<Map<String, Object?>>()
        .firstWhere((outbound) => outbound['type'] == 'jitsi');
    expect(jitsi['tag'], 'proxy-2');
    expect(vless['detour'], 'proxy-2');
  });

  test('trojan with ws transport maps transport and tls', () {
    final ParseResult result = parseSubscriptionContent(
      'trojan://hunter2@example.com:8443?security=tls&type=ws&path=%2Ftroyws'
      '&host=t.example.com#TrojanWS',
    );

    expect(result.warnings, isEmpty);
    expect(result.proxies, hasLength(1));
    final ParsedProxy proxy = result.proxies.single;
    expect(proxy.type, 'trojan');
    expect(proxy.name, 'TrojanWS');
    final Map<String, Object?> outbound = proxy.outbound;
    expect(outbound['type'], 'trojan');
    expect(outbound['tag'], 'TrojanWS');
    expect(outbound['server'], 'example.com');
    expect(outbound['server_port'], 8443);
    expect(outbound['password'], 'hunter2');
    final Map<Object?, Object?> tls = outbound['tls']! as Map<Object?, Object?>;
    expect(tls['enabled'], true);
    final Map<Object?, Object?> transport =
        outbound['transport']! as Map<Object?, Object?>;
    expect(transport['type'], 'ws');
    expect(transport['path'], '/troyws');
    expect(
      (transport['headers']! as Map<Object?, Object?>)['Host'],
      't.example.com',
    );
  });

  group('shadowsocks links', () {
    test('legacy base64 body maps to a shadowsocks outbound', () {
      final String blob = base64Encode(
        utf8.encode('aes-256-gcm:secretpw@1.2.3.4:8388'),
      );
      final ParseResult result = parseSubscriptionContent(
        'ss://$blob#SS%20Legacy',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'shadowsocks');
      expect(proxy.name, 'SS Legacy');
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'shadowsocks');
      expect(outbound['tag'], 'SS Legacy');
      expect(outbound['server'], '1.2.3.4');
      expect(outbound['server_port'], 8388);
      expect(outbound['method'], 'aes-256-gcm');
      expect(outbound['password'], 'secretpw');
      expect(outbound.containsKey('plugin'), isFalse);
    });

    test('SIP002 with base64url userinfo and plugin maps plugin_opts', () {
      final String userinfo = _base64UrlNoPad('aes-128-gcm:pass2word');
      final ParseResult result = parseSubscriptionContent(
        'ss://$userinfo@5.6.7.8:8443?plugin=obfs-local%3Bobfs%3Dhttp%3B'
        'obfs-host%3Dh.example.com#SS%20SIP002',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'shadowsocks');
      expect(outbound['tag'], 'SS SIP002');
      expect(outbound['server'], '5.6.7.8');
      expect(outbound['server_port'], 8443);
      expect(outbound['method'], 'aes-128-gcm');
      expect(outbound['password'], 'pass2word');
      expect(outbound['plugin'], 'obfs-local');
      expect(outbound['plugin_opts'], 'obfs=http;obfs-host=h.example.com');
    });

    test('simple-obfs plugin name is normalized to obfs-local', () {
      final ParseResult result = parseSubscriptionContent(
        'ss://chacha20-ietf-poly1305:p%40ss@9.9.9.9:8389'
        '?plugin=simple-obfs%3Bobfs%3Dhttp#PlainSS',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['password'], 'p@ss');
      expect(outbound['plugin'], 'obfs-local');
      expect(outbound['plugin_opts'], 'obfs=http');
    });
  });

  test('hysteria2 with obfs and mport maps to hysteria2 outbound', () {
    final ParseResult result = parseSubscriptionContent(
      'hysteria2://letmein@example.com:8443?sni=example.com&obfs=salamander'
      '&obfs-password=obfspass&mport=20000-30000,443&insecure=1'
      '#Hy2%20Node',
    );

    expect(result.warnings, isEmpty);
    expect(result.proxies, hasLength(1));
    final ParsedProxy proxy = result.proxies.single;
    expect(proxy.type, 'hysteria2');
    expect(proxy.name, 'Hy2 Node');
    final Map<String, Object?> outbound = proxy.outbound;
    expect(outbound['type'], 'hysteria2');
    expect(outbound['tag'], 'Hy2 Node');
    expect(outbound['server'], 'example.com');
    expect(outbound['server_port'], 8443);
    expect(outbound['password'], 'letmein');
    final Map<Object?, Object?> obfs =
        outbound['obfs']! as Map<Object?, Object?>;
    expect(obfs['type'], 'salamander');
    expect(obfs['password'], 'obfspass');
    expect(outbound['server_ports'], <String>['20000:30000', '443']);
    final Map<Object?, Object?> tls = outbound['tls']! as Map<Object?, Object?>;
    expect(tls['enabled'], true);
    expect(tls['server_name'], 'example.com');
    expect(tls['insecure'], true);
  });

  group('tuic links', () {
    test('tuic5 link with params maps to tuic outbound', () {
      final ParseResult result = parseSubscriptionContent(
        'tuic://b831381d-6324-4d53-ad4f-8cda48b30811:tuicpass@8.8.8.8:443'
        '?congestion_control=bbr&udp_relay_mode=native&sni=example.com'
        '&alpn=h3&disable_sni=1#TUIC5',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'tuic');
      expect(proxy.name, 'TUIC5');
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'tuic');
      expect(outbound['tag'], 'TUIC5');
      expect(outbound['server'], '8.8.8.8');
      expect(outbound['server_port'], 443);
      expect(outbound['uuid'], 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(outbound['password'], 'tuicpass');
      expect(outbound['congestion_control'], 'bbr');
      expect(outbound['udp_relay_mode'], 'native');
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 'example.com');
      expect(tls['alpn'], <String>['h3']);
      expect(tls['disable_sni'], true);
    });

    test('tuic defaults congestion control to bbr', () {
      final ParseResult result = parseSubscriptionContent(
        'tuic://uuid:pass@t.example.com:12345#NoCC',
      );

      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.outbound['congestion_control'], 'bbr');
    });
  });

  group('socks and http links', () {
    test('socks5 link with credentials maps to socks outbound', () {
      final ParseResult result = parseSubscriptionContent(
        'socks://sockuser:sockpass@7.7.7.7:1080#SocksNode',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'socks');
      expect(outbound['version'], '5');
      expect(outbound['server'], '7.7.7.7');
      expect(outbound['server_port'], 1080);
      expect(outbound['username'], 'sockuser');
      expect(outbound['password'], 'sockpass');
      expect(outbound.containsKey('tls'), isFalse);
    });

    test('https scheme maps to an http outbound with tls', () {
      final ParseResult result = parseSubscriptionContent(
        'https://h.example.com:8899#HttpsProxy',
      );

      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'http');
      expect(outbound['server'], 'h.example.com');
      expect(outbound['server_port'], 8899);
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
    });
  });

  group('wireguard links', () {
    test('wireguard link maps to a wireguard endpoint', () {
      final ParseResult result = parseSubscriptionContent(
        'wireguard://WGUIPRIVATEKEY@wg.example.com:51820'
        '?publickey=PEERPUB&presharedkey=PEERPSK&keepalive=25&mtu=1420'
        '&address=10.2.0.2,fd00::2#WgNode',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'wireguard');
      expect(proxy.name, 'WgNode');
      expect(proxy.isEndpoint, true);
      final Map<String, Object?> endpoint = proxy.outbound;
      expect(endpoint['type'], 'wireguard');
      expect(endpoint['tag'], 'WgNode');
      expect(endpoint['mtu'], 1420);
      expect(endpoint['private_key'], 'WGUIPRIVATEKEY');
      // Bare IPs gain a CIDR prefix (v4 -> /32, v6 -> /128).
      expect(endpoint['address'], <String>['10.2.0.2/32', 'fd00::2/128']);
      expect(endpoint.containsKey('amnezia'), isFalse);
      final List<Object?> peers = endpoint['peers']! as List<Object?>;
      expect(peers, hasLength(1));
      final Map<Object?, Object?> peer = peers.first! as Map<Object?, Object?>;
      expect(peer['address'], 'wg.example.com');
      expect(peer['port'], 51820);
      expect(peer['public_key'], 'PEERPUB');
      expect(peer['pre_shared_key'], 'PEERPSK');
      expect(peer['persistent_keepalive_interval'], 25);
      expect(peer['allowed_ips'], <String>['0.0.0.0/0', '::/0']);
    });

    test('wireguard defaults: port 51820, mtu 1408, query private key', () {
      final ParseResult result = parseSubscriptionContent(
        'wireguard://1.2.3.4?privatekey=QUERYKEY&publickey=PEERPUB'
        '&address=10.6.0.2',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> endpoint = result.proxies.single.outbound;
      expect(endpoint['mtu'], 1408);
      expect(endpoint['private_key'], 'QUERYKEY');
      expect(endpoint['address'], <String>['10.6.0.2/32']);
      final List<Object?> peers = endpoint['peers']! as List<Object?>;
      final Map<Object?, Object?> peer = peers.first! as Map<Object?, Object?>;
      expect(peer['address'], '1.2.3.4');
      expect(peer['port'], 51820);
      expect(peer.containsKey('pre_shared_key'), isFalse);
      expect(peer.containsKey('persistent_keepalive_interval'), isFalse);
      expect(result.proxies.single.name, '1.2.3.4:51820');
    });

    test('awg link nests amnezia params and clamps mtu to 1280', () {
      final ParseResult result = parseSubscriptionContent(
        'awg://AWGKEY@awg.example.com:443'
        '?publickey=AWGPUB&jc=4&jmin=40&jmax=70&s1=15&s2=10&s3=0&s4=0'
        '&h1=5&h2=1-5&h3=3&h4=7&i1=0.0.0.0&mtu=1500&address=10.8.1.7'
        '#AwgNode',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'wireguard');
      expect(proxy.isEndpoint, true);
      final Map<String, Object?> endpoint = proxy.outbound;
      expect(endpoint['tag'], 'AwgNode');
      // Amnezia clamps an explicit mtu to at most 1280.
      expect(endpoint['mtu'], 1280);
      final Map<Object?, Object?> amnezia =
          endpoint['amnezia']! as Map<Object?, Object?>;
      expect(amnezia['jc'], 4);
      expect(amnezia['jmin'], 40);
      expect(amnezia['jmax'], 70);
      expect(amnezia['s1'], 15);
      expect(amnezia['s2'], 10);
      expect(amnezia['s3'], 0);
      expect(amnezia['s4'], 0);
      // A pure integer stays a JSON number, a range a verbatim string.
      expect(amnezia['h1'], 5);
      expect(amnezia['h2'], '1-5');
      expect(amnezia['h3'], 3);
      expect(amnezia['h4'], 7);
      expect(amnezia['i1'], '0.0.0.0');
    });

    test('wireguard reserved parameter warns and is not emitted', () {
      final ParseResult result = parseSubscriptionContent(
        'wireguard://KEY@1.2.3.4?publickey=PEERPUB&reserved=AQID'
        '&address=10.2.0.2',
      );

      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.outbound.containsKey('reserved'), isFalse);
      expect(
        result.warnings.contains(
          'wireguard "reserved" is not supported by this sing-box build; '
          'ignored.',
        ),
        isTrue,
      );
    });
  });

  group('vpn:// links', () {
    test('amnezia container parses an endpoint with DNS placeholders', () {
      final String json = jsonEncode(<String, Object?>{
        'containers': <Object?>[
          <String, Object?>{
            'awg': <String, Object?>{'last_config': _amneziaIni},
          },
        ],
        'dns1': '9.9.9.9',
        'dns2': '1.0.0.1',
        'description': 'Amnezia Node',
      });

      final ParseResult result = parseSubscriptionContent(
        _qCompressVpnLink(json),
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'wireguard');
      expect(proxy.name, 'AmneziaName'); // the fragment wins over description
      expect(proxy.isEndpoint, true);
      final Map<String, Object?> endpoint = proxy.outbound;
      expect(endpoint['tag'], 'AmneziaName');
      // Amnezia params clamp the INI mtu (1420) down to 1280.
      expect(endpoint['mtu'], 1280);
      expect(endpoint['private_key'], 'AMNEZIAKEY');
      expect(endpoint['address'], <String>['10.8.1.7/32', 'fd42::7/128']);
      final Map<Object?, Object?> amnezia =
          endpoint['amnezia']! as Map<Object?, Object?>;
      expect(amnezia['jc'], 4);
      expect(amnezia['jmin'], 40);
      expect(amnezia['jmax'], 70);
      expect(amnezia['s1'], 15);
      expect(amnezia['s2'], 10);
      expect(amnezia['h1'], 1234567); // pure int stays a number
      expect(amnezia['h2'], '3-7'); // range stays a string
      expect(amnezia['i1'], '<obfs template>');
      final List<Object?> peers = endpoint['peers']! as List<Object?>;
      final Map<Object?, Object?> peer = peers.first! as Map<Object?, Object?>;
      expect(peer['address'], '1.2.3.4');
      expect(peer['port'], 443);
      expect(peer['public_key'], 'AMNEZIAPUB');
      expect(peer['pre_shared_key'], 'AMNEZIAPSK');
      expect(peer['persistent_keepalive_interval'], 25);
      expect(peer['allowed_ips'], <String>['0.0.0.0/0', '::/0']);
    });

    test('a wireguard container config over raw zlib also imports', () {
      final String json = jsonEncode(<String, Object?>{
        'containers': <Object?>[
          <String, Object?>{
            'wireguard': <String, Object?>{'config': _plainIni},
          },
        ],
      });

      final ParseResult result = parseSubscriptionContent(_zlibVpnLink(json));

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'wireguard');
      expect(proxy.isEndpoint, true);
      expect(proxy.name, 'amnezia-awg'); // no fragment, no description
      final Map<String, Object?> endpoint = proxy.outbound;
      expect(endpoint['mtu'], 1408); // no amnezia, no MTU line
      expect(endpoint['private_key'], 'WGKEY1');
      expect(endpoint.containsKey('amnezia'), isFalse);
      final List<Object?> peers = endpoint['peers']! as List<Object?>;
      final Map<Object?, Object?> peer = peers.first! as Map<Object?, Object?>;
      expect(peer['public_key'], 'WGPUB1');
      expect(peer['port'], 51820);
    });

    test('multiple containers produce one indexed endpoint each', () {
      final String json = jsonEncode(<String, Object?>{
        'containers': <Object?>[
          <String, Object?>{
            'awg': <String, Object?>{'last_config': _plainIni},
          },
          <String, Object?>{
            'awg': <String, Object?>{'last_config': _plainIni2},
          },
        ],
      });

      final ParseResult result = parseSubscriptionContent(
        _qCompressVpnLink(json, label: ''),
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(2));
      expect(result.proxies[0].name, 'amnezia-awg-1');
      expect(result.proxies[1].name, 'amnezia-awg-2');
      expect(result.proxies[0].outbound['private_key'], 'WGKEY1');
      expect(result.proxies[1].outbound['private_key'], 'WGKEY2');
      expect(result.proxies[0].outbound['peers'], hasLength(1));
    });

    test('a root-level implicit container imports as one endpoint', () {
      final String json = jsonEncode(<String, Object?>{
        'awg': <String, Object?>{'last_config': _plainIni},
        'description': 'Implicit Node',
      });
      final String link =
          'vpn://${base64Url.encode(utf8.encode(json)).replaceAll('=', '')}';

      final ParseResult result = parseSubscriptionContent(link);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.name, 'Implicit Node');
      expect(result.proxies.single.isEndpoint, true);
    });

    test('malformed base64 payload yields a warning', () {
      final ParseResult result = parseSubscriptionContent(
        'vpn://!!!not-base64!!!',
      );

      expect(result.proxies, isEmpty);
      expect(
        result.warnings.contains(
          'Skipped vpn:// link: could not decode the payload.',
        ),
        isTrue,
      );
    });
  });

  group('masque links', () {
    test('masque link with profile params maps to a masque outbound', () {
      final ParseResult result = parseSubscriptionContent(
        'masque://profilekey123@162.159.198.2:2408?http2=1&ipv6=0'
        '&sni=cf.example&insecure=1&id=myid&token=mytoken#WARP',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'masque');
      expect(proxy.name, 'WARP');
      expect(proxy.isEndpoint, false);
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'masque');
      expect(outbound['tag'], 'WARP');
      expect(outbound['address'], '162.159.198.2');
      expect(outbound['port'], 2408);
      expect(outbound['use_http2'], true);
      expect(outbound.containsKey('use_ipv6'), isFalse);
      expect(outbound.containsKey('system'), isFalse);
      expect(outbound.containsKey('allowed_ips'), isFalse);
      expect(outbound.containsKey('congestion_controller'), isFalse);
      final Map<Object?, Object?> profile =
          outbound['profile']! as Map<Object?, Object?>;
      expect(profile['private_key'], 'profilekey123');
      expect(profile['id'], 'myid');
      expect(profile['auth_token'], 'mytoken');
      expect(profile.containsKey('license_key'), isFalse);
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['server_name'], 'cf.example');
      expect(tls['insecure'], true);
    });

    test('minimal masque link omits port, profile and tls', () {
      final ParseResult result = parseSubscriptionContent(
        'masque://example.com#Min',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'masque');
      expect(outbound['tag'], 'Min');
      expect(outbound['address'], 'example.com');
      expect(outbound.containsKey('port'), isFalse);
      expect(outbound.containsKey('profile'), isFalse);
      expect(outbound.containsKey('tls'), isFalse);
    });
  });

  group('slipstream links', () {
    test('slipstream share links are parsed', () {
      final ParseResult result = parseSubscriptionContent(
        'slipstream://tunnel.example.com:5301?domain=t.example.com'
        '&sni=t.example.com&insecure=1&keep_alive=400ms#Slip',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'slipstream');
      expect(proxy.name, 'Slip');
      expect(proxy.isEndpoint, false);
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'slipstream');
      expect(outbound['tag'], 'Slip');
      expect(outbound['server'], 'tunnel.example.com');
      expect(outbound['server_port'], 5301);
      expect(outbound['domain'], 't.example.com');
      expect(outbound['keep_alive_interval'], '400ms');
      expect(outbound['tls'], <String, Object?>{
        'enabled': true,
        'server_name': 't.example.com',
        'insecure': true,
      });
    });

    test('a minimal slipstream share link omits optional fields', () {
      final ParseResult result = parseSubscriptionContent(
        'slipstream://1.2.3.4?domain=t.example.com#mini',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'slipstream');
      expect(outbound['tag'], 'mini');
      expect(outbound['server'], '1.2.3.4');
      expect(outbound['domain'], 't.example.com');
      expect(outbound.containsKey('server_port'), isFalse);
      expect(outbound.containsKey('keep_alive_interval'), isFalse);
      expect(outbound['tls'], <String, Object?>{'enabled': true});
    });

    test('a slipstream share link without domain is rejected', () {
      final ParseResult result = parseSubscriptionContent(
        'slipstream://1.2.3.4:53?insecure=1',
      );

      expect(result.proxies, isEmpty);
      expect(result.warnings, isNotEmpty);
    });
  });

  group('dnstt links', () {
    test('dnstt share links are parsed', () {
      final ParseResult result = parseSubscriptionContent(
        'dnstt://203.0.113.2:5300?domain=t.example.com'
        '&public_key=$_dnsttKey&transport=dot&sni=dns.example.com'
        '&insecure=1&idle_timeout=90s&setup_timeout=5s#Tunnel',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'dnstt');
      expect(proxy.name, 'Tunnel');
      expect(proxy.isEndpoint, false);
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'dnstt');
      expect(outbound['tag'], 'Tunnel');
      expect(outbound['server'], '203.0.113.2');
      expect(outbound['server_port'], 5300);
      expect(outbound['domain'], 't.example.com');
      expect(outbound['public_key'], _dnsttKey);
      expect(outbound['idle_timeout'], '90s');
      expect(outbound['setup_timeout'], '5s');
      expect(outbound['tls'], <String, Object?>{
        'enabled': true,
        'server_name': 'dns.example.com',
        'insecure': true,
      });
    });

    test('a minimal dnstt share link omits optional fields', () {
      final ParseResult result = parseSubscriptionContent(
        'dnstt://1.2.3.4?domain=t.example.com&public_key=$_dnsttKey#mini',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'dnstt');
      expect(outbound['tag'], 'mini');
      expect(outbound['server'], '1.2.3.4');
      expect(outbound['domain'], 't.example.com');
      expect(outbound['public_key'], _dnsttKey);
      expect(outbound.containsKey('server_port'), isFalse);
      expect(outbound.containsKey('transport'), isFalse);
      expect(outbound.containsKey('tls'), isFalse);
    });

    test('a dnstt share link without public_key is rejected', () {
      final ParseResult result = parseSubscriptionContent(
        'dnstt://1.2.3.4:53?domain=t.example.com',
      );

      expect(result.proxies, isEmpty);
      expect(result.warnings, anyElement(contains('public_key')));
    });

    test('a dnstt share link with an unknown transport is rejected', () {
      final ParseResult result = parseSubscriptionContent(
        'dnstt://1.2.3.4:53?domain=t.example.com'
        '&public_key=$_dnsttKey&transport=quic',
      );

      expect(result.proxies, isEmpty);
      expect(result.warnings, anyElement(contains('transport')));
    });
  });

  group('ssh links', () {
    test('ssh share links are parsed', () {
      final ParseResult result = parseSubscriptionContent(
        'ssh://tunnel:s3cret@203.0.113.2:2222?'
        'private_key_path=/etc/sing-box/id_ed25519'
        '&host_key_algorithm=ssh-ed25519'
        '&cipher=aes128-gcm@openssh.com,chacha20-poly1305@openssh.com'
        '&client_version=SSH-2.0-OpenSSH_9.6#Box',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'ssh');
      expect(proxy.name, 'Box');
      expect(proxy.isEndpoint, false);
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'ssh');
      expect(outbound['tag'], 'Box');
      expect(outbound['server'], '203.0.113.2');
      expect(outbound['server_port'], 2222);
      expect(outbound['user'], 'tunnel');
      expect(outbound['password'], 's3cret');
      expect(outbound['private_key_path'], '/etc/sing-box/id_ed25519');
      // A single-element list collapses to the plain string.
      expect(outbound['host_key_algorithms'], 'ssh-ed25519');
      expect(outbound['cipher'], <String>[
        'aes128-gcm@openssh.com',
        'chacha20-poly1305@openssh.com',
      ]);
      expect(outbound['client_version'], 'SSH-2.0-OpenSSH_9.6');
      expect(outbound.containsKey('tls'), isFalse);
    });

    test('a minimal ssh share link omits optional fields', () {
      final ParseResult result = parseSubscriptionContent('ssh://user@host');

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'ssh');
      expect(outbound['tag'], 'host:22');
      expect(outbound['server'], 'host');
      expect(outbound['user'], 'user');
      expect(outbound.containsKey('password'), isFalse);
      expect(outbound.containsKey('server_port'), isFalse);
    });

    test('an ssh share link without a host is skipped', () {
      final ParseResult result = parseSubscriptionContent(
        'ssh://?user=user&password=pw',
      );

      expect(result.proxies, isEmpty);
      expect(result.warnings, isNotEmpty);
    });
  });

  group('ghost:// links', () {
    String ghostLink(Object json, {bool urlSafe = false, bool padded = true}) {
      final String encoded = (urlSafe ? base64Url : base64).encode(
        utf8.encode(jsonEncode(json)),
      );
      return 'ghost://${padded ? encoded : encoded.replaceAll('=', '')}';
    }

    test('a base64 outbound object imports directly', () {
      final String link = ghostLink(<String, Object?>{
        'type': 'jitsi',
        'tag': 'Jitsi',
        'room_url': 'https://meet.example.com/olcrtc-demo',
        'key': '00',
        'transport': 'datachannel',
      });

      final ParseResult result = parseSubscriptionContent(link);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'jitsi');
      expect(proxy.name, 'Jitsi');
      expect(
        proxy.outbound['room_url'],
        'https://meet.example.com/olcrtc-demo',
      );
      expect(proxy.outbound['transport'], 'datachannel');
    });

    test('a base64url whole config imports outbounds and endpoints', () {
      final String link = ghostLink(
        <String, Object?>{
          'outbounds': <Object?>[
            <String, Object?>{
              'type': 'vless',
              'server': 'a.example.com',
              'server_port': 443,
              'uuid': 'u',
            },
          ],
          'endpoints': <Object?>[
            <String, Object?>{
              'type': 'wireguard',
              'tag': 'wg',
              'address': <String>['10.0.0.1/32'],
            },
          ],
        },
        urlSafe: true,
        padded: false,
      );

      final ParseResult result = parseSubscriptionContent(link);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(2));
      expect(result.proxies[0].type, 'vless');
      expect(result.proxies[0].name, 'vless-1');
      expect(result.proxies[1].type, 'wireguard');
      expect(result.proxies[1].name, 'wg');
      expect(result.proxies[1].isEndpoint, isTrue);
    });

    test('a raw JSON payload is accepted and a fragment is ignored', () {
      final ParseResult raw = parseSubscriptionContent(
        'ghost://{"type":"shadowsocks","tag":"ss1","server":"s.example.com",'
        '"server_port":8388,"method":"aes-128-gcm","password":"pw"}',
      );
      expect(raw.warnings, isEmpty);
      expect(raw.proxies.single.type, 'shadowsocks');
      expect(raw.proxies.single.name, 'ss1');

      final String encoded = base64Encode(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'type': 'jitsi',
            'tag': 'FromLink',
            'room_url': 'https://meet.example.com/room',
          }),
        ),
      );
      final ParseResult withFragment = parseSubscriptionContent(
        'ghost://$encoded#ignored',
      );
      expect(withFragment.warnings, isEmpty);
      expect(withFragment.proxies.single.name, 'FromLink');
    });

    test('a percent-encoded base64 payload is decoded', () {
      final String encoded = base64Encode(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'type': 'slipstream',
            'tag': 'slip',
            'domain': 't.example.com',
          }),
        ),
      );
      final ParseResult result = parseSubscriptionContent(
        'ghost://${Uri.encodeComponent(encoded)}',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies.single.type, 'slipstream');
      expect(result.proxies.single.name, 'slip');
    });

    test('ghost links mix with other share links in one subscription', () {
      final String ghost = ghostLink(<String, Object?>{
        'type': 'jitsi',
        'tag': 'Jitsi',
        'room_url': 'https://meet.example.com/room',
      });
      final ParseResult result = parseSubscriptionContent(
        'vless://u@a.example.com:443?security=tls#NodeA\n$ghost',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(2));
      expect(result.proxies[0].name, 'NodeA');
      expect(result.proxies[1].type, 'jitsi');
    });

    test('a malformed payload is skipped with a warning', () {
      final ParseResult result = parseSubscriptionContent(
        'ghost://not_valid_base64!!',
      );

      expect(result.proxies, isEmpty);
      expect(result.warnings.any((String w) => w.contains('ghost')), isTrue);
    });
  });

  group('limiter wrapper outbounds', () {
    const String configWithLimiter =
        '{"outbounds":['
        '{"type":"direct","tag":"direct"},'
        '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
        '{"type":"bandwidth-limiter","tag":"bw","strategy":"global",'
        '"mode":"bidirectional","speed":"2MB",'
        '"route":{"rules":[],"final":"node"}}'
        '],"route":{"final":"bw"}}';

    test('a limiter is imported as a wrapper, not as a proxy', () {
      final ParseResult result = parseSubscriptionContent(configWithLimiter);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.type, 'vless');
      expect(result.wrappers, hasLength(1));
      final ParsedWrapper wrapper = result.wrappers.single;
      expect(wrapper.type, 'bandwidth-limiter');
      expect(wrapper.tag, 'bw');
      expect(wrapper.outbound['speed'], '2MB');
      expect(result.wrapperEntryTag, 'bw');
    });

    test('the built config keeps the limiter explicit hop', () {
      final ParseResult parsed = parseSubscriptionContent(configWithLimiter);
      final String built = buildSingboxConfig(
        parsed.proxies,
        wrappers: parsed.wrappers,
        wrapperEntryTag: parsed.wrapperEntryTag,
        routeFinal: parsed.routeFinal,
        routeRules: parsed.routeRules,
      );
      final Map<String, Object?> config =
          jsonDecode(built) as Map<String, Object?>;
      final List<Object?> outbounds = config['outbounds']! as List<Object?>;

      final Map<String, Object?> selector =
          outbounds.first! as Map<String, Object?>;
      expect(selector['type'], 'selector');
      expect(selector['outbounds'], <Object?>['node']);

      final Map<String, Object?> wrapper = outbounds
          .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
          .firstWhere((Map<String, Object?> entry) => entry['tag'] == 'bw');
      expect(wrapper['type'], 'bandwidth-limiter');
      expect(wrapper['strategy'], 'global');
      expect(wrapper['mode'], 'bidirectional');
      expect(wrapper['speed'], '2MB');
      // The wrapper's explicit hop survives instead of being replaced by the
      // generated `proxy` selector.
      expect(wrapper['route'], <String, Object?>{'final': 'node'});
      // The limiter is never a selector member / selectable server.
      expect(selector['outbounds'], isNot(contains('bw')));
      // The route section enters through the limiter.
      expect((config['route']! as Map)['final'], 'bw');
    });

    test('a full config keeps its declared limiter chain order', () {
      const String multi =
          '{"outbounds":['
          '{"type":"direct","tag":"direct"},'
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
          '{"type":"bandwidth-limiter","tag":"bidirectional","strategy":"global",'
          '"mode":"bidirectional","speed":"5MB","route":{"final":"direct"}},'
          '{"type":"bandwidth-limiter","tag":"upload","strategy":"global",'
          '"mode":"upload","speed":"3MB","route":{"final":"bidirectional"}},'
          '{"type":"bandwidth-limiter","tag":"download","strategy":"global",'
          '"mode":"download","speed":"3MB","route":{"final":"upload"}}'
          '],"route":{"final":"download"}}';

      final ParseResult parsed = parseSubscriptionContent(multi);
      expect(parsed.wrappers.map((ParsedWrapper w) => w.tag), <String>[
        'bidirectional',
        'upload',
        'download',
      ]);
      expect(parsed.wrapperEntryTag, 'download');

      final String built = buildSingboxConfig(
        parsed.proxies,
        wrappers: parsed.wrappers,
        wrapperEntryTag: parsed.wrapperEntryTag,
        routeFinal: parsed.routeFinal,
        routeRules: parsed.routeRules,
      );
      final Map<String, Object?> config =
          jsonDecode(built) as Map<String, Object?>;
      Map<String, Object?> wrapper(String tag) => (config['outbounds']! as List)
          .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
          .firstWhere((Map<String, Object?> entry) => entry['tag'] == tag);

      expect((config['route']! as Map)['final'], 'download');
      expect(wrapper('download')['route'], <String, Object?>{
        'final': 'upload',
      });
      expect(wrapper('upload')['route'], <String, Object?>{
        'final': 'bidirectional',
      });
      expect(wrapper('bidirectional')['route'], <String, Object?>{
        'final': 'direct',
      });

      // The generated config re-imports into the same structure.
      final ParseResult again = parseSubscriptionContent(built);
      expect(again.wrappers, hasLength(3));
      expect(again.wrapperEntryTag, 'download');
      expect(
        buildSingboxConfig(
          again.proxies,
          wrappers: again.wrappers,
          wrapperEntryTag: again.wrapperEntryTag,
          routeFinal: again.routeFinal,
          routeRules: again.routeRules,
        ),
        built,
      );
    });

    test('wrapper route rules are dropped with a warning', () {
      const String withRules =
          '{"outbounds":['
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
          '{"type":"connection-limiter","tag":"conn","strategy":"global","count":10,'
          '"route":{"rules":[{"domain":["blocked.example"],"outbound":"node"}],'
          '"final":"node"}}'
          '],"route":{"final":"conn"}}';

      final ParseResult parsed = parseSubscriptionContent(withRules);
      expect(parsed.wrappers, hasLength(1));
      expect(
        parsed.warnings.any(
          (String w) => w.contains('route rules are not imported'),
        ),
        isTrue,
      );

      final String built = buildSingboxConfig(
        parsed.proxies,
        wrappers: parsed.wrappers,
        wrapperEntryTag: parsed.wrapperEntryTag,
        routeFinal: parsed.routeFinal,
        routeRules: parsed.routeRules,
      );
      final Map<String, Object?> wrapper =
          (jsonDecode(built)['outbounds'] as List)
              .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
              .firstWhere(
                (Map<String, Object?> entry) => entry['tag'] == 'conn',
              );
      expect(wrapper['route'], <String, Object?>{'final': 'node'});
    });

    test('a ghost limiter keeps its hidden VLESS/Jitsi chain', () {
      const String source =
          '{"outbounds":['
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
          '{"type":"jitsi","tag":"jitsi-hidden","room_url":"https://meet.example/room","key":"00"},'
          '{"type":"vless","tag":"node-hidden","server":"a.example.com","server_port":443,"uuid":"u","detour":"jitsi-hidden"},'
          '{"type":"bandwidth-limiter","tag":"bs-1","strategy":"global","speed":"2Mbps","route":{"final":"node-hidden"}}'
          '],"route":{"final":"bs-1"}}';
      final String link =
          'ghost://${base64Url.encode(utf8.encode(source)).replaceAll('=', '')}';

      final ParseResult parsed = parseSubscriptionContent(link);
      expect(parsed.routeFinal, 'bs-1');
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(
          parsed.proxies,
          wrappers: parsed.wrappers,
          wrapperEntryTag: parsed.wrapperEntryTag,
          routeFinal: parsed.routeFinal,
          routeRules: parsed.routeRules,
          routeExtra: parsed.routeExtra,
        ),
      ) as Map<String, Object?>;
      final List<Map<String, Object?>> outbounds =
          (config['outbounds']! as List<Object?>)
              .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
              .toList();
      Map<String, Object?> outbound(String tag) => outbounds.firstWhere(
        (Map<String, Object?> entry) => entry['tag'] == tag,
      );

      expect((config['route']! as Map)['final'], 'bs-1');
      expect(outbound('bs-1')['route'], <String, Object?>{
        'final': 'node-hidden',
      });
      expect(outbound('node-hidden')['detour'], 'jitsi-hidden');
      // Hidden entries stay configured, but the limiter is the visible entry.
      expect(outbound('bs-1')['type'], 'bandwidth-limiter');
      expect(outbound('node-hidden')['tag'], endsWith('-hidden'));
      expect(outbound('jitsi-hidden')['tag'], endsWith('-hidden'));
    });

    test('a ghost config keeps route.final and copies route.rules', () {
      const String source =
          '{"outbounds":['
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"}'
          '],"route":{"final":"node","rule_set":['
          '{"tag":"rs","type":"remote","format":"source","url":"https://rules.example/list"}'
          '],"rules":['
          '{"domain_suffix":["kept.example"],"outbound":"node"},'
          '{"ip_cidr":["203.0.113.0/24"],"outbound":"gone"}'
          ']}}';
      final String link =
          'ghost://${base64Url.encode(utf8.encode(source)).replaceAll('=', '')}';

      final ParseResult parsed = parseSubscriptionContent(link);
      expect(parsed.routeFinal, 'node');
      expect(parsed.routeRules, hasLength(2));

      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(
          parsed.proxies,
          wrappers: parsed.wrappers,
          wrapperEntryTag: parsed.wrapperEntryTag,
          routeFinal: parsed.routeFinal,
          routeRules: parsed.routeRules,
          routeExtra: parsed.routeExtra,
        ),
      ) as Map<String, Object?>;
      final Map<String, Object?> route =
          config['route']! as Map<String, Object?>;
      expect(route['final'], 'node');
      expect(route['rule_set'], isA<List<Object?>>());
      expect(
        ((route['rule_set']! as List<Object?>).first! as Map)['tag'],
        'rs',
      );
      final List<Object?> rules = route['rules']! as List<Object?>;
      // The kept rule still points at the imported proxy; the rule whose
      // outbound was not imported is dropped; the private fallback remains.
      expect(rules, hasLength(2));
      expect((rules.first! as Map)['outbound'], 'node');
      expect((rules.first! as Map)['domain_suffix'], <Object?>['kept.example']);
      expect((rules.last! as Map)['ip_is_private'], true);
    });

    test('all four limiter types are recognized as wrappers', () {
      const String all =
          '{"outbounds":['
          '{"type":"vless","tag":"node","server":"a.example.com","server_port":443,"uuid":"u"},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global","speed":"1MB","route":{"final":"node"}},'
          '{"type":"connection-limiter","tag":"cc","strategy":"global","count":1,"route":{"final":"node"}},'
          '{"type":"traffic-limiter","tag":"tb","strategy":"global","total":"1GB","route":{"final":"node"}},'
          '{"type":"rate-limiter","tag":"rl","strategy":"global","count":1,"interval":"1s","route":{"final":"node"}}'
          '],"route":{"final":"bw"}}';

      final ParseResult parsed = parseSubscriptionContent(all);
      expect(parsed.warnings, isEmpty);
      expect(parsed.wrappers.map((ParsedWrapper w) => w.type), <String>[
        'bandwidth-limiter',
        'connection-limiter',
        'traffic-limiter',
        'rate-limiter',
      ]);
      expect(parsed.proxies, hasLength(1));
    });
  });

  group('whole-text JSON', () {
    test('sing-box outbounds JSON is imported with tag fallback', () {
      const String text =
          '{"outbounds":['
          '{"type":"vless","tag":"vless-node","server":"a.com","server_port":443,"uuid":"u"},'
          '{"type":"vmess","server":"b.com","server_port":1,"uuid":"u2"},'
          '{"type":"selector","tag":"sel","outbounds":["vless-node"]},'
          '{"type":"direct","tag":"direct"},'
          '{"type":"wireguard","tag":"wg"}'
          ']}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(3));
      expect(result.proxies[0].name, 'vless-node');
      expect(result.proxies[0].type, 'vless');
      expect(result.proxies[0].outbound['server'], 'a.com');
      expect(result.proxies[0].outbound['tag'], 'vless-node');
      expect(result.proxies[1].type, 'vmess');
      expect(result.proxies[1].name, 'vmess-2'); // tag fallback (index 1)
      // A wireguard JSON object inside "outbounds" is re-homed into an
      // endpoint proxy (the engine only supports wireguard as an endpoint).
      expect(result.proxies[2].type, 'wireguard');
      expect(result.proxies[2].name, 'wg');
      expect(result.proxies[2].isEndpoint, true);
      // selector/direct envelope types are skipped silently.
    });

    test('jitsi outbounds are imported without an unsupported warning', () {
      const String text =
          '{"outbounds":['
          '{"type":"jitsi","tag":"Jitsi",'
          '"room_url":"https://meet.example.com/olcrtc-demo",'
          '"key":"0000000000000000000000000000000000000000000000000000000000000000",'
          '"transport":"datachannel","verbose":true}'
          ']}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'jitsi');
      expect(proxy.name, 'Jitsi');
      expect(proxy.isEndpoint, false);
      expect(proxy.outbound['type'], 'jitsi');
      expect(
        proxy.outbound['room_url'],
        'https://meet.example.com/olcrtc-demo',
      );
      expect(
        proxy.outbound['key'],
        '0000000000000000000000000000000000000000000000000000000000000000',
      );
      expect(proxy.outbound['transport'], 'datachannel');
      expect(proxy.outbound['verbose'], true);
    });

    test('jitsi-turn outbounds and their detour chains are imported', () {
      const String text =
          '{"outbounds":['
          '{"type":"vless","tag":"node-hidden","server":"a.example.com",'
          '"server_port":443,"uuid":"u","detour":"turn-hidden"},'
          '{"type":"jitsi-turn","tag":"turn-hidden","server":"turn.example.com",'
          '"server_port":443,"password":"secret",'
          '"room_url":"https://meet.example.com/room","mtu":1300}'
          '],"route":{"final":"node-hidden"}}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(2));
      final ParsedProxy turn = result.proxies[1];
      expect(turn.type, 'jitsi-turn');
      expect(turn.name, 'turn-hidden');
      expect(turn.isEndpoint, false);
      expect(turn.outbound['type'], 'jitsi-turn');
      expect(turn.outbound['server'], 'turn.example.com');
      expect(turn.outbound['server_port'], 443);
      expect(turn.outbound['password'], 'secret');
      expect(turn.outbound['mtu'], 1300);

      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(result.proxies, routeFinal: result.routeFinal),
      ) as Map<String, Object?>;
      final List<Map<String, Object?>> outbounds =
          (config['outbounds']! as List<Object?>)
              .cast<Map<String, Object?>>();
      Map<String, Object?> outbound(String tag) => outbounds.firstWhere(
        (Map<String, Object?> entry) => entry['tag'] == tag,
      );

      expect(outbound('turn-hidden')['type'], 'jitsi-turn');
      expect(outbound('node-hidden')['detour'], 'turn-hidden');
      expect((config['route']! as Map)['final'], 'node-hidden');
    });

    test('slipstream outbounds are imported without an unsupported warning', () {
      const String text =
          '{"outbounds":['
          '{"type":"slipstream","tag":"Slipstream","server":"1.2.3.4",'
          '"server_port":5301,"domain":"t.example.com",'
          '"resolvers":["8.8.8.8"],"keep_alive_interval":"400ms",'
          '"tls":{"enabled":true,"server_name":"t.example.com","insecure":true}'
          '}]}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'slipstream');
      expect(proxy.name, 'Slipstream');
      expect(proxy.isEndpoint, false);
      expect(proxy.outbound['domain'], 't.example.com');
      expect(proxy.outbound['resolvers'], <String>['8.8.8.8']);
      expect(proxy.outbound['keep_alive_interval'], '400ms');
      final Map<Object?, Object?> tls =
          proxy.outbound['tls']! as Map<Object?, Object?>;
      expect(tls['enabled'], true);
    });

    test('dnstt outbounds are imported without an unsupported warning', () {
      const String text =
          '{"outbounds":['
          '{"type":"dnstt","tag":"Dnstt","server":"203.0.113.2",'
          '"server_port":5300,"domain":"t.example.com",'
          '"public_key":"$_dnsttKey","transport":"dot",'
          '"idle_timeout":"2m","setup_timeout":"10s",'
          '"tls":{"enabled":true,"server_name":"dns.example.com","insecure":true}'
          '}]}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'dnstt');
      expect(proxy.name, 'Dnstt');
      expect(proxy.isEndpoint, false);
      expect(proxy.outbound['type'], 'dnstt');
      expect(proxy.outbound['domain'], 't.example.com');
      expect(proxy.outbound['public_key'], _dnsttKey);
      expect(proxy.outbound['transport'], 'dot');
      expect(proxy.outbound['idle_timeout'], '2m');
      final Map<Object?, Object?> tls =
          proxy.outbound['tls']! as Map<Object?, Object?>;
      expect(tls['server_name'], 'dns.example.com');
      expect(tls['insecure'], true);
    });

    test('ssh outbounds are imported without an unsupported warning', () {
      const String text =
          '{"outbounds":['
          '{"type":"ssh","tag":"Ssh","server":"203.0.113.2",'
          '"server_port":2222,"user":"tunnel","password":"s3cret",'
          '"private_key_path":"/etc/sing-box/id_ed25519",'
          '"host_key_algorithms":["ssh-ed25519"],'
          '"cipher":"aes128-gcm@openssh.com",'
          '"client_version":"SSH-2.0-OpenSSH_9.6"}'
          ']}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'ssh');
      expect(proxy.name, 'Ssh');
      expect(proxy.isEndpoint, false);
      expect(proxy.outbound['type'], 'ssh');
      expect(proxy.outbound['user'], 'tunnel');
      expect(proxy.outbound['password'], 's3cret');
      expect(proxy.outbound['private_key_path'], '/etc/sing-box/id_ed25519');
      expect(proxy.outbound['host_key_algorithms'], <String>['ssh-ed25519']);
      expect(proxy.outbound['cipher'], 'aes128-gcm@openssh.com');
      expect(proxy.outbound['client_version'], 'SSH-2.0-OpenSSH_9.6');
    });

    test('a top-level "endpoints" list imports as endpoint proxies', () {
      const String text =
          '{"endpoints":['
          '{"type":"wireguard","tag":"wg1","mtu":1408,'
          '"address":["10.0.0.2/32"],"private_key":"pk",'
          '"peers":[{"address":"peer.example.com","port":51820,"public_key":"pub"}]}'
          ']}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'wireguard');
      expect(proxy.name, 'wg1');
      expect(proxy.isEndpoint, true);
      expect(proxy.outbound['private_key'], 'pk');
      expect(proxy.outbound['address'], <String>['10.0.0.2/32']);
    });

    test('xray-style flat object maps id/address/port/security/network', () {
      const String text =
          '{"protocol":"vless","address":"x.example.com","port":443,'
          '"id":"b831381d-6324-4d53-ad4f-8cda48b30811","security":"reality",'
          '"sni":"s.example.com","pbk":"PUBK","sid":"SID1","fp":"chrome",'
          '"network":"grpc","serviceName":"GunService"}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'vless');
      expect(outbound['server'], 'x.example.com');
      expect(outbound['server_port'], 443);
      expect(outbound['uuid'], 'b831381d-6324-4d53-ad4f-8cda48b30811');
      final Map<Object?, Object?> tls =
          outbound['tls']! as Map<Object?, Object?>;
      expect(tls['reality'], isNotNull);
      final Map<Object?, Object?> transport =
          outbound['transport']! as Map<Object?, Object?>;
      expect(transport['type'], 'grpc');
      expect(transport['service_name'], 'GunService');
    });

    test('JSON array of share-link strings is parsed', () {
      const String text =
          '["vless://u@a.com:443#JsonA","trojan://p@b.com#JsonB"]';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.proxies, hasLength(2));
      expect(result.proxies[0].name, 'JsonA');
      expect(result.proxies[1].name, 'JsonB');
    });
  });

  group('xhttp and splithttp transports', () {
    test('vless xhttp link maps transport with host and mode', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://b831381d-6324-4d53-ad4f-8cda48b30811@x.example.com:443'
        '?type=xhttp&host=example.com&path=%2Fx&mode=packet-up#XhttpNode',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'vless');
      expect(proxy.name, 'XhttpNode');
      final Map<String, Object?> outbound = proxy.outbound;
      expect(outbound['type'], 'vless');
      expect(outbound['server'], 'x.example.com');
      expect(outbound['server_port'], 443);
      final Map<Object?, Object?> transport =
          outbound['transport']! as Map<Object?, Object?>;
      expect(transport, <Object?, Object?>{
        'type': 'xhttp',
        'path': '/x',
        'host': 'example.com',
        'mode': 'packet-up',
        'x_padding_bytes': '100-1000',
      });
    });

    test('an explicit x_padding_bytes is used instead of the default', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://b831381d-6324-4d53-ad4f-8cda48b30811@x.example.com:443'
        '?type=xhttp&path=%2Fx&x_padding_bytes=200-500#PaddedNode',
      );

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'vless');
      final Map<Object?, Object?> transport =
          outbound['transport']! as Map<Object?, Object?>;
      expect(transport, <Object?, Object?>{
        'type': 'xhttp',
        'path': '/x',
        'x_padding_bytes': '200-500',
      });
    });

    test(
      'splithttp transport normalizes to xhttp with the default padding',
      () {
        final ParseResult result = parseSubscriptionContent(
          'vless://b831381d-6324-4d53-ad4f-8cda48b30811@s.example.com:443'
          '?type=splithttp&path=%2Fs#SplitNode',
        );

        expect(result.warnings, isEmpty);
        expect(result.proxies, hasLength(1));
        final Map<String, Object?> outbound = result.proxies.single.outbound;
        expect(outbound['type'], 'vless');
        final Map<Object?, Object?> transport =
            outbound['transport']! as Map<Object?, Object?>;
        expect(transport, <Object?, Object?>{
          'type': 'xhttp',
          'path': '/s',
          // The fork rejects xhttp transports whose padding bounds are zero,
          // so the default 100-1000 is always written (see _buildTransport).
          'x_padding_bytes': '100-1000',
        });
      },
    );

    test('xray-style JSON xhttp outbound maps to the xhttp transport', () {
      const String text =
          '{"protocol":"vless","address":"j.example.com","port":443,'
          '"id":"b831381d-6324-4d53-ad4f-8cda48b30811","network":"xhttp",'
          '"host":"example.com","path":"/x"}';

      final ParseResult result = parseSubscriptionContent(text);

      expect(result.warnings, isEmpty);
      expect(result.proxies, hasLength(1));
      final Map<String, Object?> outbound = result.proxies.single.outbound;
      expect(outbound['type'], 'vless');
      expect(outbound['server'], 'j.example.com');
      expect(outbound['server_port'], 443);
      final Map<Object?, Object?> transport =
          outbound['transport']! as Map<Object?, Object?>;
      expect(transport, <Object?, Object?>{
        'type': 'xhttp',
        'path': '/x',
        'host': 'example.com',
        // The fork rejects zero padding, so the default is written even
        // when the xray-style object carries no x_padding_bytes field.
        'x_padding_bytes': '100-1000',
      });
    });

    test('meek transport is still skipped with a warning', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://b831381d-6324-4d53-ad4f-8cda48b30811@m.example.com:443'
        '?type=meek#MeekNode',
      );

      expect(result.proxies, isEmpty);
      expect(
        result.warnings,
        contains('Unsupported transport "meek"; proxy skipped.'),
      );
    });
  });

  test('base64 multi-link subscription decodes to individual proxies', () {
    final String content =
        'vless://u1@a.example.com:443?security=tls#NodeA\n'
        'trojan://pw@b.example.com:443#NodeB\n'
        '# a comment line\n'
        'ssr://notsupported';
    final ParseResult result = parseSubscriptionContent(
      base64Encode(utf8.encode(content)),
    );

    expect(result.proxies, hasLength(2));
    expect(result.proxies[0].name, 'NodeA');
    expect(result.proxies[0].type, 'vless');
    expect(result.proxies[1].name, 'NodeB');
    expect(result.proxies[1].type, 'trojan');
    expect(result.warnings.any((String w) => w.contains('ssr')), isTrue);
  });

  test('base64url chunk without padding is padding-fixed and decoded', () {
    final String content = 'trojan://pw@p.example.com:443#Padded';
    final String unpadded = base64Encode(utf8.encode(content))
        .replaceAll('=', '');
    final ParseResult result = parseSubscriptionContent(unpadded);

    expect(result.warnings, isEmpty);
    expect(result.proxies, hasLength(1));
    expect(result.proxies.single.name, 'Padded');
  });

  test('line-wrapped base64 subscription is decoded as one payload', () {
    final String content =
        'vless://u1@a.example.com:443?security=tls#NodeA\n'
        'trojan://pw@b.example.com:443#NodeB';
    final String encoded = base64Encode(utf8.encode(content));
    final String wrapped = <String>[
      encoded.substring(0, 40),
      encoded.substring(40, 80),
      encoded.substring(80),
    ].join('\n');

    final ParseResult result = parseSubscriptionContent(wrapped);

    expect(result.proxies, hasLength(2));
    expect(result.proxies[0].name, 'NodeA');
    expect(result.proxies[1].name, 'NodeB');
  });

  group('buildSingboxConfig', () {
    test('wraps outbounds with selector, direct, inbound and route', () {
      final ParseResult parsed = parseSubscriptionContent(
        'vless://u@a.example.com:443?security=tls#NodeA\n'
        'trojan://p@b.example.com:443#NodeA',
      );
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(parsed.proxies),
      ) as Map<String, Object?>;

      expect((config['log']! as Map<Object?, Object?>)['level'], 'info');
      final List<Object?> inbounds = config['inbounds']! as List<Object?>;
      expect(inbounds, hasLength(1));
      final Map<Object?, Object?> inbound =
          inbounds.first! as Map<Object?, Object?>;
      expect(inbound['type'], 'mixed');
      expect(inbound['tag'], 'mixed-in');
      expect(inbound['listen'], '127.0.0.1');
      expect(inbound['listen_port'], 2080);

      final List<Object?> outbounds = config['outbounds']! as List<Object?>;
      final Map<Object?, Object?> selector =
          outbounds.first! as Map<Object?, Object?>;
      expect(selector['type'], 'selector');
      expect(selector['tag'], 'proxy');
      // Duplicate names are de-duplicated, one tag per proxy kept.
      expect(selector['outbounds'], hasLength(2));
      final Map<Object?, Object?> direct =
          outbounds.last! as Map<Object?, Object?>;
      expect(direct['type'], 'direct');
      expect(direct['tag'], 'direct');
      // The two proxy outbounds sit between the selector and direct, but the
      // duplicate "#NodeA" tags collapse to one tag each.
      expect(outbounds.length, 1 + 2 + 1);

      final Map<Object?, Object?> route =
          config['route']! as Map<Object?, Object?>;
      final List<Object?> rules = route['rules']! as List<Object?>;
      expect((rules.first! as Map<Object?, Object?>)['ip_is_private'], true);
      expect((rules.first! as Map<Object?, Object?>)['outbound'], 'direct');
      expect(route['final'], 'proxy');

      final Map<Object?, Object?> experimental =
          config['experimental']! as Map<Object?, Object?>;
      final Map<Object?, Object?> clashApi =
          experimental['clash_api']! as Map<Object?, Object?>;
      expect(clashApi['external_controller'], '127.0.0.1:9090');
      expect(clashApi['default_mode'], 'rule');
      final Map<Object?, Object?> cacheFile =
          experimental['cache_file']! as Map<Object?, Object?>;
      expect(cacheFile['enabled'], true);

      // The generated config carries the default dns section so domain
      // resolution works on every platform (the Android tun path in
      // particular has no OS-resolver fallback).
      expect(config['dns'], buildDefaultDnsSection());
    });

    test(
      'wireguard proxies land in top-level endpoints, referenced by selector',
      () {
        final ParseResult parsed = parseSubscriptionContent(
          'wireguard://WGKEY@wg.example.com:51820'
          '?publickey=WGPUB&address=10.2.0.2#Wg',
        );

        expect(parsed.proxies.single.isEndpoint, true);
        final Map<String, Object?> config = jsonDecode(
          buildSingboxConfig(parsed.proxies),
        ) as Map<String, Object?>;

        final List<Object?> endpoints = config['endpoints']! as List<Object?>;
        expect(endpoints, hasLength(1));
        final Map<Object?, Object?> endpoint =
            endpoints.first! as Map<Object?, Object?>;
        expect(endpoint['type'], 'wireguard');
        expect(endpoint['tag'], 'Wg');

        // The wireguard object is NOT inside `outbounds`.
        final List<Object?> outbounds = config['outbounds']! as List<Object?>;
        final List<Object?> outboundTags = <Object?>[
          for (final Object? outbound in outbounds)
            (outbound! as Map<Object?, Object?>)['tag'],
        ];
        expect(outboundTags, isNot(contains('Wg')));
        // But the selector still references the endpoint tag.
        final Map<Object?, Object?> selector =
            outbounds.first! as Map<Object?, Object?>;
        expect(selector['outbounds'], contains('Wg'));
      },
    );

    test('custom clashApiPort is honored', () {
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(const <ParsedProxy>[], clashApiPort: 9091),
      ) as Map<String, Object?>;
      final Map<Object?, Object?> experimental =
          config['experimental']! as Map<Object?, Object?>;
      final Map<Object?, Object?> clashApi =
          experimental['clash_api']! as Map<Object?, Object?>;
      expect(clashApi['external_controller'], '127.0.0.1:9091');
    });

    test('custom log level is honored', () {
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(const <ParsedProxy>[], logLevel: 'warn'),
      ) as Map<String, Object?>;
      expect((config['log']! as Map<Object?, Object?>)['level'], 'warn');
    });

    test('generated dns section matches the sing-box DNS server schema', () {
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(const <ParsedProxy>[]),
      ) as Map<String, Object?>;
      final Map<Object?, Object?> dns = config['dns']! as Map<Object?, Object?>;
      // option/dns.go of sing-box-extended: RawDNSOptions carries typed
      // `servers`, `final` (default-transport tag) and a `strategy` from
      // the documented DomainStrategy enum (option/types.go). `rules` are
      // deliberately omitted: the fixed default transport serves everything.
      final List<Object?> servers = dns['servers']! as List<Object?>;
      expect(servers, hasLength(2));
      // `local` carries no address fields (RawLocalDNSServerOptions only
      // wraps dialer options).
      final Map<Object?, Object?> local =
          servers.first! as Map<Object?, Object?>;
      expect(local['type'], 'local');
      expect(local.containsKey('server'), isFalse);
      // `udp` (RemoteDNSServerOptions) carries `server` plus optional
      // `server_port`, which defaults to 53 (dns/transport/udp.go).
      final Map<Object?, Object?> remote = servers[1]! as Map<Object?, Object?>;
      expect(remote['type'], 'udp');
      expect(remote['tag'], 'dns-remote');
      expect(remote['server'], '8.8.8.8');
      expect(remote.containsKey('server_port'), isFalse);
      expect(dns['final'], 'dns-remote');
      // Without `final` the FIRST server would become the default
      // transport (dns/transport_manager.go) - the resolver-less local one
      // on Android; the explicit final pins the udp resolver instead.
      expect(dns['strategy'], 'ipv4_only');
      expect(dns.containsKey('rules'), isFalse);
    });

    test('the dns section is freshly built per call (no shared state)', () {
      final Map<String, Object?> first = jsonDecode(
        buildSingboxConfig(const <ParsedProxy>[]),
      ) as Map<String, Object?>;
      final Map<String, Object?> second = jsonDecode(
        buildSingboxConfig(const <ParsedProxy>[]),
      ) as Map<String, Object?>;

      // Mutating one returned config must not leak into the next one.
      (first['dns']! as Map<Object?, Object?>)['strategy'] = 'tampered';
      expect(second['dns'], buildDefaultDnsSection());
    });
  });

  group('qWDTT', () {
    test('link with // is mapped to a native qwdtt outbound', () {
      final ParseResult result = parseSubscriptionContent(
        'qwdtt://config?name=Free&peer=1.2.3.4&hashes=h1,h2'
        '&workers=9&port=9000&pass=secret&dk=diag',
      );

      expect(result.warnings, isNotEmpty);
      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'qwdtt');
      expect(proxy.name, 'Free');
      expect(proxy.outbound['type'], 'qwdtt');
      expect(proxy.outbound['peer'], '1.2.3.4:56000');
      expect(proxy.outbound['password'], 'secret');
      expect(proxy.outbound['workers'], 9);
      expect(proxy.outbound['mode'], 'wg');
      expect(proxy.outbound['vk_auth'], 'teams');
      expect(proxy.outbound['vk_hashes'], <String>['h1', 'h2']);
    });

    test('qwdtt:config without // is accepted', () {
      final ParseResult result = parseSubscriptionContent(
        'qwdtt:config?name=Short&peer=1.2.3.4:443&pass=p&workers=18',
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.outbound['peer'], '1.2.3.4:443');
      expect(proxy.outbound['workers'], 10);
      expect(proxy.outbound['mode'], 'wg');
    });

    test('subscription profiles JSON is imported', () {
      final ParseResult result = parseSubscriptionContent(
        jsonEncode(<String, Object?>{
          'subscriptionName': 'qwdtt',
          'trafficUsedMb': 1,
          'trafficLimitMb': 100,
          'profiles': <Object?>[
            <String, Object?>{
              'name': 'Free',
              'peer': '1.2.3.4:56000',
              'hashes': 'h1,h2',
              'workers': 9,
              'pass': 'secret',
            },
          ],
        }),
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'qwdtt');
      expect(proxy.outbound['type'], 'qwdtt');
      expect(proxy.outbound['peer'], '1.2.3.4:56000');
      expect(proxy.outbound['password'], 'secret');
      expect(proxy.outbound['vk_hashes'], <String>['h1', 'h2']);
    });

    test('a bare profile object is imported', () {
      final ParseResult result = parseSubscriptionContent(
        jsonEncode(<String, Object?>{
          'name': 'Bare',
          'peer': '1.2.3.4',
          'vkHashes': <String>['h1'],
          'password': 'secret',
          'server_port': 443,
          'mode': 'raw',
        }),
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.name, 'Bare');
      expect(proxy.outbound['peer'], '1.2.3.4:443');
      expect(proxy.outbound['mode'], 'raw');
      expect(proxy.outbound['vk_hashes'], <String>['h1']);
    });

    test('legacy wdtt:// links are imported', () {
      final ParseResult result = parseSubscriptionContent(
        'wdtt://1.2.3.4:56000:56002:9000:secret:vk-hash',
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'qwdtt');
      expect(proxy.name, 'WDTT 1.2.3.4');
      expect(proxy.outbound['peer'], '1.2.3.4:56000');
      expect(proxy.outbound['direct_peer'], '1.2.3.4:56002');
      expect(proxy.outbound['password'], 'secret');
      expect(proxy.outbound['workers'], 9);
      expect(proxy.outbound['mode'], 'wg');
      expect(proxy.outbound['vk_hashes'], <String>['vk-hash']);
    });

    test('the app rawtun mode maps to the native raw mode', () {
      final ParseResult result = parseSubscriptionContent(
        jsonEncode(<String, Object?>{
          'name': 'Raw',
          'peer': '1.2.3.4',
          'password': 'secret',
          'mode': 'rawtun',
        }),
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.outbound['mode'], 'raw');
      expect(proxy.outbound['no_dtls'], true);
      expect(proxy.outbound['raw_peer'], '1.2.3.4:56003');
    });

    test('qWDTT raw and direct ports are mapped to listener overrides', () {
      final ParseResult result = parseSubscriptionContent(
        'qwdtt://config?name=Raw&peer=1.2.3.4:56000&pass=secret'
        '&mode=rawtun&raw=56013&direct=56012',
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.outbound['mode'], 'raw');
      expect(proxy.outbound['raw_peer'], '1.2.3.4:56013');
      expect(proxy.outbound['direct_peer'], '1.2.3.4:56012');
    });

    test('qWDTT JSON rawPort is mapped for a raw server', () {
      final ParseResult result = parseSubscriptionContent(
        jsonEncode(<String, Object?>{
          'name': 'RawServer',
          'peer': '1.2.3.4:56000',
          'password': 'secret',
          'mode': 'rawtun',
          'rawPort': 56023,
          'directPort': 56022,
        }),
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.outbound['raw_peer'], '1.2.3.4:56023');
      expect(proxy.outbound['direct_peer'], '1.2.3.4:56022');
    });

    test('native qwdtt outbound passes through', () {
      final ParseResult result = parseSubscriptionContent(
        jsonEncode(<String, Object?>{
          'outbounds': <Object?>[
            <String, Object?>{
              'type': 'qwdtt',
              'tag': 'native',
              'peer': '1.2.3.4:56000',
              'password': 'secret',
              'mode': 'wg',
            },
          ],
        }),
      );

      final ParsedProxy proxy = result.proxies.single;
      expect(proxy.type, 'qwdtt');
      expect(proxy.outbound['tag'], 'native');
      expect(proxy.outbound['peer'], '1.2.3.4:56000');
    });

    test('buildSingboxConfig keeps qwdtt outbounds', () {
      final ParseResult result = parseSubscriptionContent(
        'qwdtt://config?name=Free&peer=1.2.3.4&pass=secret',
      );
      final Map<String, Object?> config = jsonDecode(
        buildSingboxConfig(result.proxies),
      ) as Map<String, Object?>;
      final List<Object?> outbounds = config['outbounds']! as List<Object?>;
      final Map<Object?, Object?> qwdtt = outbounds
          .cast<Map<Object?, Object?>>()
          .firstWhere(
            (Map<Object?, Object?> outbound) => outbound['type'] == 'qwdtt',
          );
      expect(qwdtt['peer'], '1.2.3.4:56000');
      expect(qwdtt['password'], 'secret');
    });
  });

  group('tolerance', () {
    test('unparsable lines produce warnings and are skipped', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://u@good.example.com:443#Good\n'
        'not a proxy line at all\n'
        'ssz://unknown-scheme@example.com#Unknown\n',
      );

      expect(result.proxies, hasLength(1));
      expect(result.proxies.single.name, 'Good');
      expect(result.warnings, isNotEmpty);
    });

    test('empty content yields a warning', () {
      final ParseResult result = parseSubscriptionContent('   \n  ');
      expect(result.proxies, isEmpty);
      expect(result.warnings, isNotEmpty);
    });

    test('vless links without a name fall back to host:port', () {
      final ParseResult result = parseSubscriptionContent(
        'vless://u@noname.example.com:443',
      );
      expect(result.proxies.single.name, 'noname.example.com:443');
    });
  });
}
