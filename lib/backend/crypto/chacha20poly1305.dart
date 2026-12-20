// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

/// RFC 8439 ChaCha20 block function.
///
/// Takes a 32-byte key, a 12-byte nonce and a 32-bit block counter and returns
/// 64 keystream bytes. Exposed because the AEAD construction (and its test
/// vectors in RFC 8439 sections 2.3.2 and 2.8.2) build directly on it.
List<int> chacha20Block({
  required Uint8List key,
  required Uint8List nonce,
  required int counter,
}) {
  if (key.length != 32) {
    throw const FormatException('ChaCha20 key must be 32 bytes');
  }
  if (nonce.length != 12) {
    throw const FormatException('ChaCha20 nonce must be 12 bytes');
  }
  if (counter < 0 || counter >= 1 << 32) {
    throw const FormatException('ChaCha20 block counter out of range');
  }
  const int mask = 0xffffffff;
  int rotl(int value, int shift) =>
      ((value << shift) | (value >>> (32 - shift))) & mask;

  void quarterRound(List<int> state, int a, int b, int c, int d) {
    state[a] = (state[a] + state[b]) & mask;
    state[d] = rotl(state[d] ^ state[a], 16);
    state[c] = (state[c] + state[d]) & mask;
    state[b] = rotl(state[b] ^ state[c], 12);
    state[a] = (state[a] + state[b]) & mask;
    state[d] = rotl(state[d] ^ state[a], 8);
    state[c] = (state[c] + state[d]) & mask;
    state[b] = rotl(state[b] ^ state[c], 7);
  }

  final List<int> state = <int>[..._sigma];
  for (var i = 0; i < 8; i++) {
    state.add(_loadLe32(key, 4 * i));
  }
  state.add(counter & mask);
  for (var i = 0; i < 3; i++) {
    state.add(_loadLe32(nonce, 4 * i));
  }
  final List<int> initial = List<int>.of(state);
  for (var round = 0; round < 10; round++) {
    quarterRound(state, 0, 4, 8, 12);
    quarterRound(state, 1, 5, 9, 13);
    quarterRound(state, 2, 6, 10, 14);
    quarterRound(state, 3, 7, 11, 15);
    quarterRound(state, 0, 5, 10, 15);
    quarterRound(state, 1, 6, 11, 12);
    quarterRound(state, 2, 7, 8, 13);
    quarterRound(state, 3, 4, 9, 14);
  }
  final List<int> out = <int>[];
  for (var i = 0; i < 16; i++) {
    final int word = (state[i] + initial[i]) & mask;
    out.add(word & 0xff);
    out.add((word >>> 8) & 0xff);
    out.add((word >>> 16) & 0xff);
    out.add((word >>> 24) & 0xff);
  }
  return out;
}

/// RFC 8439 Poly1305 one-time authenticator (section 2.5).
///
/// [authenticationKey] is the 32-byte per-message key (first 128 bits are the
/// clamped r, last 128 bits are s). The accumulator math runs on BigInt, with
/// r clamped exactly as the RFC requires; this code path is only used for tiny
/// link payloads, so the simplicity is worth more than constant-time 130-bit
/// multiplication.
Uint8List poly1305(Uint8List authenticationKey, List<int> message) {
  if (authenticationKey.length != 32) {
    throw const FormatException('Poly1305 key must be 32 bytes');
  }
  final BigInt prime = (BigInt.one << 130) - BigInt.from(5);
  BigInt r = _leBytesToBigInt(Uint8List.sublistView(authenticationKey, 0, 16));
  r &= BigInt.parse('0ffffffc0ffffffc0ffffffc0fffffff', radix: 16);
  final BigInt s = _leBytesToBigInt(
    Uint8List.sublistView(authenticationKey, 16, 32),
  );
  BigInt accumulator = BigInt.zero;
  for (var start = 0; start < message.length; start += 16) {
    final int end = (start + 16 > message.length) ? message.length : start + 16;
    final BigInt block = _leBytesToBigInt(
      Uint8List.fromList(message.sublist(start, end)),
    );
    final BigInt withHighBit = block + (BigInt.one << (8 * (end - start)));
    accumulator = (accumulator + withHighBit) * r % prime;
  }
  accumulator += s;
  final Uint8List tag = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    tag[i] = (accumulator & BigInt.from(0xff)).toInt();
    accumulator >>= 8;
  }
  return tag;
}

const int _keyLength = 32;
const int _nonceLength = 12;
const int _tagLength = 16;
const List<int> _sigma = <int>[0x61707865, 0x3320646e, 0x79622d32, 0x6b206574];

