// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Integration tests for fetchSubscription
// (lib/backend/subscription_fetcher.dart) against a REAL loopback
// HttpServer (the FakeClashApiServer pattern of
// connection_controller_vpn_test.dart).
//
// Coverage: the request carries the caller's headers (User-Agent / X-HWID
// / device headers), the reply's subscription-userinfo /
// profile-web-page-url / support-url / profile-title / announce headers +
// JSON body come back parsed (with `#key: value` body directives filling
// gaps the headers left), a 403 throws 'HTTP 403', an ftp:// URL throws the
// invalid-URL message, and a caller-provided http.Client is NOT closed
// (a wrapper client records close()).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/subscription_fetcher.dart';
import 'package:http/http.dart' as http;

/// Loopback HTTP server that records requests and answers with scripted
/// subscription headers and body.
class FakeSubscriptionServer {
  HttpServer? _server;

  /// Base URL answered on; set by [start].
  late final String url;

  /// The `authorization`-style snapshot of every received request:
  /// (method, path, headers) in arrival order.
  final List<(String, String, Map<String, String>)> requests =
      <(String, String, Map<String, String>)>[];

  /// Reply status for the next request (default 200).
  int status = 200;

  /// Extra headers sent with every reply (after the standard subscription
  /// headers, so they can also override them).
  final Map<String, String> extraHeaders = <String, String>{};

  /// Reply body (default: a minimal sing-box config).
  String body = jsonEncode(<String, Object?>{
    'outbounds': <Map<String, Object?>>[
      <String, Object?>{'type': 'direct', 'tag': 'direct'},
    ],
  });

  Future<void> start() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    _server = server;
    url = 'http://127.0.0.1:${server.port}';
    unawaited(
      _serve().then<void>(
        (_) {},
        // Force-close during teardown can end/abort the accept loop.
        onError: (Object _) {},
      ),
    );
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve() async {
    final HttpServer? server = _server;
    if (server == null) {
      return;
    }
    await for (final HttpRequest request in server) {
      unawaited(_handle(request));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final Map<String, String> headerSnapshot = <String, String>{};
    request.headers.forEach((String name, List<String> values) {
      headerSnapshot[name.toLowerCase()] = values.first;
    });
    requests.add((request.method, request.uri.path, headerSnapshot));
    // Read (and drop) the body so the client's connection completes
    // cleanly.
    await request.drain<void>();
    final HttpResponse httpResponse = request.response;
    httpResponse.statusCode = status;
    httpResponse.headers.set(
      'subscription-userinfo',
      'upload=10; download=20; total=100; expire=1700000000',
    );
    httpResponse.headers.set('profile-web-page-url', 'https://portal.example');
    httpResponse.headers.set('support-url', 'https://support.example');
    for (final MapEntry<String, String> header in extraHeaders.entries) {
      httpResponse.headers.set(header.key, header.value);
    }
    httpResponse.headers.contentType = ContentType.json;
    httpResponse.write(body);
    await httpResponse.close();
  }
}

/// Wrapper http.Client that records close() so a test can assert the
/// caller-provided client was NOT closed by fetchSubscription.
class CloseRecordingClient extends http.BaseClient {
  final http.Client inner;
  int closeCalls = 0;

  CloseRecordingClient(this.inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);

