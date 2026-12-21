// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/services.dart';

import 'app_settings.dart';

const MethodChannel _channel = MethodChannel('ghost_proxy/sharing');

/// Public egress identity observed through a configured local proxy inbound.
///
/// [country] may be EMPTY: the winning egress provider can be IP-only
/// (api.ipify.org), in which case no geo data is available and the caller
/// (Dashboard) must not append a country part.
class ConnectionProbeResult {
  const ConnectionProbeResult({required this.ip, required this.country});

  final String ip;

  /// ISO country code when the winning provider has geo data, '' otherwise.
  final String country;
}

typedef ConnectionProbe = Future<ConnectionProbeResult> Function(
  LocalInbound inbound,
);

/// Selects the local inbound used by the connection check. HTTP is preferred,
/// then mixed (which accepts HTTP CONNECT), then SOCKS5. Disabled and invalid
/// entries are ignored; null means the Dashboard hides the check entirely.
LocalInbound? connectionProbeInbound(List<LocalInbound> inbounds) {
  for (final String type in <String>['http', 'mixed', 'socks']) {
    for (final LocalInbound inbound in inbounds) {
      if (inbound.enabled &&
          inbound.type == type &&
          LocalInbound.isValidPort(inbound.port)) {
        return inbound;
      }
    }
  }
  return null;
}

/// Asks Android to query the egress identity through [inbound] explicitly.
/// The native side walks its provider chain (ipinfo.io, then ip-api.com,
/// then api.ipify.org) over java.net HTTP or SOCKS proxies, so the request
/// can never fall back to Ghost's own direct/excluded route. The provider
/// sees exactly `User-Agent: curl`. An IP-only winning provider answers
/// with an EMPTY country, which is valid; a missing/blank IP is not.
Future<ConnectionProbeResult> probeCurrentConnection(
  LocalInbound inbound,
) async {
  final Map<Object?, Object?>? answer = await _channel
      .invokeMethod<Map<Object?, Object?>>('probeConnection', <String, Object?>{
        'type': inbound.type == 'socks' ? 'socks' : 'http',
        'host': _loopbackAddress(inbound.listen),
        'port': inbound.port,
        'username': inbound.username,
        'password': inbound.password,
      });
  if (answer == null) throw Exception('Connection probe is unavailable');
  final String ip = '${answer['ip'] ?? ''}'.trim();
  final String country = '${answer['country'] ?? ''}'.trim().toUpperCase();
  if (ip.isEmpty) {
    throw const FormatException('Response has no IP');
  }
  return ConnectionProbeResult(ip: ip, country: country);
}

String _loopbackAddress(String listen) {
  final String value = listen.trim();
  if (value.isEmpty || value == '0.0.0.0') return '127.0.0.1';
  if (value == '::' || value == '[::]') return '::1';
  return value.replaceAll(RegExp(r'^\[|\]$'), '');
}
