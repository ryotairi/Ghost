// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the Ghost sealed-box crypto
// (lib/backend/ghost_subscription_crypto.dart) that mirrors the sibling
// server's lib/crypto.js protocol (X25519 + HKDF-SHA256(empty salt, info
// "ghost-subscription-v1") + ChaCha20-Poly1305; wire layout: ephemeral raw
// public key || 12-byte nonce || ciphertext || 16-byte tag; lowercase hex
// on the wire; >= 60 decoded bytes).
//
// Coverage: round-trips for empty/UTF-8/large payloads, fresh randomness
// (two seals of the same plaintext differ; nonces/ephemeral keys differ),
// wrong-recipient/tampered/malformed rejection (bad hex: odd length,
// non-hex characters, empty; short boxes; flipped ciphertext bytes),
// the production public key decoding to exactly 32 bytes, and ONE fixed
// cross-language vector: the box was sealed by the sibling Node
// implementation (lib/crypto.js) around a UTF-8 plaintext with a
// disposable TEST key pair whose raw material is copied here as
// constants; the Dart side must open it. No network, no Node at runtime.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:ghost_proxy/backend/ghost_subscription_crypto.dart';
import 'package:ghost_proxy/backend/whitelist_subscription_fetcher.dart';

/// The cross-language vector generated once with a disposable TEST key
/// (NOT production material): the sibling server's lib/crypto.js sealed
/// this plaintext to the test public key.
const kNodeCrossLanguageVector = <String, String>{
  // utf8 of the sealed plaintext:
  // {"status":200,"body":"ok","headers":{"profile-title":"Cross vector éü"}}
  'plaintext': '{"status":200,"body":"ok","headers":{"profile-title":"Cross vector éü"}}',
  'rawPrivateHex':
      '60ec16455084c8440a6998656d050c21df1e265f07ba1abb89c4b8358ae46b78',
  'rawPublicHex':
      '8ad32b27c30f4e0977d635c52074d44a76140a7395e2235d1d1bda06e3060c60',
  'sealedHex':
      '0443859c76e256286a03238d005bb097eb1fa78d236a5eb3acca88d3f5b0f7204'
      '3cc29b7e01280a1917ffd3dcc9625179e6bd7d3ff1a39b31f604af8c1a76e18bc8'
      'd3ca065bec7b120cf4263db625f4bee9feb412724252145d70096b1a7e0358ff04'
      '31269c76491f086cf2e30f819682a1bb24fe00bafca1c594e5db5316ba087bdc1e'
      'a4539',
};

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

/// Builds a deterministic, cryptographically valid FORGED sealed box - the
/// exact shape an attacker can produce WITHOUT the recipient private key.
/// A 32-byte all-zero (RFC 7748 low-order) ephemeral public key makes the
/// X25519 shared secret the all-zero string for EVERY recipient private
/// key, so the attacker can derive the same HKDF-SHA256 key and seal any
/// plaintext. The nonce is fixed for determinism; only the all-zero
/// shared-secret guard in [openGhostBox] rejects this box.
Future<Uint8List> forgeAllZeroSharedSecretGhostBox(List<int> plaintext) async {
  final SecretKey key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32)
      .deriveKey(
        // The all-zero X25519 output the recipient computes too.
        secretKey: SecretKey(List<int>.filled(32, 0)),
        nonce: const <int>[],
        info: utf8.encode(ghostSubscriptionHkdfInfo),
      );
  final SecretBox box = await Chacha20.poly1305Aead().encrypt(
    plaintext,
    secretKey: key,
    nonce: Uint8List.fromList(List<int>.generate(12, (int index) => index)),
    aad: const <int>[],
  );
  return Uint8List.fromList(<int>[
    ...Uint8List(32), // all-zero low-order ephemeral public key
    ...box.nonce,
    ...box.cipherText,
    ...box.mac.bytes,
  ]);
}

