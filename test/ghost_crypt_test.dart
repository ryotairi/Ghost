// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Tests for ghost://crypt1/<payload> encrypted subscriptions and
// ghost://add/<link|base64> deep links. Everything is local: keys are
// generated in-process and the fail-over test uses loopback HTTP servers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/deep_links.dart';
import 'package:ghost_proxy/backend/ghost_crypt.dart';
import 'package:ghost_proxy/backend/ghost_subscription_crypto.dart';
import 'package:ghost_proxy/backend/subscription_fetcher.dart';

/// A locally generated recipient key plus the sealed crypt link for
/// [payload]. Never touches the gitignored install private key.
class _TestCrypt {
  const _TestCrypt({required this.link, required this.privateKeyBase64});

  final String link;
  final String privateKeyBase64;
}

Future<_TestCrypt> _makeCrypt(Map<String, Object?> payload) async {
  final SimpleKeyPair keyPair = await X25519().newKeyPair();
  final SimplePublicKey publicKey = await keyPair.extractPublicKey();
  final List<int> seed = await keyPair.extractPrivateKeyBytes();
  final List<int> sealed = await sealGhostBoxWithInfo(
    utf8.encode(jsonEncode(payload)),
    publicKey,
    ghostCryptHkdfInfo,
  );
  final String envelope = base64Url.encode(sealed).replaceAll('=', '');
  return _TestCrypt(
    link: '$ghostCryptLinkPrefix$envelope',
    privateKeyBase64: base64.encode(seed),
  );
}

Future<HttpServer> _serveBody(String body) async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  unawaited(() async {
    await for (final HttpRequest request in server) {
      request.response.statusCode = 200;
      request.response.headers.contentType = ContentType.text;
      request.response.write(body);
      await request.response.close();
    }
  }());
  return server;
}

Future<int> _closedPort() async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = server.port;
  await server.close(force: true);
  return port;
}

void main() {
  setUp(() {
    // TestWidgetsFlutterBinding installs HttpOverrides faking every request;
    // the fail-over test needs the real loopback server.
    HttpOverrides.global = null;
  });

  group('ghost://crypt1', () {
    test('decodes a base64url payload into urls + optional name', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'name': 'My subscription',
        'urls': <String>['https://one.example/sub', 'https://two.example/sub'],
      });

      final GhostCryptPayload payload = await decodeGhostCryptLink(
        crypt.link,
        privateKeyBase64: crypt.privateKeyBase64,
      );

      expect(payload.name, 'My subscription');
      expect(payload.urls, <String>[
        'https://one.example/sub',
        'https://two.example/sub',
      ]);
      expect(isGhostCryptLink(crypt.link), isTrue);
    });

    test('accepts standard base64, padding and the crypt alias', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>['https://example.com/sub'],
      });
      final String envelope = crypt.link.substring(ghostCryptLinkPrefix.length);
      final List<int> sealed = decodeGhostCryptBase64(envelope);
      final String standard = base64.encode(sealed);
      final String alias = '$ghostCryptLinkPrefixShort$standard';

      final GhostCryptPayload payload = await decodeGhostCryptLink(
        alias,
        privateKeyBase64: crypt.privateKeyBase64,
      );

      expect(payload.name, isNull);
      expect(payload.urls, <String>['https://example.com/sub']);
      expect(isGhostCryptLink(alias), isTrue);
    });

    test('rejects a tampered payload', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>['https://example.com/sub'],
      });
      final List<int> sealed = decodeGhostCryptBase64(
        crypt.link.substring(ghostCryptLinkPrefix.length),
      );
      sealed[sealed.length - 1] ^= 0x01;
      final String tampered =
          '$ghostCryptLinkPrefix${base64Url.encode(sealed).replaceAll('=', '')}';

      await expectLater(
        decodeGhostCryptLink(
          tampered,
          privateKeyBase64: crypt.privateKeyBase64,
        ),
        throwsA(isA<GhostCryptException>()),
      );
    });

    test('reports a missing private key instead of crashing', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>['https://example.com/sub'],
      });

      await expectLater(
        decodeGhostCryptLink(crypt.link, privateKeyBase64: ''),
        throwsA(
          isA<GhostCryptException>().having(
            (GhostCryptException error) => error.message,
            'message',
            contains('not configured'),
          ),
        ),
      );
    });

    test('rejects a payload without urls', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'name': 'Empty',
      });

      await expectLater(
        decodeGhostCryptLink(
          crypt.link,
          privateKeyBase64: crypt.privateKeyBase64,
        ),
        throwsA(isA<GhostCryptException>()),
      );
    });
  });

  group('ghost://add deep links', () {
    test('accepts a direct link', () {
      expect(
        decodeGhostAddDeepLink('ghost://add/https://example.com/sub'),
        'https://example.com/sub',
      );
    });

    test('accepts an embedded crypt link', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>['https://example.com/sub'],
      });

      expect(decodeGhostAddDeepLink('ghost://add/${crypt.link}'), crypt.link);
    });

    test('accepts a base64/base64url wrapped payload', () async {
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>['https://example.com/sub'],
      });
      for (final String encoded in <String>[
        base64Url.encode(utf8.encode(crypt.link)).replaceAll('=', ''),
        base64.encode(utf8.encode(crypt.link)),
      ]) {
        expect(decodeGhostAddDeepLink('ghost://add/$encoded'), crypt.link);
      }
    });

    test('ignores non-add links', () {
      expect(decodeGhostAddDeepLink('https://example.com/sub'), isNull);
      expect(decodeGhostAddDeepLink('ghost://crypt1/abc'), isNull);
    });
  });

  group('encrypted subscription fail-over', () {
    test('uses the first URL that answers', () async {
      final HttpServer server = await _serveBody('{"outbounds":[]}');
      addTearDown(() async {
        await server.close(force: true);
      });
      final int deadPort = await _closedPort();
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'name': 'Encrypted',
        'urls': <String>[
          'http://127.0.0.1:$deadPort/dead',
          'http://127.0.0.1:${server.port}/sub',
        ],
      });

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        crypt.link,
        identityHeaders: const <String, String>{},
        cryptPrivateKeyBase64: crypt.privateKeyBase64,
      );

      expect(result.body, '{"outbounds":[]}');
      expect(result.suggestedName, 'Encrypted');
    });

    test('throws when every URL fails', () async {
      final int firstPort = await _closedPort();
      final int secondPort = await _closedPort();
      final _TestCrypt crypt = await _makeCrypt(<String, Object?>{
        'urls': <String>[
          'http://127.0.0.1:$firstPort/a',
          'http://127.0.0.1:$secondPort/b',
        ],
      });

      await expectLater(
        fetchSubscriptionInput(
          crypt.link,
          identityHeaders: const <String, String>{},
          cryptPrivateKeyBase64: crypt.privateKeyBase64,
        ),
        throwsA(
          isA<Exception>().having(
            (Exception error) => error.toString(),
            'message',
            contains('No encrypted subscription URL answered'),
          ),
        ),
      );
    });
  });
}
