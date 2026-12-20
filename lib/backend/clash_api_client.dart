// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';

/// Parsed `GET /version` payload.
class ClashVersion {
  const ClashVersion({required this.version});

  final String version;

  static ClashVersion fromJson(Map<String, Object?> json) =>
      ClashVersion(version: json['version'] as String? ?? '');
}

/// Parsed `GET /configs` payload (subset, full map kept in [raw]).
class ClashConfigs {
  const ClashConfigs({
    this.port,
    this.socksPort,
    this.mixedPort,
    this.allowLan,
    this.mode,
    this.logLevel,
    required this.raw,
  });

  final int? port;
  final int? socksPort;
  final int? mixedPort;
  final bool? allowLan;
  final String? mode;
  final String? logLevel;
  final Map<String, Object?> raw;

  static ClashConfigs fromJson(Map<String, Object?> json) => ClashConfigs(
    port: _intOrNull(json['port']),
    socksPort: _intOrNull(json['socks-port']),
    mixedPort: _intOrNull(json['mixed-port']),
    allowLan: json['allow-lan'] is bool ? json['allow-lan']! as bool : null,
    mode: json['mode'] as String?,
    logLevel: json['log-level'] as String?,
    raw: json,
  );

  static int? _intOrNull(Object? value) => value is num ? value.toInt() : null;
}

/// Result of `GET /proxies/:name/delay`.
class DelayResult {
  const DelayResult({required this.success, this.delayMs, this.message});

  final bool success;
  final int? delayMs;

  /// Error description from the API when [success] is false.
  final String? message;
}

/// A single entry ("node") of the proxy table.
class ProxyItem {
  const ProxyItem({
    required this.name,
    required this.type,
    required this.raw,
    this.udp = false,
    this.alive = true,
    this.now,
    this.all = const <String>[],
    this.history = const <DelayHistory>[],
  });

  final String name;
  final String type;
  final bool udp;
  final bool alive;

  /// Currently selected member; only meaningful for groups.
  final String? now;

  /// Member names; non-empty for proxy groups.
  final List<String> all;
  final List<DelayHistory> history;

  /// Full untouched JSON object.
  final Map<String, Object?> raw;

  bool get isGroup => all.isNotEmpty;

  static ProxyItem fromJson(Map<String, Object?> json) => ProxyItem(
    name: json['name'] as String? ?? '',
    type: json['type'] as String? ?? '',
    udp: json['udp'] is bool ? json['udp']! as bool : false,
    alive: json['alive'] is bool ? json['alive']! as bool : true,
    now: json['now'] as String?,
    all: (json['all'] as List<Object?>?)?.cast<String>() ?? <String>[],
    history: (json['history'] as List<Object?>? ?? <Object?>[])
        .whereType<Map>()
        .map<DelayHistory>(
          (Map entry) => DelayHistory.fromJson(entry.cast<String, Object?>()),
        )
        .toList(),
    raw: json,
  );
}

/// One latency history sample of a [ProxyItem].
class DelayHistory {
  const DelayHistory({required this.time, required this.delayMs});

  /// ISO-8601 timestamp string as reported by the API.
  final String time;

  /// Latency in milliseconds; 0 means "not measured / failed".
  final int delayMs;

  static DelayHistory fromJson(Map<String, Object?> json) => DelayHistory(
    time: json['time'] as String? ?? '',
    delayMs: (json['delay'] as num?)?.toInt() ?? 0,
  );
}

/// Typed view over a proxy group (a [ProxyItem] that has members).
class ProxyGroup {
  const ProxyGroup({
    required this.name,
    required this.type,
    required this.members,
    this.now,
    this.history = const <DelayHistory>[],
  });

  final String name;
  final String type;
  final List<String> members;

  /// Currently selected member name, if any.
  final String? now;
  final List<DelayHistory> history;

  /// Builds a group from a [ProxyItem], or returns null when [item] is a
  /// plain node (no members).
  static ProxyGroup? tryFromProxyItem(ProxyItem item) {
    if (!item.isGroup) {
      return null;
    }
    return ProxyGroup(
      name: item.name,
      type: item.type,
      members: item.all,
      now: item.now,
      history: item.history,
    );
  }
}

/// Metadata block of a [ConnectionInfo].
class ConnectionMetadata {
  const ConnectionMetadata({
    required this.network,
    this.networkType,
    this.sourceIp = '',
    this.sourcePort = '',
    this.destinationIp = '',
    this.destinationPort = '',
    this.host = '',
    this.process = '',
  });

