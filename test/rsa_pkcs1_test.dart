// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Tests for the dependency-free RSA PKCS#1 v1.5 decoder against all bundled
// Happ and v2RayTun PEM keys: parsing, single- and multi-block round-trips,
// wrong-key detection, and malformed-PEM rejection.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/crypto/happ_keys.dart';
import 'package:ghost_proxy/backend/crypto/rsa_pkcs1.dart';

import 'crypto/crypt_test_support.dart';

RsaPrivateKey _parse(String pem) => parseRsaPrivateKeyPem(pem);

/// name -> [RsaPrivateKey] for every bundled key, in inventory order.
final Map<String, RsaPrivateKey> _bundledKeys = <String, RsaPrivateKey>{
  for (final MapEntry<String, String> entry in happCryptKeys.entries)
    entry.key: _parse(entry.value),
  for (var i = 0; i < v2RayTunKeys.length; i++)
    'v2raytun_$i': _parse(v2RayTunKeys[i]),
};

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

String _repeated(int length, String unit) {
  var out = '';
  while (out.length < length) {
    out += unit;
  }
  return out.substring(0, length);
}

void main() {
  group('parsing bundled PEM keys', () {
    test('all four happ crypt keys parse with the expected block sizes', () {
      expect(_bundledKeys['crypt']!.byteLength, 128);
      expect(_bundledKeys['crypt2']!.byteLength, 512);
      expect(_bundledKeys['crypt3']!.byteLength, 512);
      expect(_bundledKeys['crypt4']!.byteLength, 512);
      for (final RsaPrivateKey key in _bundledKeys.values) {
        expect(key.modulus, greaterThan(BigInt.zero));
        expect(key.publicExponent, greaterThan(BigInt.zero));
        expect(key.privateExponent, greaterThan(BigInt.zero));
      }
    });

    test('all three v2raytun keys parse with RSA-4096 block size', () {
      expect(v2RayTunKeys.length, 3);
      for (final String pem in v2RayTunKeys) {
        expect(_parse(pem).byteLength, 512);
      }
    });

    test('base64 body tolerates whitespace and missing padding', () {
      const String begin = '-----BEGIN PRIVATE KEY-----';
      const String end = '-----END PRIVATE KEY-----';
      final String original = happCryptKeys['crypt']!;
      final int bodyStart = original.indexOf(begin) + begin.length;
      final int bodyEnd = original.indexOf(end, bodyStart);
      final String body = original
          .substring(bodyStart, bodyEnd)
          .replaceAll('=', '')
          .replaceAll('\n', '');
      final String relinedBody = body.replaceAllMapped(
        RegExp('.{20}'),
        (Match match) => '${match.group(0)}\r\n',
      );
      final String relined = '$begin\r\n$relinedBody$end\n';
      final RsaPrivateKey reference = _parse(original);
      expect(
        _parse(relined).modulus,
        reference.modulus,
        reason: 'CRLF-whitespace bodies without padding must still parse',
      );
    });

    test('PKCS#1 PEM variant parses to the identical key', () {
      final RsaPrivateKey fromPkcs8 = _parse(happCryptKeys['crypt']!);
      final RsaPrivateKey fromPkcs1 = _parse(toPkcs1Pem(fromPkcs8));
      expect(fromPkcs1.modulus, fromPkcs8.modulus);
      expect(fromPkcs1.publicExponent, fromPkcs8.publicExponent);
      expect(fromPkcs1.privateExponent, fromPkcs8.privateExponent);
      expect(fromPkcs1.byteLength, fromPkcs8.byteLength);
    });
  });

  group('encrypt/decrypt round-trips', () {
    test('single block round-trip for every bundled key', () {
      _bundledKeys.forEach((String name, RsaPrivateKey key) {
        final Uint8List message = _utf8('https://sub.example/$name/single');
        final Uint8List ciphertext = encryptPkcs1V15(
          key,
          message,
          100 + name.length,
        );
        expect(ciphertext.length, key.byteLength, reason: name);
        expect(rsaDecryptPkcs1V15(key, ciphertext), message, reason: name);
      });
    });

    test('multi-block round-trip for every bundled key', () {
      _bundledKeys.forEach((String name, RsaPrivateKey key) {
        final Uint8List message = _utf8(_repeated(800, 'abcdefgh'));
        final Uint8List ciphertext = encryptPkcs1V15Blocks(
          key,
          message,
          200 + name.length,
        );
        expect(ciphertext.length % key.byteLength, 0, reason: name);
        expect(
          ciphertext.length,
          greaterThan(key.byteLength),
          reason: 'expected more than one block for $name',
        );
        expect(
          rsaDecryptPkcs1V15Blocks(key, ciphertext),
          message,
          reason: name,
        );
      });
    });

    test('blocks helper rejects lengths that are not positive multiples', () {
      final RsaPrivateKey key = _bundledKeys['crypt']!;
      expect(
        () => rsaDecryptPkcs1V15Blocks(key, Uint8List(64)),
        throwsFormatException,
      );
      expect(
        () => rsaDecryptPkcs1V15Blocks(key, Uint8List(0)),
        throwsFormatException,
      );
    });
  });

  group('wrong key and malformed input detection', () {
    test('decrypting with a different key reports bad padding', () {
      final RsaPrivateKey encryptingKey = _bundledKeys['crypt4']!;
      final RsaPrivateKey wrongKey = _bundledKeys['crypt3']!;
      final Uint8List ciphertext = encryptPkcs1V15(
        encryptingKey,
        _utf8('https://sub.example/wrong'),
        77,
      );
      expect(
        () => rsaDecryptPkcs1V15(wrongKey, ciphertext),
        throwsFormatException,
      );
      expect(
        () => rsaDecryptPkcs1V15Blocks(wrongKey, ciphertext),
        throwsFormatException,
      );
    });

    test('ciphertext of at least the modulus size is rejected', () {
      final RsaPrivateKey key = _bundledKeys['crypt']!;
      final Uint8List allOnes = Uint8List.fromList(
        List<int>.filled(key.byteLength, 0xff),
      );
      expect(() => rsaDecryptPkcs1V15(key, allOnes), throwsFormatException);
      expect(
        () => rsaDecryptPkcs1V15(key, Uint8List(0)),
        throwsFormatException,
      );
    });

    test('garbage PEM armour is rejected', () {
      expect(() => _parse(''), throwsFormatException);
      expect(() => _parse('not a pem at all'), throwsFormatException);
      expect(
        () => _parse(
          '-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----',
        ),
        throwsFormatException,
      );
    });

    test('broken armour bodies are rejected', () {
      const String armour = '-----BEGIN PRIVATE KEY-----';
      expect(
        () => _parse('$armour\nAAAA\n-----END PRIVATE KEY-----'),
        throwsFormatException,
      );
      expect(
        () => _parse('$armour\nAA==\n-----END PRIVATE KEY-----'),
        throwsFormatException,
      );
      expect(
        () => _parse('$armour\n-----END PRIVATE KEY-----'),
        throwsFormatException,
      );
      // Truncated real key body: valid base64, incomplete DER.
      final String truncated = happCryptKeys['crypt3']!
          .split('\n')
          .take(12)
          .join('\n');
      expect(() => _parse(truncated), throwsFormatException);
    });
  });
}