/// Encrypts [plaintext] with RFC 8439 AEAD_CHACHA20_POLY1305 and returns
/// `ciphertext || tag(16)` (with empty or caller-provided [aad]) - the exact
/// input shape [chacha20Poly1305Decrypt] expects.
Uint8List chacha20Poly1305Encrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List plaintext,
  List<int> aad = const <int>[],
}) {
  _validateParameters(key, nonce);
  final Uint8List oneTimeKey = _keystream(key, nonce, 0, _keyLength);
  final Uint8List ciphertext = _xor(
    _keystream(key, nonce, 1, plaintext.length),
    plaintext,
  );
  final Uint8List tag = poly1305(oneTimeKey, _macData(aad, ciphertext));
  return _concat(ciphertext, tag);
}

/// Decrypts `ciphertext || tag(16)` produced by AEAD_CHACHA20_POLY1305 with
/// empty or caller-provided [aad] and returns the plaintext.
///
/// Throws `FormatException('authentication failed')` when the tag does not
/// match; the comparison itself is constant-time, so a wrong tag is rejected
/// without leaking how many bytes differ.
Uint8List chacha20Poly1305Decrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List ciphertextAndTag,
  List<int> aad = const <int>[],
}) {
  _validateParameters(key, nonce);
  if (ciphertextAndTag.length < _tagLength) {
    throw const FormatException('ciphertext is shorter than the tag');
  }
  final int ciphertextLength = ciphertextAndTag.length - _tagLength;
  final Uint8List oneTimeKey = _keystream(key, nonce, 0, _keyLength);
  final Uint8List receivedTag = Uint8List.sublistView(
    ciphertextAndTag,
    ciphertextLength,
  );
  final Uint8List ciphertext = Uint8List.sublistView(
    ciphertextAndTag,
    0,
    ciphertextLength,
  );
  final Uint8List expectedTag = poly1305(oneTimeKey, _macData(aad, ciphertext));
  if (!_constantTimeEquals(expectedTag, receivedTag)) {
    throw const FormatException('authentication failed');
  }
  return _xor(_keystream(key, nonce, 1, ciphertextLength), ciphertext);
}

void _validateParameters(Uint8List key, Uint8List nonce) {
  if (key.length != _keyLength) {
    throw const FormatException('ChaCha20 key must be 32 bytes');
  }
  if (nonce.length != _nonceLength) {
    throw const FormatException('ChaCha20 nonce must be 12 bytes');
  }
}

/// Serial blocks joined together: per RFC 8439 the payload runs with counter
/// values 1, 2, 3, ... while the Poly1305 one-time key uses counter 0.
Uint8List _keystream(
  Uint8List key,
  Uint8List nonce,
  int firstCounter,
  int length,
) {
  if (length == 0) {
    return Uint8List(0);
  }
  final BytesBuilder builder = BytesBuilder(copy: false);
  var counter = firstCounter;
  while (builder.length < length) {
    builder.add(chacha20Block(key: key, nonce: nonce, counter: counter));
    counter++;
  }
  final Uint8List full = builder.toBytes();
  return Uint8List.sublistView(full, 0, length);
}

/// MAC input per RFC 8439 section 2.8:
/// `aad || pad16 || ciphertext || pad16 || LE64(aadLen) || LE64(cipherLen)`.
List<int> _macData(List<int> aad, Uint8List ciphertext) {
  final List<int> macData = <int>[
    ...aad,
    ..._pad16(aad.length),
    ...ciphertext,
    ..._pad16(ciphertext.length),
    ..._le64(aad.length),
    ..._le64(ciphertext.length),
  ];
  return macData;
}

List<int> _pad16(int length) {
  final int remainder = length % 16;
  return List<int>.filled(remainder == 0 ? 0 : 16 - remainder, 0);
}

List<int> _le64(int value) {
  return <int>[
    value & 0xff,
    (value >>> 8) & 0xff,
    (value >>> 16) & 0xff,
    (value >>> 24) & 0xff,
    (value >>> 32) & 0xff,
    (value >>> 40) & 0xff,
    (value >>> 48) & 0xff,
    (value >>> 56) & 0xff,
  ];
}

Uint8List _xor(Uint8List keystream, Uint8List data) {
  final Uint8List result = Uint8List(data.length);
  for (var i = 0; i < data.length; i++) {
    result[i] = data[i] ^ keystream[i];
  }
  return result;
}

bool _constantTimeEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _concat(Uint8List first, Uint8List second) {
  final Uint8List result = Uint8List(first.length + second.length);
  result.setRange(0, first.length, first);
  result.setRange(first.length, result.length, second);
  return result;
}

int _loadLe32(Uint8List bytes, int offset) {
  return bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);
}

BigInt _leBytesToBigInt(Uint8List bytes) {
  BigInt value = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}