  final String network;
  final String? networkType;
  final String sourceIp;
  final String sourcePort;
  final String destinationIp;
  final String destinationPort;
  final String host;
  final String process;

  static ConnectionMetadata fromJson(Map<String, Object?> json) =>
      ConnectionMetadata(
        network: json['network'] as String? ?? '',
        networkType: json['type'] as String?,
        sourceIp: json['sourceIP'] as String? ?? '',
        sourcePort: json['sourcePort'] as String? ?? '',
        destinationIp: json['destinationIP'] as String? ?? '',
        destinationPort: json['destinationPort'] as String? ?? '',
        host: json['host'] as String? ?? '',
        process: json['process'] as String? ?? '',
      );
}

/// A single active (or just-closed) connection from `GET /connections`.
class ConnectionInfo {
  const ConnectionInfo({
    required this.id,
    required this.upload,
    required this.download,
    required this.chains,
    required this.rule,
    required this.metadata,
    this.rulePayload = '',
    this.start,
    this.closed = false,
  });

  final String id;
  final int upload;
  final int download;

  /// Outbound chain, most specific first (e.g. `[proxy, auto, DIRECT]`).
  final List<String> chains;
  final String rule;
  final String rulePayload;
  final ConnectionMetadata metadata;

  /// Start instant as ISO-8601 string, when provided.
  final String? start;
  final bool closed;

  bool get isActive => !closed;

  static ConnectionInfo fromJson(Map<String, Object?> json) => ConnectionInfo(
    id: json['id'] as String? ?? '',
    upload: (json['upload'] as num?)?.toInt() ?? 0,
    download: (json['download'] as num?)?.toInt() ?? 0,
    chains: (json['chains'] as List<Object?>?)?.cast<String>() ?? <String>[],
    rule: json['rule'] as String? ?? '',
    rulePayload: json['rulePayload'] as String? ?? '',
    metadata: ConnectionMetadata.fromJson(
      (json['metadata'] as Map?)?.cast<String, Object?>() ??
          <String, Object?>{},
    ),
    start: json['start'] as String?,
    closed: json['closed'] is bool ? json['closed']! as bool : false,
  );
}

/// Snapshot of `GET /connections`.
class ConnectionsSnapshot {
  const ConnectionsSnapshot({
    required this.downloadTotal,
    required this.uploadTotal,
    required this.connections,
  });

  final int downloadTotal;
  final int uploadTotal;
  final List<ConnectionInfo> connections;

  static ConnectionsSnapshot fromJson(Map<String, Object?> json) =>
      ConnectionsSnapshot(
        downloadTotal: (json['downloadTotal'] as num?)?.toInt() ?? 0,
        uploadTotal: (json['uploadTotal'] as num?)?.toInt() ?? 0,
        connections: (json['connections'] as List<Object?>? ?? <Object?>[])
            .whereType<Map>()
            .map<ConnectionInfo>(
              (Map entry) =>
                  ConnectionInfo.fromJson(entry.cast<String, Object?>()),
            )
            .toList(),
      );
}

/// A message of the `WS /logs` stream: `{type, payload}`.
class ClashLogMessage {
  const ClashLogMessage({required this.type, required this.payload});

  final String type;
  final String payload;

  static ClashLogMessage fromJson(Map<String, Object?> json) => ClashLogMessage(
    type: json['type'] as String? ?? '',
    payload: json['payload'] as String? ?? '',
  );
}

/// A message of the `WS /traffic` stream: `{up, down}` in bytes/s.
class ClashTraffic {
  const ClashTraffic({required this.up, required this.down});

  final int up;
  final int down;

  static ClashTraffic fromJson(Map<String, Object?> json) => ClashTraffic(
    up: (json['up'] as num?)?.toInt() ?? 0,
    down: (json['down'] as num?)?.toInt() ?? 0,
  );
}

/// Exception carrying the Clash API error response alongside the status code.
class ClashApiException implements Exception {
  ClashApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'ClashApiException($statusCode): $message';
}