  @override
  void close() {
    closeCalls++;
    inner.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fetchSubscription', () {
    setUp(() {
      // TestWidgetsFlutterBinding installs HttpOverrides answering every
      // HttpClient request with a fake 400, which would starve the real
      // loopback server below before any request reaches it (same measure
      // as connection_controller_vpn_test.dart). HttpOverrides.global is
      // setter-only (no getter to save/restore); leaving it null is
      // harmless for this suite: it contains no other HTTP traffic.
      HttpOverrides.global = null;
    });

    test('sends the request headers and returns body + parsed info', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final SubscriptionFetchResult result = await fetchSubscription(
        '${server.url}/sub',
        headers: <String, String>{
          'User-Agent': 'Ghost/1.2.3',
          'X-HWID': 'a' * 32,
          'X-Device-Model': 'Pixel 8',
          'X-Device-OS': 'Android',
          'x-ver-os': '14',
        },
      );

      // The request carried all five headers (the client sends them as
      // written; headers arrive single-valued here).
      expect(server.requests, hasLength(1));
      final (String method, String path, Map<String, String> gotHeaders) =
          server.requests.single;
      expect(method, 'GET');
      expect(path, '/sub');
      final Map<String, String> lowered = <String, String>{
        for (final MapEntry<String, String> entry in gotHeaders.entries)
          entry.key.toLowerCase(): entry.value,
      };
      expect(lowered['user-agent'], 'Ghost/1.2.3');
      expect(lowered['x-hwid'], 'a' * 32);
      expect(lowered['x-device-model'], 'Pixel 8');
      expect(lowered['x-device-os'], 'Android');
      expect(lowered['x-ver-os'], '14');

      // Body + parsed info come back together.
      expect(jsonDecode(result.body), <String, Object?>{
        'outbounds': <Map<String, Object?>>[
          <String, Object?>{'type': 'direct', 'tag': 'direct'},
        ],
      });
      expect(result.info.upload, 10);
      expect(result.info.download, 20);
      expect(result.info.total, 100);
      expect(
        result.info.expire,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
      expect(result.info.portalUrl, 'https://portal.example');
      expect(result.info.supportUrl, 'https://support.example');
      expect(result.info.isEmpty, isFalse);
      // No display metadata without the corresponding headers.
      expect(result.info.title, isNull);
      expect(result.info.announce, isNull);
    });

    test(
      'profile-title and announce headers are parsed, base64 decoded',
      () async {
        final FakeSubscriptionServer server = FakeSubscriptionServer();
        await server.start();
        addTearDown(server.stop);
        server.extraHeaders.addAll(<String, String>{
          'profile-title': 'base64:RXhhbXBsZSBWUE4=',
          'announce': 'base64:SGFwcCB0aGUgYmVzdCE=',
        });

        final SubscriptionFetchResult result = await fetchSubscription(
          '${server.url}/sub',
          headers: const <String, String>{},
        );

        expect(result.info.title, 'Example VPN');
        expect(result.info.announce, 'Happ the best!');
      },
    );

    test('a body #announce directive fills the absent header', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);
      server.extraHeaders['profile-title'] = 'Example VPN';
      server.body =
          'vless://70cc48c5-b2f4@example.com:443?type=tcp#node\n'
          '#announce: base64:SGFwcCB0aGUgYmVzdCE=\n';

      final SubscriptionFetchResult result = await fetchSubscription(
        '${server.url}/sub',
        headers: const <String, String>{},
      );

      expect(result.info.title, 'Example VPN');
      expect(result.info.announce, 'Happ the best!');
      // The body reaches the caller unchanged: the directive is a comment
      // line the proxy parser skips.
      expect(result.body, contains('#announce:'));
    });

    test('an announce header wins over the body directive', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);
      server.extraHeaders['announce'] = 'Header announce';
      server.body = '#announce: Body announce\nvless://x\n';

      final SubscriptionFetchResult result = await fetchSubscription(
        '${server.url}/sub',
        headers: const <String, String>{},
      );

      expect(result.info.announce, 'Header announce');
    });

    test('a 403 reply throws HTTP 403', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);
      server.status = 403;

      await expectLater(
        fetchSubscription('${server.url}/sub', headers: const {}),
        throwsA(
          isA<Exception>().having(
            (Exception error) => error.toString(),
            'message',
            contains('HTTP 403'),
          ),
        ),
      );
    });

    test('an ftp:// URL throws the invalid-URL message', () async {
      await expectLater(
        fetchSubscription('ftp://files.example.com/sub', headers: const {}),
        throwsA(
          isA<Exception>().having(
            (Exception error) => error.toString(),
            'message',
            contains('Not a valid http(s) URL: ftp://files.example.com/sub'),
          ),
        ),
      );
    });

    test('a caller-provided client is NOT closed', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final CloseRecordingClient recording = CloseRecordingClient(
        http.Client(),
      );
      await fetchSubscription(
        '${server.url}/sub',
        headers: const <String, String>{},
        client: recording,
      );
      expect(recording.closeCalls, 0);
      recording.inner.close();
    });
  });
}
