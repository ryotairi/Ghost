// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the user-configurable DNS servers: DnsServer and
// AppSettings.dnsServers/dnsStrategy persistence (defaults, round-trip,
// unknown-type normalization), buildDnsSection's per-type server shapes,
// the first-non-local `final` pin, and the settings-driven dns section
// (ALWAYS written; it REPLACES any profile-carried `dns` section in full)
// on the Android VPN path (ensureAndroidVpnConfig) and the desktop write
// path (ensureDnsSection).
//
// The per-type shapes were validated against the shipped binary
// (sing-box-extended, `assets/singbox/sing-box-linux-amd64 check -c`):
// - `udp`/`tcp` accept {"type","tag","server"}; the transports default
//   server_port to 53 (dns/transport/udp.go, tcp.go), NOT 853 for tcp.
// - `tls`/`quic` accept {"type","tag","server"} WITHOUT a `tls` object
//   (RemoteTLSDNSServerOptions; the transport enables TLS itself and
//   defaults server_port to 853, dns/transport/tls.go, quic/quic.go);
//   an explicit {"tls":{"enabled":true,...}} object also passes.
// - `local` accepts {"type","tag"} but REJECTS a `server` key
//   ("json: unknown field \"server\"").
// - `strategy` accepts ipv4_only/ipv6_only/prefer_ipv4/prefer_ipv6 and may
//   be omitted entirely.
// - A remote server whose `server` is a DOMAIN name needs an explicit
//   `domain_resolver` in its own dial fields to pass check ("initialize
//   DNS server[1]: missing domain resolver for domain server address",
//   common/dialer/dialer.go: `dns.NewRemoteDialer` always sets
//   DirectResolver, so route.default_domain_resolver alone does NOT
//   satisfy it). buildDnsSection therefore emits `domain_resolver` on
//   every domain-addressed remote (resolver tag: the first IP-literal
//   remote, else the first local, else a fresh appended udp
//   "dns-bootstrap" server); IP addresses (the default, e.g. 8.8.8.8)
//   need no resolver. See the buildDnsSection doc comment.
//
// The empty-list / all-local fallback shape
// ({"servers":[{"type":"local","tag":"local-dns"}],"final":"local-dns"})
// also exits `sing-box check -c` with code 0.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';
import 'package:ghost_proxy/backend/subscription_parser.dart';

/// Decodes [json0] so tests can assert on the merged structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// A [DnsServer] with an optional address.
DnsServer _dns(String type, [String server = '']) =>
    DnsServer(type: type, server: server);

/// The parsed `dns.servers` entries of [json0] as plain maps.
List<Map<String, Object?>> _serversOf(String json0) {
  final Map<String, Object?> dns =
      _decode(json0)['dns']! as Map<String, Object?>;
  final List<Object?> servers = dns['servers']! as List<Object?>;
  return <Map<String, Object?>>[
    for (final Object? entry in servers)
      Map<String, Object?>.from(entry! as Map),
  ];
}