/// Typed REST + WebSocket client for the sing-box Clash API.
///
/// REST endpoints default to `http://127.0.0.1:9090`; WebSocket streams are
/// derived from the same base by rewiring the scheme (`http -> ws`,
/// `https -> wss`).
class ClashApiClient {
  ClashApiClient({String? baseUrl, this.secret, http.Client? client})
    : baseUrl = _normalizeBase(baseUrl ?? defaultBaseUrl),
      _client = client ?? http.Client(),
      _ownsClient = client == null;

  static const String defaultBaseUrl = 'http://127.0.0.1:9090';

  /// Normalized base URL without trailing slash.
  final String baseUrl;

  /// Optional bearer token sent as `Authorization: Bearer <secret>` on REST
  /// requests and on the WebSocket handshake.
  final String? secret;

  final http.Client _client;
  final bool _ownsClient;

  /// Releases the underlying HTTP client when it was created internally.
  Future<void> close() async {
    if (_ownsClient) {
      _client.close();
    }
  }

  // REST ----------------------------------------------------------------

  /// `GET /version`
  Future<ClashVersion> getVersion() async {
    return ClashVersion.fromJson(await _getJson('/version'));
  }

  /// `GET /configs`
  Future<ClashConfigs> getConfigs() async {
    return ClashConfigs.fromJson(await _getJson('/configs'));
  }

  /// `PATCH /configs` with an arbitrary patch body
  /// (e.g. `{'mode': 'global'}`).
  Future<void> patchConfigs(Map<String, Object?> patch) async {
    await _send(http.patch, '/configs', patch);
  }

  /// `PATCH /configs {'mode': <mode>}` - one of `rule`, `global`, `direct`.
  Future<void> setMode(String mode) =>
      patchConfigs(<String, Object?>{'mode': mode});

  /// `GET /proxies` - every node and group, keyed by name.
  Future<Map<String, ProxyItem>> getProxies() async {
    final json = await _getJson('/proxies');
    final proxies = json['proxies'];
    if (proxies is! Map) {
      return <String, ProxyItem>{};
    }
    return <String, ProxyItem>{
      for (final entry in proxies.entries)
        '${entry.key}': ProxyItem.fromJson(
          (entry.value as Map).cast<String, Object?>(),
        ),
    };
  }

  /// `GET /proxies/:name`
  Future<ProxyItem> getProxy(String name) async {
    final json = await _getJson('/proxies/${Uri.encodeComponent(name)}');
    final value = json[_decode(name)];
    if (value is! Map) {
      throw ClashApiException(200, 'missing proxy object for "$name"');
    }
    return ProxyItem.fromJson(value.cast<String, Object?>());
  }

  /// All [ProxyItem]s from [getProxies] that are proxy groups.
  Future<List<ProxyGroup>> getProxyGroups() async {
    final proxies = await getProxies();
    return <ProxyGroup>[
      for (final item in proxies.values) ?ProxyGroup.tryFromProxyItem(item),
    ];
  }

  /// `PUT /proxies/:selector {'name': <member>}` - select [member] inside the
  /// group [selector].
  Future<void> selectProxy(String selector, String member) async {
    await _send(
      http.put,
      '/proxies/${Uri.encodeComponent(selector)}',
      <String, Object?>{'name': member},
    );
  }

