// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:ghost_proxy/backend/crypto/chacha20poly1305.dart';
import 'package:ghost_proxy/backend/crypto/rsa_pkcs1.dart';

/// Test-only builders for crypt vectors: PKCS#1 v1.5 encryption (deriving the
/// public key from the parsed private half), a minimal DER encoder used to
/// rebuild a PKCS#1 PEM from a parsed key, and a Happ crypt5 payload builder
/// that produces both the legacy and salted wire layouts.
///
/// Nothing here runs in the app; it only exists so the crypt-link tests can
/// construct fresh, fully deterministic decryptable payloads.

/// Encrypts [message] as a single RSA PKCS#1 v1.5 type 2 block under the
/// public half of [privateKey]. The padding bytes come from a seeded
/// [Random], so every produced ciphertext is reproducible.
///
/// EM layout: `0x00 || 0x02 || PS(non-zero) || 0x00 || message`.
Uint8List encryptPkcs1V15(
  RsaPrivateKey privateKey,
  Uint8List message,
  int seed,
) {
  final int blockLength = privateKey.byteLength;
  final int paddingLength = blockLength - 3 - message.length;
  if (paddingLength < 8) {
    throw ArgumentError('message does not fit a single PKCS#1 v1.5 block');
  }
  final Random random = Random(seed);
  final Uint8List em = Uint8List(blockLength);
  em[0] = 0x00;
  em[1] = 0x02;
  for (var i = 0; i < paddingLength; i++) {
    em[2 + i] = random.nextInt(255) + 1; // PS bytes must be non-zero
  }
  em[2 + paddingLength] = 0x00;
  em.setAll(3 + paddingLength, message);
  final BigInt cipher = _bigEndianBytesToBigInt(em)
      .modPow(privateKey.publicExponent, privateKey.modulus);
  return _bigIntToFixedBytes(cipher, blockLength);
}

/// Splits [message] into per-block chunks (at most `block size - 11` bytes
/// each) and encrypts each chunk with its own deterministic padding.
Uint8List encryptPkcs1V15Blocks(
  RsaPrivateKey privateKey,
  Uint8List message,
  int seed,
) {
  final int blockLength = privateKey.byteLength;
  final int capacity = blockLength - 11;
  final BytesBuilder ciphertext = BytesBuilder(copy: false);
  for (var offset = 0; offset < message.length; offset += capacity) {
    final int end = (offset + capacity > message.length)
        ? message.length
        : offset + capacity;
    ciphertext.add(
      encryptPkcs1V15(
        privateKey,
        Uint8List.sublistView(message, offset, end),
        seed + (offset ~/ capacity),
      ),
    );
  }
  return ciphertext.toBytes();
}

/// Rebuilds a `BEGIN RSA PRIVATE KEY` (PKCS#1) PEM around n/e/d of [key]
/// (the CRT components are dummies; the parser ignores them), so the PKCS#1
/// parse branch can be tested without shipping additional key material.
String toPkcs1Pem(RsaPrivateKey key) {
  final Uint8List der = _derSequence(<Uint8List>[
    _derInteger(BigInt.zero),
    _derInteger(key.modulus),
    _derInteger(key.publicExponent),
    _derInteger(key.privateExponent),
    _derInteger(BigInt.from(3)),
    _derInteger(BigInt.from(3)),
    _derInteger(BigInt.from(5)),
    _derInteger(BigInt.from(9)),
    _derInteger(BigInt.from(17)),
  ]);
  final String base64Text = base64.encode(der);
  final List<String> lines = <String>[];
  for (var i = 0; i < base64Text.length; i += 64) {
    lines.add(base64Text.substring(i, min(i + 64, base64Text.length)));
  }
  return '-----BEGIN RSA PRIVATE KEY-----\n${lines.join('\n')}\n-----END RSA PRIVATE KEY-----\n';
}

/// The crypt5 character swap (`"abcd" -> "badc"`); same as the app-side
/// [crypt_links] helper, mirrored here for building payloads.
String swapPairsText(String input) {
  final StringBuffer buffer = StringBuffer();
  for (var index = 0; index < input.length; index += 2) {
    if (index + 1 < input.length) {
      buffer.write(input[index + 1]);
      buffer.write(input[index]);
    } else {
      buffer.write(input[index]);
    }
  }
  return buffer.toString();
}

/// The crypt5 block swap (`[c0 c1 c2 c3] -> [c2 c3 c0 c1]`, remainder left
/// alone); an involution, so builder and decryptor can share it.
String blockPairSwapText(String input) {
  final StringBuffer buffer = StringBuffer();
  var index = 0;
  for (; index + 4 <= input.length; index += 4) {
    buffer.write(input.substring(index + 2, index + 4));
    buffer.write(input.substring(index, index + 2));
  }
  buffer.write(input.substring(index));
  return buffer.toString();
}

/// Builds a complete Happ crypt5 vector for the requested layout.
///
/// The returned record exposes the pre-block-swap inner text plus the
/// start/end offsets of the base64 ChaCha ciphertext inside it, so a test can
/// tamper with exactly the authenticated payload bytes.
typedef Crypt5Vector = ({
  String link,
  String inner,
  int urlB64Start,
  int urlB64End,
});

