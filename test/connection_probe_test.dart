// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/connection_probe.dart';

void main() {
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
}
