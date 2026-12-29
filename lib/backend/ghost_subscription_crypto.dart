// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Sealed-box crypto for the Ghost encrypted subscription protocol (v1)
/// (lib/backend/ghost_subscription_crypto.dart), byte-for-byte compatible
/// with the sibling server's lib/crypto.js:
///
/// Wire format: ephemeral raw X25519 public key (32 bytes) || nonce
/// (12 bytes) || ChaCha20-Poly1305 ciphertext (same length as the
/// plaintext) || Poly1305 authentication tag (16 bytes). The whole blob is
/// carried as lowercase hex on the wire; the decoded minimum length is 60
/// bytes. No version byte, JSON wrapper or AAD.
///
///   shared = X25519(ephemeral private key, recipient raw public key)
///   key    = HKDF-SHA256(shared, salt = EMPTY,
///            info = "ghost-subscription-v1", L = 32)
///   AEAD   = Chacha20.poly1305Aead() (RFC 8439), 12-byte nonce, 16-byte
///            tag, no AAD
///
/// Every seal creates a fresh X25519 ephemeral key pair and a secure
/// random 12-byte nonce. Opening reverses this with the recipient private
/// key and the embedded ephemeral public key; bad hex, wrong sizes and
/// authentication failures are all rejected. Nothing here performs network
/// I/O, and no key material is ever logged.
const String ghostSubscriptionHkdfInfo = 'ghost-subscription-v1';

/// Raw X25519 public keys are always 32 bytes.
const int ghostRawPublicKeyBytes = 32;

/// Sealed-box header: 32-byte ephemeral public key + 12-byte nonce.
const int ghostEphemeralPublicKeyBytes = 32;
const int ghostNonceBytes = 12;
const int ghostAuthTagBytes = 16;

/// Minimum decoded sealed-box length (empty plaintext): 32 + 12 + 16.
const int ghostSealedBoxMinBytes =
    ghostEphemeralPublicKeyBytes + ghostNonceBytes + ghostAuthTagBytes;

/// A one-use X25519 request key pair together with its RAW public key
/// ([keyPair] decrypts the response sealed back to that key; the RAW
/// 32-byte public key bytes are the plaintext of the sealed `b` query
/// value of the /gh request).
class GhostRequestKeyPair {
  const GhostRequestKeyPair(this.keyPair, this.publicKey);

  /// The package:cryptography X25519 key pair (private + public key).
  final SimpleKeyPair keyPair;

  /// The RAW public key as a [SimplePublicKey] (32 raw bytes,
  /// [KeyPairType.x25519]).
  final SimplePublicKey publicKey;
}

/// Generates a NEW X25519 request/response key pair. A fresh pair is used
/// for every whitelist fetch.
Future<GhostRequestKeyPair> generateGhostRequestKeyPair() async {
  final X25519 x25519 = X25519();
  final SimpleKeyPair keyPair = await x25519.newKeyPair();
  final SimplePublicKey publicKey = await keyPair.extractPublicKey();
  return GhostRequestKeyPair(keyPair, publicKey);
}

/// Imports a RAW 32-byte X25519 public key ([KeyPairType.x25519]). Throws
/// [ArgumentError] for anything but exactly 32 bytes.
SimplePublicKey importGhostRawPublicKey(Uint8List rawBytes) {
  if (rawBytes.length != ghostRawPublicKeyBytes) {
    throw ArgumentError.value(
      rawBytes.length,
      'rawBytes',
      'expected a raw 32-byte X25519 public key',
    );
  }
  return SimplePublicKey(rawBytes, type: KeyPairType.x25519);
}

/// Exports [publicKey] to its RAW 32 bytes; rejects other sizes.
Uint8List ghostRawPublicKeyOf(SimplePublicKey publicKey) {
  final Uint8List bytes = Uint8List.fromList(publicKey.bytes);
  if (bytes.length != ghostRawPublicKeyBytes) {
    throw ArgumentError.value(
      publicKey,
      'publicKey',
      'expected a raw 32-byte X25519 public key',
    );
  }
  return bytes;
}