Crypt5Vector buildCrypt5Vector({
  required String marker,
  required RsaPrivateKey key,
  required Uint8List chachaKey,
  required String nonce12,
  required String url,
  required bool salted,
  int seed = 7,
  String tag2 = 'xy',
  String salt8 = 'deadc0de',
  String skip = 'z',
}) {
  if (chachaKey.length != 32) {
    throw ArgumentError('chachaKey must be 32 bytes');
  }
  final Uint8List saltBytes = latin1.encode(salt8);
  final Uint8List rsaValue = Uint8List(32);
  if (salted) {
    // Decryption derives: chachaKey = rsaValue XOR cycling salt.
    for (var i = 0; i < 32; i++) {
      rsaValue[i] = chachaKey[i] ^ saltBytes[i % saltBytes.length];
    }
  } else {
    rsaValue.setAll(0, chachaKey);
  }
  final String rsaPlain = swapPairsText(base64.encode(rsaValue));
  final Uint8List rsaCipher = encryptPkcs1V15(
    key,
    Uint8List.fromList(latin1.encode(rsaPlain)),
    seed,
  );
  final String rsaB64 = base64.encode(rsaCipher);

  // Decryption path: ChaCha plaintext -> latin1 -> swapPairs -> base64 -> utf8.
  final Uint8List chachaPlaintext = Uint8List.fromList(
    latin1.encode(swapPairsText(base64.encode(utf8.encode(url)))),
  );
  final Uint8List cipherAndTag = chacha20Poly1305Encrypt(
    key: chachaKey,
    nonce: Uint8List.fromList(latin1.encode(nonce12)),
    plaintext: chachaPlaintext,
  );
  final String urlB64 = base64.encode(cipherAndTag);
  final String digits = urlB64.length.toString();

  final String body = salted
      ? '$nonce12$tag2$salt8$digits$skip$urlB64$rsaB64'
      : '$nonce12$digits$skip$urlB64$rsaB64';
  final String inner = '${marker.substring(0, 4)}$body${marker.substring(4)}';
  final int bodyOffset =
      12 +
      (salted ? tag2.length + salt8.length : 0) +
      digits.length +
      skip.length;
  return (
    link: 'happ://crypt5/${blockPairSwapText(inner)}',
    inner: inner,
    urlB64Start: 4 + bodyOffset,
    urlB64End: 4 + bodyOffset + urlB64.length,
  );
}

/// Convenience wrapper around [buildCrypt5Vector] when only the link is needed.
String buildCrypt5Link({
  required String marker,
  required RsaPrivateKey key,
  required Uint8List chachaKey,
  required String nonce12,
  required String url,
  required bool salted,
  int seed = 7,
  String tag2 = 'xy',
  String salt8 = 'deadc0de',
}) {
  return buildCrypt5Vector(
    marker: marker,
    key: key,
    chachaKey: chachaKey,
    nonce12: nonce12,
    url: url,
    salted: salted,
    seed: seed,
    tag2: tag2,
    salt8: salt8,
  ).link;
}

// ---------------------------------------------------------------------------
// Byte helpers (mirrored from the library; test files stay self-contained).
// ---------------------------------------------------------------------------

BigInt _bigEndianBytesToBigInt(Uint8List bytes) {
  BigInt value = BigInt.zero;
  for (final int byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  if (value.isNegative || value.bitLength > length * 8) {
    throw ArgumentError('integer does not fit the requested width');
  }
  final Uint8List result = Uint8List(length);
  BigInt remaining = value;
  for (var i = length - 1; i >= 0; i--) {
    result[i] = (remaining & BigInt.from(0xff)).toInt();
    remaining >>= 8;
  }
  return result;
}

Uint8List _derSequence(List<Uint8List> children) {
  var contentLength = 0;
  for (final Uint8List child in children) {
    contentLength += child.length;
  }
  final BytesBuilder out = BytesBuilder(copy: false);
  out.addByte(0x30);
  out.add(_derLength(contentLength));
  for (final Uint8List child in children) {
    out.add(child);
  }
  return out.toBytes();
}

Uint8List _derInteger(BigInt value) {
  if (value.isNegative) {
    throw ArgumentError.value(value, 'value', 'must be non-negative');
  }
  final List<int> bytes = <int>[];
  BigInt remaining = value;
  do {
    bytes.insert(0, (remaining & BigInt.from(0xff)).toInt());
    remaining >>= 8;
  } while (remaining > BigInt.zero);
  if (bytes.first & 0x80 != 0) {
    bytes.insert(0, 0x00); // keep the value positive in two's complement
  }
  final BytesBuilder out = BytesBuilder(copy: false);
  out.addByte(0x02);
  out.add(_derLength(bytes.length));
  out.add(bytes);
  return out.toBytes();
}

Uint8List _derLength(int length) {
  if (length < 0x80) {
    return Uint8List.fromList(<int>[length]);
  }
  final List<int> content = <int>[];
  var remaining = length;
  while (remaining > 0) {
    content.insert(0, remaining & 0xff);
    remaining >>= 8;
  }
  if (content.length > 4) {
    throw ArgumentError('DER length too large for the test encoder');
  }
  return Uint8List.fromList(<int>[0x80 | content.length, ...content]);
}