  /// `GET /proxies/:name/delay?url=<url>&timeout=<ms>`
  Future<DelayResult> getProxyDelay(
    String name, {
    required String url,
    int timeout = 5000,
  }) async {
    final path = '/proxies/${Uri.encodeComponent(name)}/delay';
    final uri = _uri(path, <String, String>{'url': url, 'timeout': '$timeout'});
    final response = await _client.get(uri, headers: _headers());
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return _failure(response);
    }
    final json = _decodeJsonBody(response.body);
    final delay = (json['delay'] as num?)?.toInt();
    if (delay == null) {
      return DelayResult(
        success: false,
        message: json['message'] as String? ?? 'no delay reported',
      );
    }
    return DelayResult(success: true, delayMs: delay);
  }

  /// `GET /connections`
  Future<ConnectionsSnapshot> getConnections() async {
    return ConnectionsSnapshot.fromJson(await _getJson('/connections'));
  }

  /// `DELETE /connections/:id` - close one connection.
  Future<void> closeConnection(String id) async {
    await _client.delete(
      _uri('/connections/${Uri.encodeComponent(id)}'),
      headers: _headers(),
    );
  }

  /// `DELETE /connections` - close every connection.
  Future<void> closeAllConnections() async {
    await _client.delete(_uri('/connections'), headers: _headers());
  }

  // WebSocket streams ----------------------------------------------------

  /// `WS /logs?level=<level>` - yields `{type, payload}` messages.
  ///
  /// Each call opens a fresh WebSocket; cancelling the subscription closes
  /// the socket. Connection failures surface as stream errors.
  Stream<ClashLogMessage> streamLogs({String level = 'info'}) {
    return _streamJson(_wsUri('/logs', <String, String>{'level': level}))
        .map<ClashLogMessage>(
          (Object? event) => ClashLogMessage.fromJson(_objectToMap(event)),
        );
  }

  /// `WS /traffic` - yields `{up, down}` bytes-per-second messages.
  ///
  /// Each call opens a fresh WebSocket; cancelling the subscription closes
  /// the socket. Connection failures surface as stream errors.
  Stream<ClashTraffic> streamTraffic() {
    return _streamJson(_wsUri('/traffic')).map<ClashTraffic>(
      (Object? event) => ClashTraffic.fromJson(_objectToMap(event)),
    );
  }

  // Internals -------------------------------------------------------------

  Stream<Object?> _streamJson(Uri uri) async* {
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: _wsHeaders(),
      pingInterval: const Duration(seconds: 20),
    );
    try {
      await for (final event in channel.stream) {
        if (event is String && event.isNotEmpty) {
          yield jsonDecode(event) as Object?;
        } else if (event is List<int>) {
          yield jsonDecode(utf8.decode(event)) as Object?;
        }
        // Unknown frame types (binary blobs) are skipped silently.
      }
    } finally {
      unawaited(channel.sink.close());
    }
  }

  Map<String, Object?> _objectToMap(Object? event) {
    if (event is Map<String, Object?>) {
      return event;
    }
    throw FormatException('unexpected WS payload: $event');
  }

  Future<Map<String, Object?>> _getJson(String path) async {
    final response = await _client.get(_uri(path), headers: _headers());
    _assertOk(response, path);
    return _decodeJsonBody(response.body);
  }

  Future<void> _send(
    Future<http.Response> Function(
      Uri, {
      Map<String, String>? headers,
      Object? body,
      Encoding? encoding,
    })
    method,
    String path,
    Map<String, Object?> body,
  ) async {
    final uri = _uri(path);
    final response = await method(
      uri,
      headers: _headers(includeJsonContentType: true),
      body: jsonEncode(body),
    );
    _assertOk(response, path);
  }

  void _assertOk(http.Response response, String path) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = response.body.isEmpty
          ? response.reasonPhrase
          : response.body;
      throw ClashApiException(response.statusCode, '$path: $detail');
    }
  }

  DelayResult _failure(http.Response response) {
    final detail = response.body.isEmpty
        ? response.reasonPhrase
        : response.body;
    String? message = detail;
    try {
      final json = _decodeJsonBody(response.body);
      final reported = json['message'] as String?;
      if (reported != null) {
        message = reported;
      }
    } on FormatException {
      // Keep the raw body as message.
    }
    return DelayResult(success: false, message: message);
  }

  Map<String, Object?> _decodeJsonBody(String body) {
    if (body.isEmpty) {
      return <String, Object?>{};
    }
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      return decoded.cast<String, Object?>();
    }
    throw FormatException('expected a JSON object, got: $body');
  }

  Map<String, String> _headers({bool includeJsonContentType = false}) {
    final headers = <String, String>{
      if (secret != null && secret!.isNotEmpty)
        'Authorization': 'Bearer ${secret!}',
      if (includeJsonContentType) 'Content-Type': 'application/json',
    };
    return headers;
  }

  /// dart:io `WebSocket.connect` requires a dynamic header map; the REST
  /// header builder already returns string values only.
  Map<String, dynamic> _wsHeaders() => <String, dynamic>{
    if (secret != null && secret!.isNotEmpty)
      'Authorization': 'Bearer ${secret!}',
  };

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: query);

  Uri _wsUri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    return base.replace(
      scheme: scheme,
      pathSegments: <String>[...base.pathSegments, ..._split(path)],
      queryParameters: query,
    );
  }

  static List<String> _split(String path) =>
      path.split('/').where((String segment) => segment.isNotEmpty).toList();

  String _decode(String name) => Uri.decodeComponent(name);

  static String _normalizeBase(String baseUrl) {
    final trimmed = baseUrl.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }
}