/// Rebuilds a key pair from a raw 32-byte private seed (used by
/// cross-language vectors: package:cryptography and Node clamp the X25519
/// seed the same RFC 7748 way, so pairs exported from the sibling server
/// keep working). [publicKey] must pair with [seed] when the caller knows
/// it; otherwise the pair is derived from the seed alone.
Future<SimpleKeyPair> ghostKeyPairFromSeed(
  Uint8List seed, {
  SimplePublicKey? publicKey,
}) async {
  final SimplePublicKey derived =
      publicKey ??
      await X25519()
          .newKeyPairFromSeed(seed)
          .then((SimpleKeyPair pair) => pair.extractPublicKey());
  return SimpleKeyPairData(seed, publicKey: derived, type: KeyPairType.x25519);
}

/// Seals [plaintext] to [recipientPublicKey]: ephemeral raw public key ||
/// nonce || ChaCha20-Poly1305 ciphertext || 16-byte MAC. Every call draws
/// a fresh ephemeral key pair and a secure random 12-byte nonce.
Future<Uint8List> sealGhostBox(
  List<int> plaintext,
  SimplePublicKey recipientPublicKey,
) {
  return sealGhostBoxWithInfo(
    plaintext,
    recipientPublicKey,
    ghostSubscriptionHkdfInfo,
  );
}

/// [sealGhostBox] with an explicit HKDF `info` domain separator (the same
/// wire format). Used by `ghost://crypt1/<payload>` links, whose key is
/// domain-separated from the /gh subscription protocol.
Future<Uint8List> sealGhostBoxWithInfo(
  List<int> plaintext,
  SimplePublicKey recipientPublicKey,
  String info,
) async {
  final X25519 x25519 = X25519();
  final SimpleKeyPair ephemeral = await x25519.newKeyPair();
  final SimplePublicKey ephemeralPublic = await ephemeral.extractPublicKey();
  final SecretKey shared = await x25519.sharedSecretKey(
    keyPair: ephemeral,
    remotePublicKey: recipientPublicKey,
  );
  final SecretKey key = await _deriveGhostKey(shared, info);
  final SecretBox box = await Chacha20.poly1305Aead().encrypt(
    plaintext,
    secretKey: key,
    nonce: secureGhostRandomBytes(ghostNonceBytes),
    aad: const <int>[],
  );
  final BytesBuilder builder = BytesBuilder()
    ..add(ghostRawPublicKeyOf(ephemeralPublic))
    ..add(Uint8List.fromList(box.nonce))
    ..add(Uint8List.fromList(box.cipherText))
    ..add(Uint8List.fromList(box.mac.bytes));
  return builder.toBytes();
}

/// [sealGhostBox] hex-encoded (lowercase), the wire form of the /gh query
/// values and of scripted responses in tests.
Future<String> sealGhostBoxHex(
  List<int> plaintext,
  SimplePublicKey recipient,
) async {
  return bytesToLowercaseHex(await sealGhostBox(plaintext, recipient));
}

/// Opens a sealed box (raw bytes only) with the recipient request key
/// pair. Returns the plaintext. Rejects short input, odd/wrong-size
/// layouts and authentication failures with [FormatException]; the
/// plaintext bytes are returned otherwise.
Future<Uint8List> openGhostBox(
  Uint8List sealed,
  SimpleKeyPair recipientKeyPair,
) {
  return openGhostBoxWithInfo(
    sealed,
    recipientKeyPair,
    ghostSubscriptionHkdfInfo,
  );
}

