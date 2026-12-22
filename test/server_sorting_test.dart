// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the view-only per-subscription server ordering helper
// (lib/backend/server_sorting.dart).
//
// Coverage: [ServerSortMode.origin] preserves provider order; name ordering is
// case-insensitive, trims the display tag, ignores `?serverDescription=`
// payloads and breaks ties by original provider position; ping ordering puts
// successful numeric measurements first (ascending, original position as the
// tie-breaker) with failed/untested servers after them in provider order; an
// empty/all-failed/non-numeric delay map preserves the full provider order;
// and no mode ever mutates the input list (the picker's source is the shared
// serversFromConfigCached list).
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/clash_api_client.dart';
import 'package:ghost_proxy/backend/server_selection.dart';
import 'package:ghost_proxy/backend/server_sorting.dart';

ProfileServer _server(String tag) => ProfileServer(tag: tag, type: 'vless');

List<String> _tags(List<ProfileServer> servers) =>
    servers.map((ProfileServer server) => server.tag).toList();

DelayResult _ok(int delayMs) => DelayResult(success: true, delayMs: delayMs);

const DelayResult _failed = DelayResult(success: false);

void main() {
  group('sortProfileServers origin', () {
    test('keeps the provider order in a fresh list without mutating input', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('zeta'),
        _server('alpha'),
        _server('mike'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.origin,
        <String, DelayResult>{'zeta': _ok(5), 'alpha': _ok(1)},
      );

      expect(_tags(sorted), <String>['zeta', 'alpha', 'mike']);
      expect(identical(sorted, input), isFalse);
      // The shared cached list stays untouched, whatever the delay data.
      expect(_tags(input), <String>['zeta', 'alpha', 'mike']);
    });
  });

  group('sortProfileServers name', () {
    test('orders by trimmed, lower-cased display name', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('zeta'),
        _server('  Alpha'),
        _server('mike'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.name,
        const <String, DelayResult>{},
      );

      expect(_tags(sorted), <String>['  Alpha', 'mike', 'zeta']);
    });

    test('ignores serverDescription markers and payloads', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('Zulu?serverDescription=Wg=='),
        _server('Alpha'),
        _server('alpha?serverDescription=YQ=='),
        _server('Bravo'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.name,
        const <String, DelayResult>{},
      );

      // 'Alpha' vs 'alpha' tie keeps provider position (Alpha first).
      expect(_tags(sorted), <String>[
        'Alpha',
        'alpha?serverDescription=YQ==',
        'Bravo',
        'Zulu?serverDescription=Wg==',
      ]);
    });

    test('breaks case-insensitive name ties by original position', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('node-b'),
        _server('NODE-B'),
        _server('Node-B?serverDescription=YQ=='),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.name,
        const <String, DelayResult>{},
      );

      expect(_tags(sorted), <String>[
        'node-b',
        'NODE-B',
        'Node-B?serverDescription=YQ==',
      ]);
      // Input order untouched.
      expect(_tags(input), <String>[
        'node-b',
        'NODE-B',
        'Node-B?serverDescription=YQ==',
      ]);
    });
  });

  group('sortProfileServers ping', () {
    test('empty delay map preserves the full provider order', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('slow'),
        _server('fast'),
        _server('mid'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.ping,
        const <String, DelayResult>{},
      );

      expect(_tags(sorted), <String>['slow', 'fast', 'mid']);
      expect(identical(sorted, input), isFalse);
      expect(_tags(input), <String>['slow', 'fast', 'mid']);
    });

    test('all-failed results preserve the full provider order', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('slow'),
        _server('fast'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.ping,
        <String, DelayResult>{'slow': _failed, 'fast': _failed},
      );

      expect(_tags(sorted), <String>['slow', 'fast']);
      expect(_tags(input), <String>['slow', 'fast']);
    });

    test('success without a numeric delay is not a measurement', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('a'),
        _server('b'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.ping,
        <String, DelayResult>{
          'a': const DelayResult(success: true),
          'b': _failed,
        },
      );

      // No successful NUMERIC result at all: provider order stays.
      expect(_tags(sorted), <String>['a', 'b']);
    });

    test('measured servers come first by delay with original tie-break', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('a'),
        _server('b'),
        _server('c'),
        _server('d'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.ping,
        <String, DelayResult>{
          'a': _ok(300),
          'b': _ok(20),
          'c': _ok(20),
          'd': _ok(120),
        },
      );

      expect(_tags(sorted), <String>['b', 'c', 'd', 'a']);
      expect(_tags(input), <String>['a', 'b', 'c', 'd']);
    });

    test(
      'failed and untested servers follow measured ones in provider order',
      () {
        final List<ProfileServer> input = <ProfileServer>[
          _server('untested-first'),
          _server('slow'),
          _server('failed'),
          _server('fast'),
          _server('untested-last'),
        ];
        final List<ProfileServer> sorted = sortProfileServers(
          input,
          ServerSortMode.ping,
          <String, DelayResult>{
            'slow': _ok(400),
            'failed': _failed,
            'fast': _ok(15),
          },
        );

        expect(_tags(sorted), <String>[
          'fast',
          'slow',
          'untested-first',
          'failed',
          'untested-last',
        ]);
        expect(_tags(input), <String>[
          'untested-first',
          'slow',
          'failed',
          'fast',
          'untested-last',
        ]);
      },
    );

    test('failed result carrying a delay is still unmeasured', () {
      final List<ProfileServer> input = <ProfileServer>[
        _server('failed-with-delay'),
        _server('measured'),
      ];
      final List<ProfileServer> sorted = sortProfileServers(
        input,
        ServerSortMode.ping,
        <String, DelayResult>{
          'failed-with-delay': const DelayResult(success: false, delayMs: 1),
          'measured': _ok(900),
        },
      );

      expect(_tags(sorted), <String>['measured', 'failed-with-delay']);
    });
  });
}