void main() {
  group('production key', () {
    test('the production public key base64 decodes to exactly 32 bytes', () {
      final Uint8List raw = Uint8List.fromList(
        base64.decode(ghostSubscriptionServerPublicKeyBase64),
      );
      expect(raw, hasLength(32));
      final SimplePublicKey imported = importGhostRawPublicKey(raw);
      expect(imported.type, KeyPairType.x25519);
      // Round-trips raw export.
      expect(
        bytesToLowercaseHex(ghostRawPublicKeyOf(imported)),
        bytesToLowercaseHex(raw),
      );
    });

    test('importing a non-32-byte key is rejected', () {
      expect(
        () => importGhostRawPublicKey(Uint8List.fromList(<int>[1])),
        throwsArgumentError,
      );
      expect(
        () => importGhostRawPublicKey(
          Uint8List.fromList(List<int>.filled(31, 1)),
        ),
        throwsArgumentError,
      );
      expect(
        () => importGhostRawPublicKey(
          Uint8List.fromList(List<int>.filled(33, 1)),
        ),
        throwsArgumentError,
      );
    });
  });

  group('hex codec', () {
    test('lowercase encoding and strict decode round-trip', () {
      expect(bytesToLowercaseHex(<int>[0x00, 0x0f, 0xff]), '000fff');
      final Uint8List decoded = decodeGhostHex('000fff');
      expect(decoded, <int>[0x00, 0x0f, 0xff]);
    });

    test('decode accepts lowercase and uppercase and surrounding blanks', () {
      expect(decodeGhostHex('AbCd'), <int>[0xab, 0xcd]);
      expect(decodeGhostHex('  FF00 '), <int>[0xff, 0x00]);
    });

    test('decode rejects odd length, non-hex characters and empty', () {
      expect(() => decodeGhostHex('abc'), throwsFormatException);
      expect(() => decodeGhostHex(''), throwsFormatException);
      expect(() => decodeGhostHex('0g'), throwsFormatException);
      expect(() => decodeGhostHex('zz'), throwsFormatException);
      expect(() => decodeGhostHex('0x1'), throwsFormatException);
    });
  });

  group('sealed box round-trips', () {
    test('empty payload round-trips (minimum length 60)', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final Uint8List sealed = await sealGhostBox(
        const <int>[],
        pair.publicKey,
      );
      // 32 ephemeral + 12 nonce + 16 tag.
      expect(sealed, hasLength(60));
      final Uint8List opened = await openGhostBox(sealed, pair.keyPair);
      expect(opened, isEmpty);
    });

    test('UTF-8 payload round-trips', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final String text = 'ghost-subscription-v1 // русский текст éü漢字';
      final Uint8List sealed = await sealGhostBox(_utf8(text), pair.publicKey);
      expect(utf8.decode(await openGhostBox(sealed, pair.keyPair)), text);
    });

    test('large payload round-trips', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final String text = String.fromCharCodes(
        List<int>.generate(10000, (int i) => 32 + (i % 95)),
      );
      final Uint8List sealed = await sealGhostBox(_utf8(text), pair.publicKey);
      expect(sealed.length, 60 + text.length);
      expect(utf8.decode(await openGhostBox(sealed, pair.keyPair)), text);
    });

    test(
      'sealGhostBoxHex emits lowercase hex that openGhostBoxHex opens',
      () async {
        final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
        final String hex = await sealGhostBoxHex(
          _utf8('payload'),
          pair.publicKey,
        );
        expect(RegExp(r'^[0-9a-f]+$').hasMatch(hex), isTrue);
        // The wire layout: 64 hex chars for the ephemeral key + 24 for the
        // nonce + 2 per plaintext byte + 32 for the tag.
        expect(hex.length, 64 + 24 + 2 * 'payload'.length + 32);
        expect(
          utf8.decode(await openGhostBoxHex(hex, pair.keyPair)),
          'payload',
        );
      },
    );

    test('decoding a sealed box tolerates uppercase hex', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final String hex = bytesToLowercaseHex(
        await sealGhostBox(_utf8('X'), pair.publicKey),
      );
      final Uint8List opened = await openGhostBoxHex(
        hex.toUpperCase(),
        pair.keyPair,
      );
      expect(utf8.decode(opened), 'X');
    });
  });

  group('freshness', () {
    test(
      'two seals of the same plaintext differ (ephemeral + nonce)',
      () async {
        final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
        final Uint8List first = await sealGhostBox(
          _utf8('same'),
          pair.publicKey,
        );
        final Uint8List second = await sealGhostBox(
          _utf8('same'),
          pair.publicKey,
        );
        expect(bytesToLowercaseHex(first), isNot(bytesToLowercaseHex(second)));
      },
    );

    test('fresh request key pairs have fresh public keys', () async {
      final GhostRequestKeyPair first = await generateGhostRequestKeyPair();
      final GhostRequestKeyPair second = await generateGhostRequestKeyPair();
      expect(
        bytesToLowercaseHex(ghostRawPublicKeyOf(first.publicKey)),
        isNot(bytesToLowercaseHex(ghostRawPublicKeyOf(second.publicKey))),
      );
    });
  });

  group('rejections', () {
    test('wrong recipient key fails authentication', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final GhostRequestKeyPair other = await generateGhostRequestKeyPair();
      final Uint8List sealed = await sealGhostBox(
        _utf8('secret'),
        pair.publicKey,
      );
      await expectLater(
        openGhostBox(sealed, other.keyPair),
        throwsFormatException,
      );
    });

    test('a tampered ciphertext byte fails authentication', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final Uint8List sealed = await sealGhostBox(
        _utf8('tamper target'),
        pair.publicKey,
      );
      final Uint8List broken = Uint8List.fromList(sealed);
      // Flip the first ciphertext byte (after the 44-byte header).
      broken[44] ^= 0x01;
      await expectLater(
        openGhostBox(broken, pair.keyPair),
        throwsFormatException,
      );
    });

    test('a tampered auth tag fails authentication', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final Uint8List sealed = await sealGhostBox(
        _utf8('tag target'),
        pair.publicKey,
      );
      final Uint8List broken = Uint8List.fromList(sealed);
      broken[sealed.length - 1] ^= 0x80;
      await expectLater(
        openGhostBox(broken, pair.keyPair),
        throwsFormatException,
      );
    });

    test('boxes shorter than 60 bytes are rejected', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      final Uint8List sealed = await sealGhostBox(
        _utf8('truncate'),
        pair.publicKey,
      );
      await expectLater(
        openGhostBox(sealed.sublist(0, sealed.length - 1), pair.keyPair),
        throwsFormatException,
      );
    });

    test('malformed hex never reaches the crypto layer', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      await expectLater(
        openGhostBoxHex('abc', pair.keyPair),
        throwsFormatException,
      );
      await expectLater(
        openGhostBoxHex('', pair.keyPair),
        throwsFormatException,
      );
      await expectLater(
        openGhostBoxHex('<html>not hex</html>', pair.keyPair),
        throwsFormatException,
      );
    });

    test('junk hex of any length throws before any crypto work', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      // Odd counts, wrong characters, empty input - all rejected by the
      // strict hex decoder.
      await expectLater(
        openGhostBoxHex('0' * 59, pair.keyPair),
        throwsFormatException,
      );
      await expectLater(
        openGhostBoxHex('0' * 121, pair.keyPair),
        throwsFormatException,
      );
    });
  });

  group('degenerate shared secret (forgery) rejection', () {
    test('an all-zero X25519 shared secret is rejected before HKDF', () async {
      final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
      // Premise: the recipient derives the all-zero shared secret from the
      // all-zero ephemeral public key, so an attacker derives the same
      // HKDF key without ever knowing the recipient private key.
      final SecretKey victimShared = await X25519().sharedSecretKey(
        keyPair: pair.keyPair,
        remotePublicKey: importGhostRawPublicKey(Uint8List(32)),
      );
      expect(await victimShared.extractBytes(), everyElement(0));

      const String forgedPlaintext = '{"status":200,"body":"forged"}';
      final Uint8List forged = await forgeAllZeroSharedSecretGhostBox(
        _utf8(forgedPlaintext),
      );
      // Structurally a perfectly valid sealed box (32 + 12 + N + 16).
      expect(forged, hasLength(44 + forgedPlaintext.length + 16));
      expect(forged.sublist(0, 32), everyElement(0));

      await expectLater(
        openGhostBox(forged, pair.keyPair),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('all zero'),
          ),
        ),
      );
      await expectLater(
        openGhostBoxHex(bytesToLowercaseHex(forged), pair.keyPair),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('cross-language vector (Node lib/crypto.js -> Dart)', () {
    test(
      'Dart opens a box sealed by the sibling Node implementation',
      () async {
        final Uint8List seed = decodeGhostHex(
          kNodeCrossLanguageVector['rawPrivateHex']!,
        );
        final SimplePublicKey testPublic = importGhostRawPublicKey(
          decodeGhostHex(kNodeCrossLanguageVector['rawPublicHex']!),
        );
        // The rebuilt key pair from the raw private scalar must reproduce
        // the test public key.
        final SimpleKeyPair pair = await ghostKeyPairFromSeed(
          seed,
          publicKey: testPublic,
        );
        final Uint8List opened = await openGhostBoxHex(
          kNodeCrossLanguageVector['sealedHex']!,
          pair,
        );
        expect(utf8.decode(opened), kNodeCrossLanguageVector['plaintext']);
      },
    );

    test('Dart-sealed boxes carry the Node-compatible wire layout', () async {
      // Dart seals to the TEST public key; the layout is checked
      // structurally here (32-byte ephemeral header + 12-byte nonce +
      // one ciphertext byte per plaintext byte + 16-byte tag), and the
      // byte-level compatibility with the Node implementation is proven
      // by the fixed vector above.
      final SimplePublicKey testPublic = importGhostRawPublicKey(
        decodeGhostHex(kNodeCrossLanguageVector['rawPublicHex']!),
      );
      final Uint8List sealed = await sealGhostBox(
        _utf8('layout probe'),
        testPublic,
      );
      expect(sealed.length, 44 + 'layout probe'.length + 16);
    });
  });
}
