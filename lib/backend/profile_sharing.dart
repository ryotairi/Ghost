// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:flutter/services.dart';

import 'profile_store.dart';
import 'server_selection.dart';

/// Native Android QR/share bridge registered by MainActivity.
const MethodChannel _sharingChannel = MethodChannel('ghost_proxy/sharing');

/// Opens Android's standard text share sheet. Returns false when unavailable.
Future<bool> shareText(String text) async {
  try {
    return await _sharingChannel.invokeMethod<bool>(
          'shareText',
          <String, Object?>{'text': text},
        ) ??
        false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// Generates a QR PNG natively on Android (ZXing); null when unsupported or
/// when the payload is too large for a QR code.
Future<Uint8List?> qrPng(String text, {int size = 768}) async {
  try {
    return await _sharingChannel.invokeMethod<Uint8List>(
      'qrPng',
      <String, Object?>{'text': text, 'size': size},
    );
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// Returns what the profile can share: a remote subscription keeps its exact
/// URL; a local profile exports the selected
/// concrete outbound as its standard protocol URI. With no explicit pick the
/// first member of the generated `proxy` selector is used.
String? shareLinkForProfile(Profile profile) {
  final String? remote = profile.remoteUrl?.trim();
  if (remote != null && remote.isNotEmpty) return remote;

  Object? decoded;
  try {
    decoded = jsonDecode(profile.rawConfig);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final Map<String, Object?> config = Map<String, Object?>.from(decoded);
  final List<Map<String, Object?>> leaves = <Map<String, Object?>>[];
  for (final String key in <String>['outbounds', 'endpoints']) {
    final Object? entries = config[key];
    if (entries is! List) continue;
    for (final Object? entry in entries) {
      if (entry is Map) leaves.add(Map<String, Object?>.from(entry));
    }
  }
  final Set<String> envelopes = <String>{
    'selector',
    'urltest',
    'direct',
    'block',
    'dns',
    'reject',
    // sing-box-extended limiter layers: routing wrappers, not shareable
    // endpoints (they carry no server address).
    'bandwidth-limiter',
    'connection-limiter',
    'traffic-limiter',
    'rate-limiter',
  };
  final List<Map<String, Object?>> selectable = leaves.where((
    Map<String, Object?> item,
  ) {
    final String type = '${item['type'] ?? ''}'.toLowerCase();
    final String tag = '${item['tag'] ?? ''}';
    return type.isNotEmpty &&
        !envelopes.contains(type) &&
        !isHiddenServerTag(tag);
  }).toList();
  if (selectable.isEmpty) return null;
  final String wanted = profile.selectedServer.trim();
  final Map<String, Object?> outbound = wanted.isEmpty
      ? selectable.first
      : selectable.firstWhere(
          (Map<String, Object?> item) => item['tag'] == wanted,
          orElse: () => selectable.first,
        );
  return _outboundUri(outbound);
}

String? _outboundUri(Map<String, Object?> outbound) {
  final String type = '${outbound['type'] ?? ''}'.toLowerCase();
  if (type == 'qwdtt') return _qwdttUri(outbound);
  final String server = '${outbound['server'] ?? ''}'.trim();
  final int? port = _int(outbound['server_port'] ?? outbound['port']);
  if (server.isEmpty) return null;
  final int sharePort = port ?? _defaultSharePort(type, outbound);
  if (sharePort <= 0) return null;
  final String host = server.contains(':') ? '[$server]' : server;
  final String name = '${outbound['tag'] ?? type}'.trim();
  final Map<String, String> query = <String, String>{};
  _addTlsAndTransport(outbound, query);

  String user;
  switch (type) {
    case 'vless':
      user = '${outbound['uuid'] ?? ''}';
      _put(query, 'flow', outbound['flow']);
    case 'trojan':
      user = '${outbound['password'] ?? ''}';
    case 'vmess':
      user = '${outbound['uuid'] ?? ''}';
      _put(query, 'scy', outbound['security']);
      final int? alterId = _int(outbound['alter_id']);
      if (alterId != null && alterId != 0) query['alterId'] = '$alterId';
    case 'hysteria2':
      user = '${outbound['password'] ?? ''}';
      _put(query, 'upmbps', outbound['up_mbps']);
      _put(query, 'downmbps', outbound['down_mbps']);
      final Object? obfs = outbound['obfs'];
      if (obfs is Map) {
        _put(query, 'obfs', obfs['type']);
        _put(query, 'obfs-password', obfs['password']);
      }
    case 'tuic':
    case 'tuic5':
      final String uuid = '${outbound['uuid'] ?? ''}';
      final String password = '${outbound['password'] ?? ''}';
      user = password.isEmpty ? uuid : '$uuid:$password';
      _put(query, 'congestion_control', outbound['congestion_control']);
      _put(query, 'udp_relay_mode', outbound['udp_relay_mode']);
    case 'shadowsocks':
      final String credentials =
          '${outbound['method'] ?? ''}:${outbound['password'] ?? ''}';
      user = base64Url.encode(utf8.encode(credentials)).replaceAll('=', '');
      return 'ss://$user@$host:$sharePort${_query(query)}${_fragment(name)}';
    case 'socks':
    case 'http':
      final String username = '${outbound['username'] ?? ''}';
      final String password = '${outbound['password'] ?? ''}';
      user = username.isEmpty
          ? ''
          : '${Uri.encodeComponent(username)}:${Uri.encodeComponent(password)}@';
      final String scheme = type == 'http' && _tlsEnabled(outbound)
          ? 'https'
          : type;
      return '$scheme://$user$host:$sharePort'
          '${_query(query)}${_fragment(name)}';
    case 'dnstt':
      final String domain = '${outbound['domain'] ?? ''}'.trim();
      final String publicKey = '${outbound['public_key'] ?? ''}'.trim();
      if (domain.isEmpty || publicKey.isEmpty) return null;
      // dnstt never carries a `security` parameter; its insecure flag has its
      // own `insecure=1` spelling.
      query.remove('security');
      if (query.remove('allowInsecure') != null) query['insecure'] = '1';
      query['domain'] = domain;
      query['public_key'] = publicKey;
      if ('${outbound['transport'] ?? ''}'.trim().toLowerCase() == 'dot') {
        query['transport'] = 'dot';
      }
      _put(query, 'idle_timeout', outbound['idle_timeout']);
      _put(query, 'setup_timeout', outbound['setup_timeout']);
      return 'dnstt://$host:$sharePort${_query(query)}${_fragment(name)}';
    case 'ssh':
      final String sshUser = '${outbound['user'] ?? ''}';
      final String sshPassword = '${outbound['password'] ?? ''}';
      user = sshUser.isEmpty
          ? ''
          : '${Uri.encodeComponent(sshUser)}:'
                '${Uri.encodeComponent(sshPassword)}@';
      _put(query, 'private_key_path', outbound['private_key_path']);
      _put(query, 'private_key_passphrase', outbound['private_key_passphrase']);
      _put(query, 'client_version', outbound['client_version']);
      final String privateKey = _firstValue(outbound['private_key']);
      if (privateKey.isNotEmpty) query['private_key'] = privateKey;
      final String hostKey = _firstValue(outbound['host_key']);
      if (hostKey.isNotEmpty) query['host_key'] = hostKey;
      _putList(query, 'host_key_algorithm', outbound['host_key_algorithms']);
      _putList(query, 'cipher', outbound['cipher']);
      _putList(query, 'mac', outbound['mac']);
      _putList(query, 'kex', outbound['kex_algorithm']);
      return 'ssh://$user$host:$sharePort${_query(query)}${_fragment(name)}';
    default:
      return null;
  }
  if (user.isEmpty) return null;
  return '$type://${Uri.encodeComponent(user)}@$host:$sharePort'
      '${_query(query)}${_fragment(name)}';
}

/// qWDTT profiles identify their server with `peer` (host:port) and expose
/// `password`, `workers`, `vk_hashes`, `mode` and `no_dtls` instead of the
/// generic `server`/`server_port` pair, so they need their own exporter.
String? _qwdttUri(Map<String, Object?> outbound) {
  final String peer = '${outbound['peer'] ?? ''}'.trim();
  final String password = '${outbound['password'] ?? ''}'.trim();
  if (peer.isEmpty || password.isEmpty) return null;
  String host = peer;
  int port = 56000;
  final int colon = peer.lastIndexOf(':');
  if (colon > 0) {
    final int? parsed = int.tryParse(peer.substring(colon + 1));
    if (parsed != null && parsed > 0) {
      host = peer.substring(0, colon);
      port = parsed;
    }
  }
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final String name = '${outbound['tag'] ?? 'qwdtt'}'.trim();
  final Map<String, String> query = <String, String>{
    'name': name,
    'peer': host.contains(':') ? '[$host]:$port' : '$host:$port',
    'pass': password,
  };
  _put(query, 'workers', outbound['workers']);
  _putList(query, 'hashes', outbound['vk_hashes']);
  if ('${outbound['mode'] ?? ''}'.toLowerCase() == 'raw') {
    query['mode'] = 'raw';
  }
  if (outbound['no_dtls'] == true) query['no_dtls'] = '1';
  return 'qwdtt://config${_query(query)}';
}

/// Engine default port for outbound types whose link form may omit the port;
/// 0 for every type that requires an explicit `server_port`.
int _defaultSharePort(String type, Map<String, Object?> outbound) {
  switch (type) {
    case 'ssh':
      return 22;
    case 'dnstt':
      final String transport = '${outbound['transport'] ?? ''}'
          .trim()
          .toLowerCase();
      return transport == 'dot' ? 853 : 53;
    default:
      return 0;
  }
}

/// First element of a JSON list, or the value itself when it is a scalar;
/// '' when absent.
String _firstValue(Object? value) {
  if (value is List && value.isNotEmpty) return '${value.first}';
  return value == null ? '' : '$value';
}

void _addTlsAndTransport(
  Map<String, Object?> outbound,
  Map<String, String> query,
) {
  final Object? tlsRaw = outbound['tls'];
  if (tlsRaw is Map && tlsRaw['enabled'] != false) {
    query['security'] = tlsRaw['reality'] is Map ? 'reality' : 'tls';
    _put(query, 'sni', tlsRaw['server_name']);
    if (tlsRaw['insecure'] == true) query['allowInsecure'] = '1';
    final Object? alpn = tlsRaw['alpn'];
    if (alpn is List && alpn.isNotEmpty) query['alpn'] = alpn.join(',');
    final Object? utls = tlsRaw['utls'];
    if (utls is Map) _put(query, 'fp', utls['fingerprint']);
    final Object? reality = tlsRaw['reality'];
    if (reality is Map) {
      _put(query, 'pbk', reality['public_key']);
      _put(query, 'sid', reality['short_id']);
    }
  }
  final Object? transportRaw = outbound['transport'];
  if (transportRaw is! Map) return;
  _put(query, 'type', transportRaw['type']);
  _put(query, 'path', transportRaw['path']);
  _put(query, 'serviceName', transportRaw['service_name']);
  final Object? host = transportRaw['host'];
  if (host is List && host.isNotEmpty) {
    query['host'] = '${host.first}';
  } else {
    _put(query, 'host', host);
  }
  final Object? headers = transportRaw['headers'];
  if (headers is Map && headers['Host'] != null) {
    _put(query, 'host', headers['Host']);
  }
}

bool _tlsEnabled(Map<String, Object?> outbound) {
  final Object? tls = outbound['tls'];
  return tls is Map && tls['enabled'] != false;
}

void _put(Map<String, String> target, String key, Object? value) {
  if (value != null && '$value'.isNotEmpty) target[key] = '$value';
}

/// Like [_put], but joins JSON list values with `,` (e.g. cipher lists); a
/// scalar value is written verbatim.
void _putList(Map<String, String> target, String key, Object? value) {
  if (value is List && value.isNotEmpty) {
    target[key] = value.join(',');
    return;
  }
  _put(target, key, value);
}

int? _int(Object? value) => value is int ? value : int.tryParse('$value');

String _query(Map<String, String> values) => values.isEmpty
    ? ''
    : '?${values.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}='
          '${Uri.encodeQueryComponent(e.value)}').join('&')}';

String _fragment(String value) =>
    value.isEmpty ? '' : '#${Uri.encodeComponent(value)}';
