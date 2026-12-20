// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// RFC 8439 conformance tests for the dependency-free ChaCha20-Poly1305
// implementation: block function (2.3.2), Poly1305 (2.5.2), AEAD (2.8.2),
// plus round-trips and tampering checks.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/crypto/chacha20poly1305.dart';

/// Parses hex with spaces/colons removed.
List<int> _hex(String input) {
  final String clean = input.replaceAll(RegExp(r'[\s:]'), '');
  if (clean.length.isOdd) {
    throw ArgumentError('odd hex length');
  }
  return <int>[
    for (var i = 0; i < clean.length; i += 2)
      int.parse(clean.substring(i, i + 2), radix: 16),
  ];
}

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

void main() {
  group('RFC 8439 2.3.2 - ChaCha20 block function', () {
    // Key 00..1f, nonce 00:00:00:09:00:00:00:4a:00:00:00:00, block count 1.
    const String expected =
        '10 f1 e7 e4 d1 3b 59 15 50 0f dd 1f a3 20 71 c4 '
        'c7 d1 f4 c7 33 c0 68 03 04 22 aa 9a c3 d4 6c 4e '
        'd2 82 64 46 07 9f aa 09 14 c2 d7 05 d9 8b 02 a2 '
        'b5 12 9c d1 de 16 4e b9 cb d0 83 e8 a2 50 3c 4e';

    test('matches the serialized 64-byte block', () {
      final Uint8List key = _bytes(
        _hex(
          '00 01 02 03 04 05 06 07 08 09 0a 0b 0c 0d 0e 0f '
          '10 11 12 13 14 15 16 17 18 19 1a 1b 1c 1d 1e 1f',
        ),
      );
      final Uint8List nonce = _bytes(
        _hex('00 00 00 09 00 00 00 4a 00 00 00 00'),
      );
      final List<int> block = chacha20Block(key: key, nonce: nonce, counter: 1);
      expect(block, _hex(expected));
    });

    test('rejects bad key, nonce, and counter', () {
      final Uint8List nonce = _bytes(
        _hex('00 00 00 09 00 00 00 4a 00 00 00 00'),
      );
      final Uint8List key = Uint8List(32);
      expect(
        () => chacha20Block(key: key, nonce: nonce, counter: -1),
        throwsFormatException,
      );
      expect(
        () => chacha20Block(key: key, nonce: nonce, counter: 1 << 32),
        throwsFormatException,
      );
      expect(
        () => chacha20Block(key: Uint8List(31), nonce: nonce, counter: 1),
        throwsFormatException,
      );
      expect(
        () => chacha20Block(key: key, nonce: Uint8List(11), counter: 1),
        throwsFormatException,
      );
    });
  });

  group('RFC 8439 2.5.2 - Poly1305', () {
    test('matches the tag for the sample message', () {
      final Uint8List key = _bytes(
        _hex(
          '85 d6 be 78 57 55 6d 33 7f 44 52 fe 42 d5 06 a8 '
          '01 03 80 8a fb 0d b2 fd 4a bf f6 af 41 49 f5 1b',
        ),
      );
      final Uint8List message = Uint8List.fromList(
        utf8.encode('Cryptographic Forum Research Group'),
      );
      expect(
        poly1305(key, message),
        _hex('a8 06 1d c1 30 51 36 c6 c2 2b 8b af 0c 01 27 a9'),
      );
    });

    test('empty message authenticates to just s', () {
      final Uint8List key = _bytes(
        _hex(
          '85 d6 be 78 57 55 6d 33 7f 44 52 fe 42 d5 06 a8 '
          '01 03 80 8a fb 0d b2 fd 4a bf f6 af 41 49 f5 1b',
        ),
      );
      expect(
        poly1305(key, <int>[]),
        _hex('01 03 80 8a fb 0d b2 fd 4a bf f6 af 41 49 f5 1b'),
      );
      expect(() => poly1305(Uint8List(31), <int>[]), throwsFormatException);
    });
  });

  group('RFC 8439 2.8.2 - AEAD_CHACHA20_POLY1305', () {
    final Uint8List key = _bytes(
      _hex(
        '80 81 82 83 84 85 86 87 88 89 8a 8b 8c 8d 8e 8f '
        '90 91 92 93 94 95 96 97 98 99 9a 9b 9c 9d 9e 9f',
      ),
    );
    // 32-bit fixed-common part 07 00 00 00 followed by IV 40..47.
    final Uint8List nonce = _bytes(_hex('07 00 00 00 40 41 42 43 44 45 46 47'));
    final Uint8List aad = _bytes(_hex('50 51 52 53 c0 c1 c2 c3 c4 c5 c6 c7'));
    final Uint8List plaintext = Uint8List.fromList(
      utf8.encode(
        "Ladies and Gentlemen of the class of '99: If I could offer you only "
        'one tip for the future, sunscreen would be it.',
      ),
    );
    const String ciphertextHex =
        'd3 1a 8d 34 64 8e 60 db 7b 86 af bc 53 ef 7e c2 '
        'a4 ad ed 51 29 6e 08 fe a9 e2 b5 a7 36 ee 62 d6 '
        '3d be a4 5e 8c a9 67 12 82 fa fb 69 da 92 72 8b '
        '1a 71 de 0a 9e 06 0b 29 05 d6 a5 b6 7e cd 3b 36 '
        '92 dd bd 7f 2d 77 8b 8c 98 03 ae e3 28 09 1b 58 '
        'fa b3 24 e4 fa d6 75 94 55 85 80 8b 48 31 d7 bc '
        '3f f4 de f0 8e 4b 7a 9d e5 76 d2 65 86 ce c6 4b '
        '61 16';
    const String tagHex = '1a e1 0b 59 4f 09 e2 6a 7e 90 2e cb d0 60 06 91';

    test('encrypt reproduces the RFC ciphertext and tag', () {
      expect(
        chacha20Poly1305Encrypt(
          key: key,
          nonce: nonce,
          plaintext: plaintext,
          aad: aad,
        ),
        _hex('$ciphertextHex $tagHex'),
      );
    });

    test('decrypt recovers the RFC plaintext', () {
      expect(
        chacha20Poly1305Decrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: _bytes(_hex('$ciphertextHex $tagHex')),
          aad: aad,
        ),
        plaintext,
      );
    });

    test('wrong plaintext byte in the stored vector fails authentication', () {
      final Uint8List tampered = _bytes(_hex('$ciphertextHex $tagHex'));
      tampered[50] ^= 0x01;
      expect(
        () => chacha20Poly1305Decrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: tampered,
          aad: aad,
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            'authentication failed',
          ),
        ),
      );
    });
  });

  group('round-trip and rejection', () {
    final Random random = Random(2026);
    final List<int> plaintextLengths = <int>[
      0,
      1,
      16,
      20,
      63,
      64,
      65,
      200,
      1024,
    ];
    final List<int> aadLengths = <int>[0, 12, 16, 100];

    Uint8List seeded(int length, [int salt = 0]) {
      final Uint8List out = Uint8List(length);
      for (var i = 0; i < length; i++) {
        out[i] = ((random.nextInt(256) + salt) & 0xff);
      }
      return out;
    }

    test('encrypt/decrypt round-trips across block and padding edges', () {
      for (final int plaintextLength in plaintextLengths) {
        for (final int aadLength in aadLengths) {
          final Uint8List key = seeded(32, 1);
          final Uint8List nonce = seeded(12, 2);
          final Uint8List aad = seeded(aadLength, 3);
          final Uint8List plain = seeded(plaintextLength, 4);
          final Uint8List cipherAndTag = chacha20Poly1305Encrypt(
            key: key,
            nonce: nonce,
            plaintext: plain,
            aad: aad,
          );
          expect(cipherAndTag.length, plaintextLength + 16);
          expect(
            chacha20Poly1305Decrypt(
              key: key,
              nonce: nonce,
              ciphertextAndTag: cipherAndTag,
              aad: aad,
            ),
            plain,
          );
        }
      }
    });

    test('empty plaintext with empty AAD emits only the tag', () {
      final Uint8List key = seeded(32);
      final Uint8List nonce = seeded(12);
      final Uint8List result = chacha20Poly1305Encrypt(
        key: key,
        nonce: nonce,
        plaintext: Uint8List(0),
        aad: Uint8List(0),
      );
      expect(result.length, 16);
      expect(
        chacha20Poly1305Decrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: result,
          aad: Uint8List(0),
        ),
        Uint8List(0),
      );
    });

    test('tampered tag is rejected with a constant failure message', () {
      final Uint8List key = seeded(32);
      final Uint8List nonce = seeded(12);
      final Uint8List cipherAndTag = chacha20Poly1305Encrypt(
        key: key,
        nonce: nonce,
        plaintext: seeded(31),
      );
      for (final int index in <int>[0, 10, cipherAndTag.length - 1]) {
        final Uint8List tampered = Uint8List.fromList(
          List<int>.of(cipherAndTag),
        );
        tampered[index] ^= 0x80;
        expect(
          () => chacha20Poly1305Decrypt(
            key: key,
            nonce: nonce,
            ciphertextAndTag: tampered,
          ),
          throwsA(
            isA<FormatException>().having(
              (FormatException error) => error.message,
              'message',
              'authentication failed',
            ),
          ),
        );
      }
    });

    test('wrong key or flipped ciphertext byte is rejected', () {
      final Uint8List key = seeded(32);
      final Uint8List nonce = seeded(12);
      final Uint8List cipherAndTag = chacha20Poly1305Encrypt(
        key: key,
        nonce: nonce,
        plaintext: seeded(40),
      );
      final Uint8List otherKey = seeded(32, 9);
      expect(
        () => chacha20Poly1305Decrypt(
          key: otherKey,
          nonce: nonce,
          ciphertextAndTag: cipherAndTag,
        ),
        throwsFormatException,
      );
      final Uint8List flipped = Uint8List.fromList(List<int>.of(cipherAndTag));
      flipped[5] ^= 0x10;
      expect(
        () => chacha20Poly1305Decrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: flipped,
        ),
        throwsFormatException,
      );
    });

    test('parameter and length validation', () {
      final Uint8List key = seeded(32);
      final Uint8List nonce = seeded(12);
      expect(
        () => chacha20Poly1305Decrypt(
          key: Uint8List(31),
          nonce: nonce,
          ciphertextAndTag: Uint8List(20),
        ),
        throwsFormatException,
      );
      expect(
        () => chacha20Poly1305Decrypt(
          key: key,
          nonce: Uint8List(11),
          ciphertextAndTag: Uint8List(20),
        ),
        throwsFormatException,
      );
      expect(
        () => chacha20Poly1305Decrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: Uint8List(15),
        ),
        throwsFormatException,
      );
      expect(
        () => chacha20Poly1305Encrypt(
          key: key,
          nonce: nonce,
          plaintext: Uint8List(0),
          aad: Uint8List(4),
        ),
        returnsNormally,
      );
    });
  });
}
