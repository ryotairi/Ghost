// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// End-to-end tests for crypt-link resolution: key inventory, the four Happ
// RSA variants, the v2RayTun key trial, the crypt5 ChaCha20-Poly1305 scheme
// (legacy + salted layouts), wrapper unwrapping, User-Agent handling, and the
// INCY unsupported branch.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/crypt_links.dart';
import 'package:ghost_proxy/backend/crypto/happ_keys.dart';
import 'package:ghost_proxy/backend/crypto/rsa_pkcs1.dart';

import 'crypto/crypt_test_support.dart';

/// The 36 vendored crypt5 markers, sorted as in the PEM file names.
const List<String> _expectedCrypt5Markers = <String>[
  'asajzqxt',
  'axrtpjmw',
  'buizdcgd',
  'dfkqhuls',
  'esejzqor',
  'fpvausie',
  'gtmqzawm',
  'heqfumdp',
  'hglrrmiq',
  'iiiaoadi',
  'irnejvft',
  'jpxqcmza',
  'kafnafqo',
  'lbrwfdhg',
  'lfokcaun',
  'ncuysekv',
  'nkyoujjr',
  'nzjovqwp',
  'odxznmtg',
  'ogpxkfzn',
  'qahftrxc',
  'qjjfgyqp',
  'qybzmidz',
  'qzmtapkx',
  'rwszkjxn',
  'sbfhcgch',
  'sdfhlytr',
  'stykytdc',
  'vdfzfoff',
  'vkltsnwr',
  'vufaigfy',
  'wirkxlgg',
  'wwivgcvq',
  'yfqsriuo',
  'yiccwpus',
  'ypmtavce',
];

const String _crypt5Marker = 'asajzqxt';

RsaPrivateKey _keyOf(String variant) {
  final String? pem = happCryptKeys[variant];
  if (pem == null) {
    throw ArgumentError('no crypt variant named $variant');
  }
  return parseRsaPrivateKeyPem(pem);
}

RsaPrivateKey _crypt5Key() =>
    parseRsaPrivateKeyPem(happCrypt5Keys[_crypt5Marker]!);

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

/// Deterministic 32-byte ChaCha key for the crypt5 builders.
Uint8List _crypt5ChachaKey([int salt = 0]) {
  final Uint8List key = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    key[i] = (i * 7 + 3 + salt) & 0xff;
  }
  return key;
}