void main() {
  group('buildDnsSection - per-type server shapes', () {
    test('udp keeps server and omits server_port (transport default 53)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('udp', '8.8.8.8'),
      ]);

      final List<Object?> servers = section['servers']! as List<Object?>;
      expect(servers, hasLength(1));
      final Map<String, Object?> udp = Map<String, Object?>.from(
        servers.single! as Map,
      );
      expect(udp, <String, Object?>{
        'type': 'udp',
        'tag': defaultDnsRemoteTag,
        'server': '8.8.8.8',
      });
      expect(udp.containsKey('server_port'), isFalse); // default 53 applies
      expect(section['final'], defaultDnsRemoteTag);
      expect(section['strategy'], AppSettings.defaultDnsStrategy);
      expect(section.containsKey('rules'), isFalse);
    });

    test('tcp carries server like udp (also on port 53 by default)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('tcp', '9.9.9.9'),
      ]);

      final Map<String, Object?> tcp =
          (section['servers']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(tcp['type'], 'tcp');
      expect(tcp['tag'], defaultDnsRemoteTag);
      expect(tcp['server'], '9.9.9.9');
      expect(
        tcp.containsKey('server_port'),
        isFalse,
      ); // transport default 53 (dns/transport/tcp.go), not 853
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('tls carries server without a tls object (default port 853)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('tls', '8.8.4.4'),
      ]);

      final Map<String, Object?> tls =
          (section['servers']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(tls['type'], 'tls');
      expect(tls['tag'], defaultDnsRemoteTag);
      expect(tls['server'], '8.8.4.4');
      expect(tls.containsKey('tls'), isFalse);
      expect(
        tls.containsKey('server_port'),
        isFalse,
      ); // transport default 853 (dns/transport/tls.go)
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('quic carries server without a tls object (default port 853)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('quic', '8.8.4.4'),
      ]);

      final Map<String, Object?> quic =
          (section['servers']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(quic['type'], 'quic');
      expect(quic['tag'], defaultDnsRemoteTag);
      expect(quic['server'], '8.8.4.4');
      expect(quic.containsKey('tls'), isFalse);
      expect(
        quic.containsKey('server_port'),
        isFalse,
      ); // transport default 853 (dns/transport/quic/quic.go)
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('local omits the server key (sing-box rejects it there)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
      ]);

      final Map<String, Object?> local =
          (section['servers']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(local['type'], 'local');
      expect(local['tag'], defaultDnsLocalTag);
      expect(local.containsKey('server'), isFalse);
      // All-local -> the local tag is the final default transport.
      expect(section['final'], defaultDnsLocalTag);
    });
  });

  group('buildDnsSection - tags and final selection', () {
    test('the FIRST non-local server becomes final (remote default)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
        _dns('tls', 'dns.google'),
        _dns('udp', '8.8.8.8'),
      ]);

      expect(section['final'], defaultDnsRemoteTag);
      final List<Map<String, Object?>> servers = _serverMaps(section);
      // local first (tagged), tls next (dns-remote), udp last (dns-remote-2).
      expect(servers[0]['tag'], defaultDnsLocalTag);
      expect(servers[1]['tag'], defaultDnsRemoteTag);
      expect(servers[1]['server'], 'dns.google');
      expect(servers[2]['tag'], '$defaultDnsRemoteTag-2');
      expect(servers[2]['server'], '8.8.8.8');
    });

    test('every server gets a unique stable tag', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
        _dns('udp', '8.8.8.8'),
        _dns('local'),
        _dns('tcp', '9.9.9.9'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      final Set<Object?> tags = <Object?>{
        for (final Map<String, Object?> server in servers) server['tag'],
      };
      expect(tags, hasLength(4));
      expect(servers[0]['tag'], defaultDnsLocalTag);
      expect(servers[2]['tag'], '$defaultDnsLocalTag-2');
      expect(servers[3]['tag'], '$defaultDnsRemoteTag-2');
    });

    test('all-local entries fall back to the first local tag as final', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
        _dns('local'),
      ]);

      expect(section['final'], defaultDnsLocalTag);
      expect(_serverMaps(section), hasLength(2));
      // No remote server in the section at all.
      expect(
        _serverMaps(section)
            .any((Map<String, Object?> server) => server.containsKey('server')),
        isFalse,
      );
    });

    test('an empty list degenerates to a single runnable local server', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[]);

      expect(_serverMaps(section), <Map<String, Object?>>[
        <String, Object?>{'type': 'local', 'tag': defaultDnsLocalTag},
      ]);
      expect(section['final'], defaultDnsLocalTag);
    });
  });

  group('buildDnsSection - domain_resolver for domain-addressed remotes', () {
    // sing-box 1.12+ hard-errors "missing domain resolver for domain server
    // address" when a remote dns server's address is a hostname without
    // `domain_resolver`, so buildDnsSection emits the field on every
    // domain-addressed remote (see the buildDnsSection doc comment).
    // Policy (upstream-canonical, sing-box-extended migration notes): a
    // plain IP udp bootstrap server is preferred - a local-first resolver
    // makes resolving the DoT/DoH hostname loop back into the Android tun
    // ("dns: lookup failed ... device or resource busy") - so local is
    // only a fallback and the implicit bootstrap is udp, never local.
    test('a hostname remote with locals but no IP remote falls back to '
        'local-dns', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
        _dns('tls', 'dns.google'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      expect(servers, hasLength(2));
      // The local server itself carries no resolver field.
      expect(servers[0], <String, Object?>{
        'type': 'local',
        'tag': defaultDnsLocalTag,
      });
      expect(servers[1], <String, Object?>{
        'type': 'tls',
        'tag': defaultDnsRemoteTag,
        'server': 'dns.google',
        'domain_resolver': defaultDnsLocalTag,
      });
      // `final` is unchanged: the first remote still wins.
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('a default-ish list with a local AND an IP udp remote: the udp '
        'remote wins as resolver', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('local'),
        _dns('udp', '8.8.8.8'),
        _dns('tls', 'dns.google'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      expect(servers, hasLength(3)); // No bootstrap was appended.
      // The IP-literal udp remote beats the local for the resolver role.
      expect(servers[2]['domain_resolver'], defaultDnsRemoteTag);
      expect(servers[1].containsKey('domain_resolver'), isFalse);
      expect(servers[0], <String, Object?>{
        'type': 'local',
        'tag': defaultDnsLocalTag,
      });
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('no local configured: domain remotes resolve through the first '
        'IP-literal remote', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('tls', 'dns.google'),
        _dns('quic', 'cloudflare-dns.com'),
        _dns('udp', '8.8.8.8'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      expect(servers, hasLength(3)); // No implicit bootstrap was appended.
      expect(servers[0]['domain_resolver'], '$defaultDnsRemoteTag-3');
      expect(servers[1]['domain_resolver'], '$defaultDnsRemoteTag-3');
      // The IP-literal remote itself gets no resolver field.
      expect(servers[2].containsKey('domain_resolver'), isFalse);
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('only domain remotes: an implicit udp dns-bootstrap server is '
        'appended and used as the resolver', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('tls', 'dns.google'),
        _dns('tcp', 'dns.quad9.net'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      expect(servers, hasLength(3));
      expect(servers[0], <String, Object?>{
        'type': 'tls',
        'tag': defaultDnsRemoteTag,
        'server': 'dns.google',
        'domain_resolver': 'dns-bootstrap',
      });
      expect(servers[1], <String, Object?>{
        'type': 'tcp',
        'tag': '$defaultDnsRemoteTag-2',
        'server': 'dns.quad9.net',
        'domain_resolver': 'dns-bootstrap',
      });
      // The appended entry is a plain udp bootstrap server, NOT local.
      expect(servers[2], <String, Object?>{
        'type': 'udp',
        'tag': 'dns-bootstrap',
        'server': '8.8.8.8',
      });
      // The appended implicit bootstrap does NOT win `final`: the first
      // remote tag keeps precedence (it only bootstraps the domains).
      expect(section['final'], defaultDnsRemoteTag);
    });

    test('IP-only remotes (incl. an IPv6 literal): no domain_resolver and '
        'no appended bootstrap', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('udp', '8.8.8.8'),
        _dns('tls', '2606:4700:4700::1111'),
      ]);

      final List<Map<String, Object?>> servers = _serverMaps(section);
      expect(servers, hasLength(2));
      for (final Map<String, Object?> server in servers) {
        expect(server.containsKey('domain_resolver'), isFalse);
        expect(server['type'], isNot('local'));
      }
      expect(section['final'], defaultDnsRemoteTag);
    });
  });

  group('buildDnsSection - strategy key', () {
    test('a named strategy value is emitted', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('udp', '8.8.8.8'),
      ], strategy: 'prefer_ipv6');
      expect(section['strategy'], 'prefer_ipv6');
    });

    test('the empty strategy omits the key (sing-box default applies)', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('udp', '8.8.8.8'),
      ], strategy: '');
      expect(section.containsKey('strategy'), isFalse);
    });

    test('the strategy defaults to ipv4_only', () {
      final Map<String, Object?> section = buildDnsSection(<DnsServer>[
        _dns('udp', '8.8.8.8'),
      ]);
      expect(section['strategy'], 'ipv4_only');
    });
  });

  group('buildDefaultDnsSection', () {
    test('is built from the AppSettings defaults', () {
      expect(
        buildDefaultDnsSection(),
        buildDnsSection(
          AppSettings.defaultDnsServers,
          strategy: AppSettings.defaultDnsStrategy,
        ),
      );
    });

    test('keeps the documented default shape', () {
      final Map<String, Object?> section = buildDefaultDnsSection();
      final List<Object?> servers = section['servers']! as List<Object?>;
      expect(servers, hasLength(2));
      final Map<String, Object?> local = Map<String, Object?>.from(
        servers.first! as Map,
      );
      expect(local['type'], 'local');
      expect(local.containsKey('server'), isFalse);
      final Map<String, Object?> remote = Map<String, Object?>.from(
        servers.last! as Map,
      );
      expect(remote['type'], 'udp');
      expect(remote['tag'], defaultDnsRemoteTag);
      expect(remote['server'], '8.8.8.8');
      expect(remote.containsKey('server_port'), isFalse);
      expect(section['final'], defaultDnsRemoteTag);
      expect(section['strategy'], 'ipv4_only');
      expect(section.containsKey('rules'), isFalse);
    });
  });

  group('DnsServer', () {
    test('unknown loaded types normalize to udp', () {
      final DnsServer dns = DnsServer.fromJson(<String, Object?>{
        'type': 'dnscrypt',
        'server': '9.9.9.9',
      });
      expect(dns.type, 'udp');
      expect(dns.server, '9.9.9.9');
    });

    test('a missing server becomes empty and toJson is minimal', () {
      final DnsServer dns = DnsServer.fromJson(<String, Object?>{
        'type': 'local',
      });
      expect(dns.server, '');
      expect(dns.toJson(), <String, Object?>{'type': 'local', 'server': ''});
    });

    test('copyWith replaces only the given fields', () {
      const DnsServer dns = DnsServer(type: 'tls', server: 'dns.google');
      expect(
        dns.copyWith(server: '8.8.4.4'),
        const DnsServer(type: 'tls', server: '8.8.4.4'),
      );
      expect(
        dns.copyWith(type: 'quic'),
        const DnsServer(type: 'quic', server: 'dns.google'),
      );
    });

    test('value equality holds across parsed instances', () {
      expect(
        DnsServer.fromJson(
          const DnsServer(type: 'tls', server: 'dns.google').toJson(),
        ),
        const DnsServer(type: 'tls', server: 'dns.google'),
      );
      expect(
        DnsServer.fromJson(<String, Object?>{
          'type': 'udp',
          'server': '1.1.1.1',
        }).hashCode,
        const DnsServer(type: 'udp', server: '1.1.1.1').hashCode,
      );
    });
  });

  group('AppSettings dnsServers/dnsStrategy', () {
    test('defaults are [local, udp 8.8.8.8] and ipv4_only', () {
      const AppSettings settings = AppSettings();
      expect(settings.dnsServers, AppSettings.defaultDnsServers);
      expect(settings.dnsServers, hasLength(2));
      expect(settings.dnsServers[0], const DnsServer(type: 'local'));
      expect(
        settings.dnsServers[1],
        const DnsServer(type: 'udp', server: '8.8.8.8'),
      );
      expect(settings.dnsStrategy, 'ipv4_only');
    });

    test('missing storage keys fall back to the defaults', () {
      final AppSettings settings = AppSettings.fromJson(<String, Object?>{
        'clashApiUrl': 'http://127.0.0.1:9090',
      });
      expect(settings.dnsServers, AppSettings.defaultDnsServers);
      expect(settings.dnsStrategy, 'ipv4_only');
    });

    test('round-trips custom servers and strategy', () {
      const AppSettings original = AppSettings(
        dnsServers: <DnsServer>[
          DnsServer(type: 'local'),
          DnsServer(type: 'tls', server: 'dns.google'),
          DnsServer(type: 'udp', server: '9.9.9.9'),
        ],
        dnsStrategy: 'prefer_ipv6',
      );
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(restored.dnsServers, original.dnsServers);
      expect(restored.dnsStrategy, 'prefer_ipv6');
    });

    test('unknown types normalize to udp, keeping the address', () {
      final AppSettings settings = AppSettings.fromJson(<String, Object?>{
        'dnsServers': <Object?>[
          <String, Object?>{'type': 'sdns', 'server': '1.1.1.1'},
        ],
      });
      expect(settings.dnsServers, <DnsServer>[
        const DnsServer(type: 'udp', server: '1.1.1.1'),
      ]);
    });

    test(
      'a remote entry without an address is dropped; only-local survives',
      () {
        final AppSettings dropped = AppSettings.fromJson(<String, Object?>{
          'dnsServers': <Object?>[
            <String, Object?>{'type': 'udp'}, // empty server: invalid
            <String, Object?>{'type': 'local'},
          ],
        });
        expect(dropped.dnsServers, <DnsServer>[const DnsServer(type: 'local')]);

        // Non-Map entries are skipped; a fully invalid list falls back.
        final AppSettings fallback = AppSettings.fromJson(<String, Object?>{
          'dnsServers': <Object?>[
            <String, Object?>{'type': 'tcp'},
            'garbage',
            null,
          ],
        });
        expect(fallback.dnsServers, AppSettings.defaultDnsServers);
      },
    );

    test('an empty dnsServers list falls back to the defaults', () {
      final AppSettings settings = AppSettings.fromJson(<String, Object?>{
        'dnsServers': <Object?>[],
      });
      expect(settings.dnsServers, AppSettings.defaultDnsServers);
    });

    test('dnsStrategy accepts the empty value but rejects unknown ones', () {
      expect(
        AppSettings.fromJson(<String, Object?>{'dnsStrategy': ''}).dnsStrategy,
        '',
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'dnsStrategy': 'bogus'})
            .dnsStrategy,
        'ipv4_only',
      );
    });

    test('toJson contains both dns keys alongside the existing ones', () {
      final Map<String, Object?> json = const AppSettings().toJson();
      expect(json.containsKey('dnsServers'), isTrue);
      expect(json.containsKey('dnsStrategy'), isTrue);
      // The pre-dns keys survive unchanged.
      expect(json['clashApiUrl'], AppSettings.defaultClashApiUrl);
      expect(json['logLevel'], AppSettings.defaultLogLevel);
    });

    test('copyWith of unrelated fields leaves dns settings untouched '
        '(and the legacy defaults are still complete)', () {
      const AppSettings settings = AppSettings();
      final AppSettings updated = settings.copyWith(clashSecret: 's');
      expect(updated.dnsServers, settings.dnsServers);
      expect(updated.dnsStrategy, settings.dnsStrategy);
      // Existing AppSettings surface unchanged: the inbound default.
      expect(AppSettings.defaultLocalInbounds, settings.localInbounds);
    });
  });

  group('ensureAndroidVpnConfig - settings-driven dns', () {
    test('injects the settings-driven section when the config has none', () {
      const List<DnsServer> servers = <DnsServer>[
        DnsServer(type: 'local'),
        DnsServer(type: 'tls', server: 'dns.google'),
      ];

      final String result = ensureAndroidVpnConfig(
        '{"log":{"level":"info"},'
        '"outbounds":[{"type":"direct","tag":"direct"}]}',
        dnsServers: servers,
        dnsStrategy: 'prefer_ipv4',
      );

      final Map<String, Object?> decoded = _decode(result);
      expect(decoded['dns'], buildDnsSection(servers, strategy: 'prefer_ipv4'));
      final List<Map<String, Object?>> injected = _serversOf(result);
      expect(injected[1]['type'], 'tls');
      expect(injected[1]['server'], 'dns.google');
      final Map<String, Object?> dns =
          _decode(result)['dns']! as Map<String, Object?>;
      expect(dns['strategy'], 'prefer_ipv4');
      // Tun/route guarantees still apply alongside the dns settings.
      expect(decoded['inbounds'], isNotNull);
      expect(
        (decoded['route']! as Map<Object?, Object?>)['auto_detect_interface'],
        isTrue,
      );
    });

    test(
      'an empty strategy omits the strategy key on the injected section',
      () {
        final String result = ensureAndroidVpnConfig(
          '{}',
          dnsServers: const <DnsServer>[
            DnsServer(type: 'udp', server: '8.8.8.8'),
          ],
          dnsStrategy: '',
        );
        final Map<String, Object?> dns =
            _decode(result)['dns']! as Map<String, Object?>;
        expect(dns.containsKey('strategy'), isFalse);
        expect(dns['final'], defaultDnsRemoteTag);
      },
    );

    test('an existing dns section is replaced by the settings-driven one', () {
      const String raw =
          '{"inbounds":[{"type":"tun","tag":"tun-in",'
          '"address":["10.0.0.1/24"],"auto_route":true,'
          '"strict_route":false,"stack":"mixed"}],'
          '"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"auto_detect_interface":true},'
          '"dns":{"servers":[{"type":"tls","tag":"custom",'
          '"server":"9.9.9.9","server_port":853}],'
          '"final":"custom","strategy":"prefer_ipv6"}}';
      const List<DnsServer> servers = <DnsServer>[
        DnsServer(type: 'udp', server: '8.8.8.8'),
      ];

      // Tun, route and dns are all satisfied, yet the settings-driven
      // section REPLACES the profile-carried one in full (the user's
      // DNS settings always win; wholesale replacement also avoids
      // dangling server-tag references from profile dns.rules).
      final Map<String, Object?> decoded = _decode(
        ensureAndroidVpnConfig(
          raw,
          dnsServers: servers,
          dnsStrategy: 'ipv4_only',
        ),
      );
      expect(decoded['dns'], buildDnsSection(servers, strategy: 'ipv4_only'));
    });

    test('non-JSON and non-object input stays verbatim (settings ignored)', () {
      expect(
        ensureAndroidVpnConfig(
          'not json at all',
          dnsServers: AppSettings.defaultDnsServers,
          dnsStrategy: 'ipv4_only',
        ),
        'not json at all',
      );
      expect(
        ensureAndroidVpnConfig(
          '[]',
          dnsServers: AppSettings.defaultDnsServers,
          dnsStrategy: 'ipv4_only',
        ),
        '[]',
      );
    });
  });

  group('ensureDnsSection - desktop write path', () {
    test('injects the settings-driven section when the config has none', () {
      const List<DnsServer> servers = <DnsServer>[
        DnsServer(type: 'local'),
        DnsServer(type: 'quic', server: '8.8.8.8'),
      ];

      // The desktop write pipeline is: merge clash API -> normalize
      // inbounds -> ensureDnsSection. Compose all three so the injected
      // section is proved beside the desktop-only steps.
      final String config = ensureDnsSection(
        normalizeInbounds(
          mergeClashApiIntoConfig(
            '{"log":{"level":"info"},'
            '"outbounds":[{"type":"direct","tag":"direct"}],'
            '"route":{"final":"direct"}}',
          ),
          inbounds: AppSettings.defaultLocalInbounds,
        ),
        dnsServers: servers,
        dnsStrategy: 'prefer_ipv4',
      );

      final Map<String, Object?> decoded = _decode(config);
      expect(decoded['dns'], buildDnsSection(servers, strategy: 'prefer_ipv4'));
      final List<Map<String, Object?>> injected = _serversOf(config);
      expect(injected[1]['type'], 'quic');
      expect(injected[1]['server'], '8.8.8.8');
      expect(
        (decoded['experimental']! as Map<Object?, Object?>)['clash_api'],
        isNotNull,
      );
      expect(decoded['inbounds'], isNotNull);
    });

    test('an existing dns section is replaced by the settings-driven one', () {
      const String raw =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"dns":{"servers":[{"type":"local"}],"final":"missing-tag"}}';
      const List<DnsServer> servers = <DnsServer>[
        DnsServer(type: 'udp', server: '1.1.1.1'),
      ];

      // The settings-driven section wins even over a profile-carried one:
      // the whole section (servers, rules, strategy) is swapped out, which
      // also avoids dangling server-tag references from profile dns.rules.
      final Map<String, Object?> decoded = _decode(
        ensureDnsSection(raw, dnsServers: servers, dnsStrategy: 'ipv4_only'),
      );
      expect(decoded['dns'], buildDnsSection(servers, strategy: 'ipv4_only'));
    });

    test('a non-object dns value is replaced by the settings-driven one', () {
      final Map<String, Object?> decoded = _decode(
        ensureDnsSection(
          '{"dns":"broken","outbounds":[]}',
          dnsServers: AppSettings.defaultDnsServers,
          dnsStrategy: 'ipv4_only',
        ),
      );
      expect(
        decoded['dns'],
        buildDnsSection(AppSettings.defaultDnsServers, strategy: 'ipv4_only'),
      );
    });

    test('non-JSON input stays verbatim', () {
      expect(
        ensureDnsSection(
          '{broken',
          dnsServers: AppSettings.defaultDnsServers,
          dnsStrategy: 'ipv4_only',
        ),
        '{broken',
      );
    });
  });

  group('ensureDnsHijack', () {
    test('dnsHijack: false returns the config verbatim', () {
      const String raw =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"rules":[{"domain_suffix":["example.com"]}]}}';

      expect(ensureDnsHijack(raw, dnsHijack: false), raw);
    });

    test('on: creates route and rules when both are missing', () {
      const String raw = '{"outbounds":[{"type":"direct","tag":"direct"}]}';

      final String result = ensureDnsHijack(raw, dnsHijack: true);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['rules'], <Object?>[
        <String, Object?>{'protocol': 'dns', 'action': 'hijack-dns'},
      ]);
      // Everything else survives untouched.
      expect(_decode(result)['outbounds'], isNotNull);
    });

    test('on: creates the rules list when route exists without rules', () {
      const String raw = '{"route":{"final":"direct"}}';

      final String result = ensureDnsHijack(raw, dnsHijack: true);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'direct');
      expect(route['rules'], <Object?>[
        <String, Object?>{'protocol': 'dns', 'action': 'hijack-dns'},
      ]);
    });

    test('on: prepends the hijack rule above the existing rules', () {
      const String raw =
          '{"route":{"rules":[{"inbound":"mixed-in","outbound":"direct"}],'
          '"final":"direct"}}';

      final String result = ensureDnsHijack(raw, dnsHijack: true);

      expect((_decode(result)['route']! as Map)['rules'], <Object?>[
        <String, Object?>{'protocol': 'dns', 'action': 'hijack-dns'},
        <String, Object?>{'inbound': 'mixed-in', 'outbound': 'direct'},
      ]);
    });

    test('idempotent: the identical hijack rule already exists', () {
      const String raw =
          '{"route":{"rules":[{"protocol":"dns","action":"hijack-dns"},'
          '{"inbound":"mixed-in","outbound":"direct"}]}}';

      expect(ensureDnsHijack(raw, dnsHijack: true), raw);
    });

    test('non-object route / non-list route.rules / non-JSON: verbatim', () {
      const String nonObjectRoute = '{"route":"unexpected"}';
      expect(ensureDnsHijack(nonObjectRoute, dnsHijack: true), nonObjectRoute);

      const String nonListRules = '{"route":{"rules":"unexpected"}}';
      expect(ensureDnsHijack(nonListRules, dnsHijack: true), nonListRules);

      expect(
        ensureDnsHijack('not json at all', dnsHijack: true),
        'not json at all',
      );
      expect(ensureDnsHijack('[]', dnsHijack: true), '[]');
      expect(ensureDnsHijack('3', dnsHijack: true), '3');
    });
  });

  group('ensureSniffRule', () {
    test('sniff: false returns the config verbatim', () {
      const String raw =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"rules":[{"domain_suffix":["example.com"]}]}}';

      expect(ensureSniffRule(raw, sniff: false), raw);
    });

    test('on: creates route and rules when both are missing', () {
      const String raw = '{"outbounds":[{"type":"direct","tag":"direct"}]}';

      final String result = ensureSniffRule(raw, sniff: true);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['rules'], <Object?>[
        <String, Object?>{'action': 'sniff'},
      ]);
      // Everything else survives untouched.
      expect(_decode(result)['outbounds'], isNotNull);
    });

    test('on: creates the rules list when route exists without rules', () {
      const String raw = '{"route":{"final":"direct"}}';

      final String result = ensureSniffRule(raw, sniff: true);

      final Map<String, Object?> route =
          _decode(result)['route']! as Map<String, Object?>;
      expect(route['final'], 'direct');
      expect(route['rules'], <Object?>[
        <String, Object?>{'action': 'sniff'},
      ]);
    });

    test('on: prepends the sniff rule above the existing rules', () {
      const String raw =
          '{"route":{"rules":[{"inbound":"mixed-in","outbound":"direct"}],'
          '"final":"direct"}}';

      final String result = ensureSniffRule(raw, sniff: true);

      expect((_decode(result)['route']! as Map)['rules'], <Object?>[
        <String, Object?>{'action': 'sniff'},
        <String, Object?>{'inbound': 'mixed-in', 'outbound': 'direct'},
      ]);
    });

    test('idempotent: the identical sniff rule already exists', () {
      const String raw =
          '{"route":{"rules":[{"action":"sniff"},'
          '{"inbound":"mixed-in","outbound":"direct"}]}}';

      expect(ensureSniffRule(raw, sniff: true), raw);
    });

    test('non-object route / non-list route.rules / non-JSON: verbatim', () {
      const String nonObjectRoute = '{"route":"unexpected"}';
      expect(ensureSniffRule(nonObjectRoute, sniff: true), nonObjectRoute);

      const String nonListRules = '{"route":{"rules":"unexpected"}}';
      expect(ensureSniffRule(nonListRules, sniff: true), nonListRules);

      expect(
        ensureSniffRule('not json at all', sniff: true),
        'not json at all',
      );
      expect(ensureSniffRule('[]', sniff: true), '[]');
      expect(ensureSniffRule('3', sniff: true), '3');
    });
  });

  group('AppSettings sniffEnabled/dnsHijack', () {
    test('defaults are sniffEnabled on, dnsHijack off', () {
      const AppSettings settings = AppSettings();
      expect(settings.sniffEnabled, isTrue);
      expect(settings.dnsHijack, isFalse);
    });

    test('missing storage keys fall back to the defaults', () {
      final AppSettings settings = AppSettings.fromJson(<String, Object?>{
        'clashApiUrl': 'http://127.0.0.1:9090',
      });
      expect(settings.sniffEnabled, isTrue);
      expect(settings.dnsHijack, isFalse);
    });

    test('non-bool and missing values normalize to the defaults', () {
      expect(
        AppSettings.fromJson(<String, Object?>{'sniffEnabled': 'yes'})
            .sniffEnabled,
        isTrue,
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'sniffEnabled': 1}).sniffEnabled,
        isTrue,
      );
      // Missing key (older settings blobs).
      expect(AppSettings.fromJson(<String, Object?>{}).sniffEnabled, isTrue);
      expect(
        AppSettings.fromJson(<String, Object?>{'dnsHijack': 0}).dnsHijack,
        isFalse,
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'dnsHijack': 'no'}).dnsHijack,
        isFalse,
      );
    });

    test('round-trips custom flags through toJson/fromJson', () {
      const AppSettings original = AppSettings(
        sniffEnabled: false,
        dnsHijack: true,
      );
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(restored.sniffEnabled, isFalse);
      expect(restored.dnsHijack, isTrue);

      const AppSettings other = AppSettings(
        sniffEnabled: true,
        dnsHijack: true,
      );
      final AppSettings otherRestored = AppSettings.fromJson(other.toJson());
      expect(otherRestored.sniffEnabled, isTrue);
      expect(otherRestored.dnsHijack, isTrue);
    });

    test('toJson contains both flags alongside the existing keys', () {
      final Map<String, Object?> json = const AppSettings(
        sniffEnabled: false,
        dnsHijack: true,
      ).toJson();
      expect(json['sniffEnabled'], isFalse);
      expect(json['dnsHijack'], isTrue);
      // The pre-existing keys survive unchanged.
      expect(json['clashApiUrl'], AppSettings.defaultClashApiUrl);
      expect(json.containsKey('dnsServers'), isTrue);
      expect(json.containsKey('dnsStrategy'), isTrue);
    });

    test('copyWith of the flags touches only the flags', () {
      const AppSettings settings = AppSettings();
      final AppSettings updated = settings.copyWith(
        sniffEnabled: false,
        dnsHijack: true,
      );
      expect(updated.sniffEnabled, isFalse);
      expect(updated.dnsHijack, isTrue);
      expect(updated.dnsServers, settings.dnsServers);
      expect(updated.dnsStrategy, settings.dnsStrategy);
      // Unrelated copyWith leaves the flags untouched.
      final AppSettings other = settings.copyWith(clashSecret: 's');
      expect(other.sniffEnabled, isTrue);
      expect(other.dnsHijack, isFalse);
    });
  });
}

/// The parsed `dns.servers` list of [section] (already a section map) as
/// plain maps.
List<Map<String, Object?>> _serverMaps(Map<String, Object?> section) {
  final List<Object?> servers = section['servers']! as List<Object?>;
  return <Map<String, Object?>>[
    for (final Object? entry in servers)
      Map<String, Object?>.from(entry! as Map),
  ];
}
