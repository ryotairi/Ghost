// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for normalizeInbounds: verifies that every enabled local
// inbound (mixed/http/socks) is applied at config-write time
// simultaneously on its own port, that disabled types leave existing
// entries alone, that tags stay unique, and that AppSettings round-trips
// and migrates the localInbounds list (including the pre-list scalar keys
// of older app versions).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/config_merge.dart';

/// Decodes [json0] so tests can assert on the merged structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// The parsed `inbounds` list of [json0] as plain maps.
List<Map<String, Object?>> _inboundsOf(String json0) {
  final List<Object?> raw = _decode(json0)['inbounds']! as List<Object?>;
  return <Map<String, Object?>>[
    for (final Object? entry in raw) Map<String, Object?>.from(entry! as Map),
  ];
}

/// A [LocalInbound] with sensible test defaults.
LocalInbound _inbound(
  String type, {
  bool enabled = true,
  String listen = '127.0.0.1',
  required int port,
  String username = '',
  String password = '',
}) {
  return LocalInbound(
    type: type,
    enabled: enabled,
    listen: listen,
    port: port,
    username: username,
    password: password,
  );
}

void main() {
  group('normalizeInbounds - all types enabled simultaneously', () {
    test('mixed+http+socks on different ports -> three entries', () {
      const String raw =
          '{"log":{"level":"info"},'
          '"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"final":"direct"}}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080, username: 'alice', password: 'pw-a'),
          _inbound('http', port: 2081),
          _inbound('socks', port: 2082, username: 'bob', password: 'pw-b'),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(3));
      // Inserted in enabled-list order at the start of `inbounds`.
      expect(inbounds[0]['type'], 'mixed');
      expect(inbounds[0]['tag'], 'mixed-in');
      expect(inbounds[0]['listen'], '127.0.0.1');
      expect(inbounds[0]['listen_port'], 2080);
      final List<Object?> mixedUsers = inbounds[0]['users']! as List<Object?>;
      expect(mixedUsers, hasLength(1));
      expect(
        Map<String, Object?>.from(mixedUsers.first! as Map),
        <String, Object?>{'username': 'alice', 'password': 'pw-a'},
      );

      expect(inbounds[1]['type'], 'http');
      expect(inbounds[1]['tag'], 'http-in');
      expect(inbounds[1]['listen_port'], 2081);
      expect(inbounds[1].containsKey('users'), isFalse);

      expect(inbounds[2]['type'], 'socks');
      expect(inbounds[2]['tag'], 'socks-in');
      expect(inbounds[2]['listen_port'], 2082);
      final List<Object?> socksUsers = inbounds[2]['users']! as List<Object?>;
      expect(
        Map<String, Object?>.from(socksUsers.first! as Map),
        <String, Object?>{'username': 'bob', 'password': 'pw-b'},
      );

      // Rest of the config survives.
      expect(_decode(result)['outbounds'], isNotNull);
      expect(_decode(result)['route'], isNotNull);
    });

    test('existing mixed entry is adjusted in place, not duplicated', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen":"127.0.0.1","listen_port":2080,"sniff":true,'
          '"users":[{"username":"stale","password":"stale"}]}],'
          '"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 3000, listen: '0.0.0.0'),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(1));
      final Map<String, Object?> entry = inbounds.single;
      expect(entry['type'], 'mixed');
      expect(entry['tag'], 'mixed-in'); // Tag (and other fields) preserved.
      expect(entry['listen'], '0.0.0.0');
      expect(entry['listen_port'], 3000);
      // Only listen/listen_port/users are written: the profile-carried
      // `sniff: true` survives verbatim (no app-managed sniff key is
      // written - the legacy inbound `sniff` field was removed in
      // sing-box 1.13).
      expect(entry['sniff'], isTrue);
      // Empty username removes users from the adjusted entry.
      expect(entry.containsKey('users'), isFalse);
    });

    test('existing non-standard entry of the type still gets adjusted', () {
      const String raw =
          '{"inbounds":[{"type":"socks","tag":"weird-socks"}],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('socks', port: 2082, username: 'bob', password: 'pw'),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(1));
      final Map<String, Object?> entry = inbounds.single;
      expect(entry['tag'], 'weird-socks');
      expect(entry['listen'], '127.0.0.1');
      expect(entry['listen_port'], 2082);
      final List<Object?> users = entry['users']! as List<Object?>;
      expect(Map<String, Object?>.from(users.first! as Map), <String, Object?>{
        'username': 'bob',
        'password': 'pw',
      });
    });
  });

  group('normalizeInbounds - disabled types', () {
    test('disabled type with no existing entry adds nothing', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen":"1.2.3.4","listen_port":1234}],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080),
          _inbound('socks', enabled: false, port: 2082),
        ],
      );

      // Socks is disabled and no socks entry exists: nothing is added.
      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(1));
      expect(inbounds.single['type'], 'mixed');
      expect(inbounds.single['listen_port'], 2080);
      expect(
        inbounds.where((Map<String, Object?> e) => e['type'] == 'socks'),
        isEmpty,
      );
    });

    test('disabled type with an existing entry leaves it untouched', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen":"1.2.3.4","listen_port":1234},'
          '{"type":"socks","tag":"socks-in","listen":"10.0.0.1",'
          '"listen_port":1080,"users":[{"username":"old","password":"old"}]}],'
          '"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080),
          _inbound('socks', enabled: false, port: 2082),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      expect(inbounds[0]['type'], 'mixed');
      expect(inbounds[0]['listen_port'], 2080); // Enabled type adjusted.
      // Disabled type: not adjusted, not removed.
      expect(inbounds[1]['type'], 'socks');
      expect(inbounds[1]['tag'], 'socks-in');
      expect(inbounds[1]['listen'], '10.0.0.1');
      expect(inbounds[1]['listen_port'], 1080);
      expect((inbounds[1]['users']! as List<Object?>).first, <String, Object?>{
        'username': 'old',
        'password': 'old',
      });
    });

    test('all disabled leaves the config untouched', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen":"127.0.0.1","listen_port":2080}],'
          '"outbounds":[{"type":"direct","tag":"direct"}]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', enabled: false, port: 2080),
          _inbound('http', enabled: false, port: 2081),
          _inbound('socks', enabled: false, port: 2082),
        ],
      );

      expect(result, raw);
      expect(_decode(result), _decode(raw));
    });

    test('empty inbound settings list leaves the config untouched', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen_port":2080}],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: const <LocalInbound>[],
      );

      expect(result, raw);
    });
  });

  group('normalizeInbounds - insertion', () {
    test('missing inbounds key inserts enabled list in order', () {
      const String raw =
          '{"log":{"level":"info"},'
          '"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"final":"direct"}}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080),
          _inbound('http', enabled: false, port: 2081),
          _inbound('socks', port: 2082),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      expect(inbounds[0]['type'], 'mixed');
      expect(inbounds[0]['tag'], 'mixed-in');
      expect(inbounds[0]['listen_port'], 2080);
      expect(inbounds[1]['type'], 'socks');
      expect(inbounds[1]['tag'], 'socks-in');
      expect(inbounds[1]['listen_port'], 2082);
      expect(_decode(result)['log'], isNotNull);
    });

    test('empty inbounds list gets entries inserted in enabled order', () {
      const String raw = '{"inbounds":[],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('http', port: 2081),
          _inbound('mixed', port: 2080, username: 'u', password: 'p'),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      expect(inbounds[0]['type'], 'http');
      expect(inbounds[0]['tag'], 'http-in');
      expect(inbounds[0]['listen_port'], 2081);
      expect(inbounds[0].containsKey('users'), isFalse);
      expect(inbounds[1]['type'], 'mixed');
      expect(inbounds[1]['tag'], 'mixed-in');
      final List<Object?> users = inbounds[1]['users']! as List<Object?>;
      expect(Map<String, Object?>.from(users.first! as Map), <String, Object?>{
        'username': 'u',
        'password': 'p',
      });
    });

    test('non-list inbounds value is replaced with fresh entries', () {
      const String raw = '{"inbounds":"not-a-list","outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(1));
      expect(inbounds.single['type'], 'mixed');
      expect(inbounds.single['tag'], 'mixed-in');
      expect(inbounds.single['listen_port'], 2080);
    });
  });

  group('normalizeInbounds - tag conflicts', () {
    test('inserted tags avoid tags taken by other inbounds', () {
      const String raw =
          '{"inbounds":[{"type":"tun","tag":"mixed-in"},'
          '{"type":"tun","tag":"http-in"}],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080),
          _inbound('http', port: 2081),
          _inbound('socks', port: 2082),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(5));
      // Fresh entries inserted at the start, in enabled-list order, with
      // unique tags; the tun entries keep their conflicting tags.
      expect(inbounds[0]['type'], 'mixed');
      expect(inbounds[0]['tag'], 'mixed-in-2');
      expect(inbounds[1]['type'], 'http');
      expect(inbounds[1]['tag'], 'http-in-2');
      expect(inbounds[2]['type'], 'socks');
      expect(inbounds[2]['tag'], 'socks-in');
      expect(inbounds[3]['type'], 'tun');
      expect(inbounds[3]['tag'], 'mixed-in');
      expect(inbounds[4]['type'], 'tun');
      expect(inbounds[4]['tag'], 'http-in');

      // Every tag in the resulting config is unique.
      final Set<String> tags = <String>{
        for (final Map<String, Object?> entry in inbounds)
          entry['tag']! as String,
      };
      expect(tags, hasLength(inbounds.length));
    });

    test('adjusted entries keep their tag and inserts sidestep it', () {
      const String raw =
          '{"inbounds":[{"type":"socks","tag":"mixed-in",'
          '"listen":"10.0.0.1","listen_port":1080}],"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[
          _inbound('mixed', port: 2080),
          _inbound('socks', port: 2082),
        ],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      // Mixed is inserted but its natural tag is taken by the socks entry.
      expect(inbounds[0]['type'], 'mixed');
      expect(inbounds[0]['tag'], 'mixed-in-2');
      expect(inbounds[0]['listen_port'], 2080);
      // Socks was adjusted in place, keeping its tag.
      expect(inbounds[1]['type'], 'socks');
      expect(inbounds[1]['tag'], 'mixed-in');
      expect(inbounds[1]['listen_port'], 2082);
    });
  });

  group('normalizeInbounds - first matching entry only', () {
    test('duplicate type entries: first adjusted, second untouched', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"first-mixed",'
          '"listen":"1.2.3.4","listen_port":1},'
          '{"type":"mixed","tag":"second-mixed","listen_port":2}],'
          '"outbounds":[]}';

      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
      );

      final List<Map<String, Object?>> inbounds = _inboundsOf(result);
      expect(inbounds, hasLength(2));
      expect(inbounds[0]['tag'], 'first-mixed');
      expect(inbounds[0]['listen'], '127.0.0.1');
      expect(inbounds[0]['listen_port'], 2080);
      expect(inbounds[1]['tag'], 'second-mixed');
      expect(inbounds[1]['listen_port'], 2);
    });
  });

  group('normalizeInbounds - verbatim passthrough', () {
    test('non-JSON input is returned unchanged', () {
      const String raw = 'this is not json {';
      expect(
        normalizeInbounds(
          raw,
          inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
        ),
        raw,
      );
    });

    test('non-object JSON is returned unchanged', () {
      const String raw = '[1,2,3]';
      expect(
        normalizeInbounds(
          raw,
          inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
        ),
        raw,
      );
      const String rawNumber = '42';
      expect(
        normalizeInbounds(
          rawNumber,
          inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
        ),
        rawNumber,
      );
    });

    test('output is valid JSON with stable structure', () {
      const String raw =
          '{"inbounds":[{"type":"mixed","tag":"mixed-in",'
          '"listen":"127.0.0.1","listen_port":2080}],'
          '"outbounds":[{"type":"direct","tag":"direct"}]}';
      final String result = normalizeInbounds(
        raw,
        inbounds: <LocalInbound>[_inbound('mixed', port: 2080)],
      );
      // Re-encodes with indentation like mergeClashApiIntoConfig.
      expect(result, contains('\n'));
      // And parses back equal to the input structure (no app-managed sniff
      // key is written onto the adjusted entry - every non-listen/port/users
      // field, including a profile-carried `sniff`, is preserved).
      expect(_decode(result), <String, Object?>{
        'inbounds': <Object?>[
          <String, Object?>{
            'type': 'mixed',
            'tag': 'mixed-in',
            'listen': '127.0.0.1',
            'listen_port': 2080,
          },
        ],
        'outbounds': <Object?>[
          <String, Object?>{'type': 'direct', 'tag': 'direct'},
        ],
      });
    });
  });

  group('AppSettings local inbound list', () {
    test('defaults expose mixed/http enabled, socks disabled', () {
      const AppSettings settings = AppSettings();
      expect(settings.localInbounds, hasLength(3));
      expect(settings.localInbounds[0].type, 'mixed');
      expect(settings.localInbounds[0].enabled, true);
      expect(settings.localInbounds[0].listen, '127.0.0.1');
      expect(settings.localInbounds[0].port, 2080);
      expect(settings.localInbounds[0].username, '');
      expect(settings.localInbounds[0].password, '');
      expect(settings.localInbounds[1].type, 'http');
      expect(settings.localInbounds[1].enabled, true);
      expect(settings.localInbounds[1].port, 2081);
      expect(settings.localInbounds[2].type, 'socks');
      expect(settings.localInbounds[2].enabled, false);
      expect(settings.localInbounds[2].port, 2082);
    });

    test('toJson/fromJson round-trips the inbound list', () {
      const AppSettings settings = AppSettings(
        localInbounds: <LocalInbound>[
          LocalInbound(
            type: 'socks',
            enabled: true,
            listen: '0.0.0.0',
            port: 1080,
            username: 'alice',
            password: 's3cret',
          ),
        ],
      );

      final AppSettings restored = AppSettings.fromJson(settings.toJson());

      expect(restored.localInbounds, hasLength(1));
      final LocalInbound inbound = restored.localInbounds.single;
      expect(inbound.type, 'socks');
      expect(inbound.enabled, true);
      expect(inbound.listen, '0.0.0.0');
      expect(inbound.port, 1080);
      expect(inbound.username, 'alice');
      expect(inbound.password, 's3cret');
    });

    test('old scalar localInbound* keys fall back to the default list', () {
      final AppSettings restored = AppSettings.fromJson(<String, Object?>{
        'clashApiUrl': 'http://127.0.0.1:9090',
        'logLevel': 'info',
        'enableSystemProxy': false,
        'localInboundType': 'socks',
        'localInboundListen': '0.0.0.0',
        'localInboundPort': 1080,
        'localInboundUsername': 'alice',
        'localInboundPassword': 's3cret',
      });

      expect(restored.localInbounds, AppSettings.defaultLocalInbounds);
      expect(restored.clashApiUrl, 'http://127.0.0.1:9090');
    });

    test('missing localInbounds key falls back to the default list', () {
      final AppSettings restored = AppSettings.fromJson(<String, Object?>{
        'clashApiUrl': 'http://127.0.0.1:9090',
      });
      expect(restored.localInbounds, AppSettings.defaultLocalInbounds);

      final AppSettings empty = AppSettings.fromJson(<String, Object?>{
        'localInbounds': null,
      });
      expect(empty.localInbounds, AppSettings.defaultLocalInbounds);
    });

    test('unknown inbound type normalizes to mixed', () {
      final AppSettings restored = AppSettings.fromJson(<String, Object?>{
        'localInbounds': <Object?>[
          <String, Object?>{'type': 'tun', 'enabled': true, 'port': 40000},
          <String, Object?>{'type': 'http', 'enabled': false, 'port': 2081},
        ],
      });

      expect(restored.localInbounds, hasLength(2));
      expect(restored.localInbounds[0].type, 'mixed');
      expect(restored.localInbounds[0].port, 40000);
      expect(restored.localInbounds[1].type, 'http');
    });

    test('port out of range falls back to the default port per type', () {
      final AppSettings restored = AppSettings.fromJson(<String, Object?>{
        'localInbounds': <Object?>[
          <String, Object?>{'type': 'mixed', 'port': 99999},
          <String, Object?>{'type': 'http', 'port': 0},
          <String, Object?>{'type': 'socks', 'port': -1},
          <String, Object?>{'type': 'http'},
        ],
      });

      expect(restored.localInbounds.map((LocalInbound i) => i.port), <int>[
        2080,
        2081,
        2082,
      ]);
    });

    test('duplicate types are deduped keeping the first', () {
      final AppSettings restored = AppSettings.fromJson(<String, Object?>{
        'localInbounds': <Object?>[
          <String, Object?>{'type': 'mixed', 'port': 2000},
          <String, Object?>{'type': 'socks', 'port': 3000},
          <String, Object?>{'type': 'mixed', 'port': 4000},
        ],
      });

      expect(restored.localInbounds, hasLength(2));
      expect(restored.localInbounds[0].type, 'mixed');
      expect(restored.localInbounds[0].port, 2000);
      expect(restored.localInbounds[1].type, 'socks');
      expect(restored.localInbounds[1].port, 3000);
    });

    test('non-list or non-map values fall back to the default list', () {
      for (final Object? raw in <Object?>[
        <String>[],
        'nope',
        <String, Object?>{'type': 'mixed'},
      ]) {
        final AppSettings restored = AppSettings.fromJson(<String, Object?>{
          'localInbounds': raw,
        });
        expect(restored.localInbounds, AppSettings.defaultLocalInbounds);
      }
    });

    test('copyWith overrides only the given settings fields', () {
      const AppSettings base = AppSettings();

      final AppSettings updated = base.copyWith(
        localInbounds: <LocalInbound>[
          const LocalInbound(type: 'http', enabled: true, port: 8080),
        ],
      );

      expect(updated.localInbounds, hasLength(1));
      expect(updated.localInbounds.single.type, 'http');
      expect(updated.localInbounds.single.port, 8080);
      expect(updated.clashApiUrl, base.clashApiUrl);
      expect(updated.logLevel, base.logLevel);
      expect(updated.enableSystemProxy, base.enableSystemProxy);
    });
  });

  group('LocalInbound', () {
    test('defaults', () {
      const LocalInbound inbound = LocalInbound();
      expect(inbound.type, 'mixed');
      expect(inbound.enabled, true);
      expect(inbound.listen, '127.0.0.1');
      expect(inbound.port, 2080);
      expect(inbound.username, '');
      expect(inbound.password, '');
      expect(LocalInbound.defaultPortFor('mixed'), 2080);
      expect(LocalInbound.defaultPortFor('http'), 2081);
      expect(LocalInbound.defaultPortFor('socks'), 2082);
      expect(LocalInbound.types, <String>{'mixed', 'http', 'socks'});
      expect(LocalInbound.isValidPort(0), isFalse);
      expect(LocalInbound.isValidPort(1), isTrue);
      expect(LocalInbound.isValidPort(65535), isTrue);
      expect(LocalInbound.isValidPort(65536), isFalse);
    });

    test('toJson/fromJson round-trips fields', () {
      const LocalInbound inbound = LocalInbound(
        type: 'http',
        enabled: false,
        listen: '192.168.1.5',
        port: 8080,
        username: 'alice',
        password: 's3cret',
      );

      final LocalInbound restored = LocalInbound.fromJson(inbound.toJson());

      expect(restored.type, 'http');
      expect(restored.enabled, false);
      expect(restored.listen, '192.168.1.5');
      expect(restored.port, 8080);
      expect(restored.username, 'alice');
      expect(restored.password, 's3cret');
    });

    test('fromJson normalizes unknown type and bad port', () {
      final LocalInbound unknown = LocalInbound.fromJson(<String, Object?>{
        'type': 'tun',
        'port': 0,
      });
      expect(unknown.type, 'mixed');
      expect(unknown.port, 2080);

      final LocalInbound socks = LocalInbound.fromJson(<String, Object?>{
        'type': 'socks',
        'port': -1,
      });
      expect(socks.type, 'socks');
      expect(socks.port, 2082);

      final LocalInbound missing = LocalInbound.fromJson(<String, Object?>{
        'type': 'http',
      });
      expect(missing.port, 2081);
    });

    test('copyWith overrides only the given fields', () {
      const LocalInbound base = LocalInbound();

      final LocalInbound updated = base.copyWith(enabled: false, port: 8080);

      expect(updated.enabled, false);
      expect(updated.port, 8080);
      expect(updated.type, base.type);
      expect(updated.listen, base.listen);
      expect(updated.username, base.username);
      expect(updated.password, base.password);
    });
  });
}