void main() {
  group('bundled key inventory', () {
    test('four happ crypt keys, 36 crypt5 markers, three v2raytun keys', () {
      expect(happCryptKeys.keys.toSet(), <String>{
        'crypt',
        'crypt2',
        'crypt3',
        'crypt4',
      });
      expect(happCrypt5Keys.length, 36);
      expect(happCrypt5Keys.keys.toList()..sort(), _expectedCrypt5Markers);
      for (final String marker in _expectedCrypt5Markers) {
        expect(marker.length, 8, reason: marker);
      }
      expect(v2RayTunKeys.length, 3);
      for (final String pem in v2RayTunKeys) {
        expect(pem, contains('BEGIN PRIVATE KEY'));
      }
    });
  });

  group('happ crypt 2..4 links', () {
    for (final String variant in <String>[
      'crypt',
      'crypt2',
      'crypt3',
      'crypt4',
    ]) {
      test('happ://$variant decrypts the subscription url', () {
        final RsaPrivateKey key = _keyOf(variant);
        final String url = 'https://sub.example/x';
        final String payload = base64.encode(
          encryptPkcs1V15(key, _utf8(url), 42),
        );
        expect(resolveCryptLink('happ://$variant/$payload'), url);
      });
    }

    test('payloads tolerate whitespace and missing base64 padding', () {
      final RsaPrivateKey key = _keyOf('crypt3');
      final String payloadWithPadding = base64.encode(
        encryptPkcs1V15(key, _utf8('https://sub.example/tolerant'), 44),
      );
      final String payload = payloadWithPadding.replaceAll('=', '');
      final String broken =
          '${payload.substring(0, 20)}\n${payload.substring(20)}';
      expect(
        resolveCryptLink('happ://crypt3/$broken'),
        'https://sub.example/tolerant',
      );
    });

    test('encrypting with a different variant key throws', () {
      final RsaPrivateKey otherKey = _keyOf('crypt4');
      final String payload = base64.encode(
        encryptPkcs1V15(otherKey, _utf8('https://sub.example/x'), 45),
      );
      expect(
        () => resolveCryptLink('happ://crypt3/$payload'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('v2raytun crypt links', () {
    test(
      'payload for the second key resolves despite the first being tried first',
      () {
        final RsaPrivateKey second = parseRsaPrivateKeyPem(v2RayTunKeys[1]);
        final String payload = base64.encode(
          encryptPkcs1V15(second, _utf8('https://sub.example/tun'), 46),
        );
        expect(
          resolveCryptLink('v2raytun://crypt/$payload'),
          'https://sub.example/tun',
        );
      },
    );

    test('payload no bundled key can decrypt throws CryptLinkException', () {
      final RsaPrivateKey outsider = _keyOf('crypt');
      final String payload = base64.encode(
        encryptPkcs1V15(outsider, _utf8('https://sub.example/orphan'), 47),
      );
      expect(
        () => resolveCryptLink('v2raytun://crypt/$payload'),
        throwsA(isA<CryptLinkException>()),
      );
    });
  });

  group('happ crypt5 links', () {
    test('markers not in the bundled table throw', () {
      expect(
        () => resolveCryptLink('happ://crypt5/${'a' * 40}'),
        throwsA(isA<CryptLinkException>()),
      );
    });

    test('salted and legacy layouts both resolve to the url', () {
      final RsaPrivateKey key = _crypt5Key();
      const String url = 'https://sub.example/crypt5';
      final String legacy = buildCrypt5Link(
        marker: _crypt5Marker,
        key: key,
        chachaKey: _crypt5ChachaKey(),
        nonce12: 'Crypt5Nonce!',
        url: '$url?layout=legacy',
        salted: false,
      );
      final String salted = buildCrypt5Link(
        marker: _crypt5Marker,
        key: key,
        chachaKey: _crypt5ChachaKey(),
        nonce12: 'Crypt5Nonce!',
        url: '$url?layout=salted',
        salted: true,
      );
      expect(resolveCryptLink(legacy), '$url?layout=legacy');
      expect(resolveCryptLink(salted), '$url?layout=salted');
    });

    test('salted layout with a digit tag falls back past the heuristic', () {
      // body[12] is a digit, so the legacy heuristic fires first and must be
      // retried with the salted layout before resolution succeeds.
      final String link = buildCrypt5Link(
        marker: _crypt5Marker,
        key: _crypt5Key(),
        chachaKey: _crypt5ChachaKey(),
        nonce12: 'Crypt5Nonce!',
        url: 'https://sub.example/crypt5?layout=heuristic',
        salted: true,
        tag2: '42',
      );
      expect(
        resolveCryptLink(link),
        'https://sub.example/crypt5?layout=heuristic',
      );
    });

    test('tampered ChaCha ciphertext throws without leaking plaintext', () {
      final Crypt5Vector vector = buildCrypt5Vector(
        marker: _crypt5Marker,
        key: _crypt5Key(),
        chachaKey: _crypt5ChachaKey(),
        nonce12: 'Crypt5Nonce!',
        url: 'https://sub.example/crypt5?layout=tampered',
        salted: true,
      );
      final int flipAt = vector.urlB64Start + 5;
      final int codeUnit = vector.inner.codeUnitAt(flipAt);
      final String flippedInner = vector.inner.replaceRange(
        flipAt,
        flipAt + 1,
        String.fromCharCode(
          codeUnit >= 0x61 ? codeUnit - 0x20 : codeUnit + 0x20,
        ),
      );
      final String flippedLink =
          'happ://crypt5/${blockPairSwapText(flippedInner)}';
      expect(
        () => resolveCryptLink(flippedLink),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('wrapper unwrapping', () {
    test('happ://add unwraps a percent-encoded crypt3 link', () {
      final String inner =
          'happ://crypt3/${base64.encode(encryptPkcs1V15(_keyOf('crypt3'), _utf8('https://sub.example/cfg'), 51))}';
      expect(
        resolveCryptLink('happ://add/${Uri.encodeComponent(inner)}'),
        'https://sub.example/cfg',
      );
    });

    test('happ://add unwraps a base64-wrapped crypt3 link', () {
      final String inner =
          'happ://crypt3/${base64.encode(encryptPkcs1V15(_keyOf('crypt3'), _utf8('https://sub.example/cfg'), 52))}';
      expect(
        resolveCryptLink('happ://add/${base64.encode(_utf8(inner))}'),
        'https://sub.example/cfg',
      );
    });

    test('v2raytun://import unwraps a base64 https url', () {
      expect(
        resolveCryptLink(
          'v2raytun://import/${base64.encode(_utf8('https://sub.example/vt'))}',
        ),
        'https://sub.example/vt',
      );
    });

    test('v2raytun://add unwraps a percent-encoded https url', () {
      expect(
        resolveCryptLink(
          'v2raytun://add/${Uri.encodeComponent('https://sub.example/vt2')}',
        ),
        'https://sub.example/vt2',
      );
    });

    test('http-wrapped crypt link with one percent level', () {
      final String inner =
          'happ://crypt3/${base64.encode(encryptPkcs1V15(_keyOf('crypt3'), _utf8('https://sub.example/http1'), 53))}';
      final String wrapped = 'https://x/?u=${Uri.encodeComponent(inner)}';
      expect(resolveCryptLink(wrapped), 'https://sub.example/http1');
    });

    test('http-wrapped crypt link with two percent levels', () {
      final String inner =
          'happ://crypt3/${base64.encode(encryptPkcs1V15(_keyOf('crypt3'), _utf8('https://sub.example/http2'), 54))}';
      final String doublyEncoded = Uri.encodeComponent(
        Uri.encodeComponent(inner),
      );
      final String wrapped = 'https://x/?u=$doublyEncoded';
      expect(resolveCryptLink(wrapped), 'https://sub.example/http2');
    });

    test('happ://add with a plain percent-encoded subscription url', () {
      expect(
        resolveCryptLink('happ://add/https%3A%2F%2Fsub.example%2Fcfg'),
        'https://sub.example/cfg',
      );
    });

    test('plain inputs resolve unchanged', () {
      expect(
        resolveCryptLink('https://sub.example/plain'),
        'https://sub.example/plain',
      );
      expect(
        resolveCryptLink('vless://uuid@host:443?type=tcp'),
        'vless://uuid@host:443?type=tcp',
      );
    });
  });

  group('source detection and user agents', () {
    test('cryptSourceOf resolves the outermost scheme across wrappers', () {
      expect(cryptSourceOf('happ://crypt3/AbCd'), CryptSource.happ);
      expect(cryptSourceOf('  happ://crypt2/x'), CryptSource.happ);
      expect(cryptSourceOf('v2raytun://crypt/xyz'), CryptSource.v2RayTun);
      expect(
        cryptSourceOf('happ://add/https%3A%2F%2Fsub.example%2Fcfg'),
        CryptSource.happ,
      );
      expect(
        cryptSourceOf(
          'https://x/?u=${Uri.encodeComponent('happ://crypt3/AbC')}',
        ),
        CryptSource.happ,
      );
      expect(
        cryptSourceOf(
          'https://x/?u=${Uri.encodeComponent('v2raytun://crypt/AbC')}',
        ),
        CryptSource.v2RayTun,
      );
      expect(
        cryptSourceOf('happ://add/https%3A//sub.example/cfg'),
        CryptSource.happ,
      );
      expect(cryptSourceOf('incy://crypt1/abc'), isNull);
      expect(cryptSourceOf('https://sub.example/x'), isNull);
      expect(cryptSourceOf('vless://uuid@host:443'), isNull);
    });

    test('subscriptionHeaders overrides the UA only for crypt links', () {
      const Map<String, String> identity = <String, String>{
        'X-Subscription': 'unit-test',
        'User-Agent': 'ghost/1.0',
      };
      expect(
        subscriptionHeaders(identity, 'happ://crypt3/AbCd')['User-Agent'],
        happUserAgent,
      );
      expect(
        subscriptionHeaders(identity, 'v2raytun://crypt/AbCd')['User-Agent'],
        v2RayTunUserAgent,
      );
      expect(
        subscriptionHeaders(identity, 'https://sub.example/x'),
        identity,
        reason: 'plain input: original headers must be preserved untouched',
      );
      final Map<String, String> overridden = subscriptionHeaders(
        identity,
        'happ://crypt3/AbCd',
      );
      expect(overridden, isNot(same(identity)));
    });

    test('userAgentFor maps both sources', () {
      expect(userAgentFor(CryptSource.happ), happUserAgent);
      expect(userAgentFor(CryptSource.v2RayTun), v2RayTunUserAgent);
    });

    test('isCryptLink detects crypt payloads wrapped in every layer', () {
      expect(isCryptLink('happ://crypt3/AAAA'), isTrue);
      expect(isCryptLink('happ://crypt5/AAAA'), isTrue);
      expect(isCryptLink('v2raytun://crypt/AAAA'), isTrue);
      expect(isCryptLink('incy://crypt1/AAAA'), isTrue);
      expect(
        isCryptLink('happ://add/https%3A%2F%2Fsub.example%2Fcfg'),
        isFalse,
      );
      expect(isCryptLink('https://sub.example/x'), isFalse);
      expect(isCryptLink('vless://uuid@host:443'), isFalse);
    });
  });

  group('resolveSubscriptionInput', () {
    test('plain http(s) input becomes a url without a source', () {
      final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(
        'https://sub.example/x',
      );
      expect(resolved.url, 'https://sub.example/x');
      expect(resolved.content, isNull);
      expect(resolved.source, isNull);
    });

    test('raw config text becomes literal content without a source', () {
      const String config = 'vless://uuid@host:443?type=tcp';
      final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(
        config,
      );
      expect(resolved.url, isNull);
      expect(resolved.content, config);
      expect(resolved.source, isNull);
    });

    test(
      'crypt links resolve to their decrypted url and remember the source',
      () {
        final String payload = base64.encode(
          encryptPkcs1V15(_keyOf('crypt'), _utf8('https://sub.example/rs'), 61),
        );
        final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(
          'happ://crypt/$payload',
        );
        expect(resolved.url, 'https://sub.example/rs');
        expect(resolved.content, isNull);
        expect(resolved.source, CryptSource.happ);
      },
    );

    test('crypt links decrypting to raw text become content', () {
      final String payload = base64.encode(
        encryptPkcs1V15(_keyOf('crypt2'), _utf8('vless://cfg-line'), 62),
      );
      final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(
        'happ://crypt2/$payload',
      );
      expect(resolved.url, isNull);
      expect(resolved.content, 'vless://cfg-line');
      expect(resolved.source, CryptSource.happ);
    });

    test(
      'wrapped plain subscription url resolves to url and keeps the source',
      () {
        final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(
          'happ://add/https%3A%2F%2Fsub.example%2Fcfg',
        );
        expect(resolved.url, 'https://sub.example/cfg');
        expect(resolved.content, isNull);
        expect(resolved.source, CryptSource.happ);
      },
    );
  });

  group('incy links', () {
    test('incy crypt links are rejected with the dedicated exception', () {
      expect(
        () => resolveCryptLink('incy://crypt1/AAAAAAAA'),
        throwsA(
          isA<CryptUnsupportedException>().having(
            (CryptUnsupportedException error) => error.message,
            'message',
            'INCY encrypted links are not supported yet',
          ),
        ),
      );
    });

    test('incy crypt wrapped in incy add is still rejected', () {
      expect(
        () => resolveCryptLink(
          'incy://add/${Uri.encodeComponent('incy://crypt1/AAAAAAAA')}',
        ),
        throwsA(isA<CryptUnsupportedException>()),
      );
    });

    test('incy add and import wrappers still unwrap plain links', () {
      expect(
        resolveCryptLink('incy://add/https%3A%2F%2Fsub.example%2Fincy'),
        'https://sub.example/incy',
      );
      expect(
        resolveCryptLink(
          'incy://import/${base64.encode(_utf8('https://sub.example/incy2'))}',
        ),
        'https://sub.example/incy2',
      );
    });
  });

  test('crypt sources contain no print statements', () {
    const List<String> files = <String>[
      'lib/backend/crypt_links.dart',
      'lib/backend/crypto/happ_keys.dart',
      'lib/backend/crypto/rsa_pkcs1.dart',
      'lib/backend/crypto/chacha20poly1305.dart',
    ];
    for (final String path in files) {
      final String source = File(path).readAsStringSync();
      expect(
        source,
        isNot(contains('print(')),
        reason: '$path must never print, decrypted values included',
      );
      expect(
        source,
        isNot(contains('debugPrint')),
        reason: '$path must never print, decrypted values included',
      );
    }
  });
}
