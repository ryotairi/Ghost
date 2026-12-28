// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'config_merge.dart';
import 'profile_config_trust.dart';
import 'profile_store.dart';
import 'server_selection.dart';

/// Builds the minimal sing-box config used by an OFFLINE server test.
///
/// The result keeps the profile's outbounds/endpoints (the only thing a
/// Clash `/proxies/<tag>/delay` call needs) and the selected server, but:
/// - drops `inbounds` so the probe engine binds no proxy ports and can never
///   conflict with the app's real local inbounds;
/// - drops `route`, `services` and `log` so rule-sets, external services and
///   file logging do not run during a short-lived probe;
/// - replaces `experimental` with just the probe's own `clash_api` block on
///   [apiPort] and [apiSecret], and removes `cache_file` so the probe never
///   reads or writes the real engine's selector cache.
///
/// [Profile.rawConfig] is passed through the same trust boundary as a real
/// connection ([trustedConfigForConnection]) and the persisted pick is
/// applied ([ensureSelectedServer]) before the probe-only edits.
///
/// Throws [FormatException] when the trusted config is not a JSON object or
/// carries no outbound/endpoint entries: there is nothing to measure then.
String buildServerProbeConfig(
  Profile profile, {
  required int apiPort,
  required String apiSecret,
  String qwdttDeviceID = '',
}) {
  final String trusted = trustedConfigForConnection(profile);
  final String selected = ensureSelectedServer(
    trusted,
    selectedServer: profile.selectedServer,
  );

  final Object? decoded;
  try {
    decoded = jsonDecode(selected);
  } on FormatException {
    throw const FormatException('Profile config is not valid JSON.');
  }
  if (decoded is! Map) {
    throw const FormatException('Profile config is not a JSON object.');
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? outbounds = root['outbounds'];
  final Object? endpoints = root['endpoints'];
  final bool hasOutbounds = outbounds is List && outbounds.isNotEmpty;
  final bool hasEndpoints = endpoints is List && endpoints.isNotEmpty;
  if (!hasOutbounds && !hasEndpoints) {
    throw const FormatException('Profile config has no servers to test.');
  }

  root.remove('inbounds');
  root.remove('route');
  root.remove('services');
  root.remove('log');

  root['experimental'] = <String, Object?>{
    'clash_api': <String, Object?>{
      'external_controller': '127.0.0.1:$apiPort',
      'secret': apiSecret,
      'default_mode': 'rule',
    },
  };

  return ensureQwdttDeviceID(
    const JsonEncoder.withIndent('  ').convert(root),
    qwdttDeviceID,
  );
}