/// [openGhostBox] with the explicit HKDF `info` domain separator used by
/// `ghost://crypt1/<payload>` links.
Future<Uint8List> openGhostBoxWithInfo(
  Uint8List sealed,
  SimpleKeyPair recipientKeyPair,
  String info,
) async {
  if (sealed.length < ghostSealedBoxMinBytes) {
    throw const FormatException('Ghost sealed box is too short');
  }
  final int bodyLength =
      sealed.length -
      ghostEphemeralPublicKeyBytes -
      ghostNonceBytes -
      ghostAuthTagBytes;
  final Uint8List ephemeralRaw = sealed.sublist(
    0,
    ghostEphemeralPublicKeyBytes,
  );
  final Uint8List nonce = sealed.sublist(
    ghostEphemeralPublicKeyBytes,
    ghostEphemeralPublicKeyBytes + ghostNonceBytes,
  );
  final Uint8List cipherText = sealed.sublist(
    ghostEphemeralPublicKeyBytes + ghostNonceBytes,
    ghostEphemeralPublicKeyBytes + ghostNonceBytes + bodyLength,
  );
  final Uint8List mac = sealed.sublist(sealed.length - ghostAuthTagBytes);

  final SecretKey shared = await X25519().sharedSecretKey(
    keyPair: recipientKeyPair,
    remotePublicKey: SimplePublicKey(ephemeralRaw, type: KeyPairType.x25519),
  );
  // RFC 7748 degenerate peer inputs (low-order points, e.g. the all-zero
  // public key) produce the all-zero shared secret for EVERY recipient
  // private key. Anyone could therefore derive the same HKDF key and forge
  // a sealed response, so reject it before key derivation.
  final List<int> sharedBytes = await shared.extractBytes();
  if (sharedBytes.every((int byte) => byte == 0)) {
    throw const FormatException('Ghost sealed box shared secret is all zero');
  }
  final SecretKey key = await _deriveGhostKey(shared, info);
  try {
    final List<int> plain = await Chacha20.poly1305Aead().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
      aad: const <int>[],
    );
    return Uint8List.fromList(plain);
  } on SecretBoxAuthenticationError {
    throw const FormatException('Ghost sealed box authentication failed');
  }
}

/// Opens a lowercase/uppercase hex sealed box ([decodeGhostHex] +
/// [openGhostBox]). Both the /gh request values and the hex response body
/// come through this path; malformed hex throws before any crypto work.
Future<Uint8List> openGhostBoxHex(
  String hexSealed,
  SimpleKeyPair recipientKeyPair,
) async {
  return openGhostBox(decodeGhostHex(hexSealed), recipientKeyPair);
}

/// STRICT lowercase/uppercase hex decode: even length, [0-9a-fA-F] only.
/// Everything else throws [FormatException] ("malformed hex input").
Uint8List decodeGhostHex(String hex) {
  final String value = hex.trim();
  if (value.isEmpty || value.length % 2 != 0) {
    throw const FormatException('malformed hex input');
  }
  final List<int> result = List<int>.filled(value.length ~/ 2, 0);
  for (int index = 0; index < value.length; index += 2) {
    final int high = _hexValueOf(value.codeUnitAt(index));
    final int low = _hexValueOf(value.codeUnitAt(index + 1));
    result[index >> 1] = (high << 4) | low;
  }
  return Uint8List.fromList(result);
}

/// Lowercase-hex encoding of a payload (wire form of /gh responses).
String bytesToLowercaseHex(List<int> bytes) {
  const String digits = '0123456789abcdef';
  final StringBuffer buffer = StringBuffer();
  for (final int byte in bytes) {
    buffer.write(digits[(byte >> 4) & 0xf]);
    buffer.write(digits[byte & 0xf]);
  }
  return buffer.toString();
}

/// HKDF-SHA256 over [shared] with an EMPTY salt (the `nonce` parameter of
/// [Hkdf.deriveKey]) and the supplied protocol info string.
Future<SecretKey> _deriveGhostKey(SecretKey shared, String info) {
  return Hkdf(
    hmac: Hmac.sha256(),
    outputLength: 32,
  ).deriveKey(secretKey: shared, nonce: const <int>[], info: utf8.encode(info));
}

/// Cryptographically secure random bytes (secure random nonces).
Uint8List secureGhostRandomBytes(int count) {
  final Random secure = Random.secure();
  return Uint8List.fromList(
    List<int>.generate(count, (_) => secure.nextInt(256)),
  );
}

int _hexValueOf(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) {
    return codeUnit - 0x30; // '0'..'9'
  }
  if (codeUnit >= 0x61 && codeUnit <= 0x66) {
    return codeUnit - 0x57; // 'a'..'f'
  }
  if (codeUnit >= 0x41 && codeUnit <= 0x46) {
    return codeUnit - 0x37; // 'A'..'F'
  }
  throw const FormatException('malformed hex input');
}
