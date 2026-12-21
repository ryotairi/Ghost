// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/connection_probe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('ghost_proxy/sharing');
  const LocalInbound inbound = LocalInbound(
    type: 'http',
    enabled: true,
    port: 2081,
  );

  /// Installs a scripted answer for the sharing channel's probeConnection
  /// call; the handler is cleared again as a teardown of the test.
  void mockProbeAnswer(Object? answer) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          expect(call.method, 'probeConnection');
          expect(call.arguments, <String, Object?>{
            'type': 'http',
            'host': '127.0.0.1',
            'port': 2081,
            'username': '',
            'password': '',
          });
          return answer;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  }

  test('probe inbound prefers HTTP, then mixed, then SOCKS', () {
    const LocalInbound socks = LocalInbound(
      type: 'socks',
      enabled: true,
      port: 2082,
    );
    const LocalInbound mixed = LocalInbound(
      type: 'mixed',
      enabled: true,
      port: 2080,
    );
    const LocalInbound http = LocalInbound(
      type: 'http',
      enabled: true,
      port: 2081,
    );
    expect(connectionProbeInbound(<LocalInbound>[socks, mixed, http]), http);
    expect(connectionProbeInbound(<LocalInbound>[socks, mixed]), mixed);
    expect(connectionProbeInbound(<LocalInbound>[socks]), socks);
  });

  test('probe inbound can be absent when all local proxies are disabled', () {
    expect(
      connectionProbeInbound(const <LocalInbound>[
        LocalInbound(type: 'http', enabled: false, port: 2081),
        LocalInbound(type: 'socks', enabled: false, port: 2082),
      ]),
      isNull,
    );
  });

  test(
    'probeCurrentConnection accepts an IP-only answer with empty country',
    () async {
      mockProbeAnswer(<String, Object?>{'ip': '198.51.100.8', 'country': ''});
      final ConnectionProbeResult result = await probeCurrentConnection(
        inbound,
      );
      expect(result.ip, '198.51.100.8');
      expect(result.country, '');
    },
  );

  test('probeCurrentConnection rejects a blank or missing IP', () async {
    // A blank IP throws even though a country is present ...
    mockProbeAnswer(<String, Object?>{'ip': '  ', 'country': 'DE'});
    await expectLater(
      probeCurrentConnection(inbound),
      throwsA(isA<FormatException>()),
    );
    // ... and so does a fully missing IP.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          return <String, Object?>{'country': 'DE'};
        });
    await expectLater(
      probeCurrentConnection(inbound),
      throwsA(isA<FormatException>()),
    );
  });
}
