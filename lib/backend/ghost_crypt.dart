// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;

import 'ghost_crypt_private_key.dart';
import 'ghost_subscription_crypto.dart';

/// `ghost://crypt1/<base64 or base64url>` carries a sealed JSON payload
/// `{name?: string, urls: string[]}`. The payload is sealed to the
/// install's X25519 public key (tool/ghost_crypt_keygen.js) with the same
/// ephemeral-public-key || nonce || ciphertext || tag layout as the /gh
/// subscription protocol, but a different HKDF info string so the two
/// domains never share a key.
const String ghostCryptLinkPrefix = 'ghost://crypt1/';

/// Accepts the shorter spelling some links use for the same format.
const String ghostCryptLinkPrefixShort = 'ghost://crypt/';

/// HKDF info domain separator; tool/ghost_crypt_encrypt.js must match it.
const String ghostCryptHkdfInfo = 'ghost-crypt-v1';

/// Largest accepted crypt payload after base64 decoding. The plaintext is
/// a small JSON object; this only bounds attacker-controlled input.
const int _maxGhostCryptCiphertextBytes = 64 * 1024;

/// Largest accepted base64 text before decoding (≈ 4/3 of the byte cap).
const int _maxGhostCryptEncodedChars = 96 * 1024;

/// Upper bound on the fail-over list; a malformed/hostile link must not turn
/// one Add tap into an unbounded series of network attempts.
const int _maxGhostCryptUrls = 16;

/// Decrypted `ghost://crypt1/...` contents.
class GhostCryptPayload {
  const GhostCryptPayload({required this.urls, this.name});

  /// http(s) subscription URLs in fail-over order: the first one that
  /// answers is used. Never empty.
  final List<String> urls;

  /// Optional profile title supplied by the link author. The add dialog
  /// only uses it when the user left the profile name empty.
  final String? name;
}

/// Raised when a crypt link cannot be decoded or its key is unavailable.
class GhostCryptException implements Exception {
  const GhostCryptException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Whether [input] is a `ghost://crypt.../<payload>` link.
bool isGhostCryptLink(String input) {
  final String value = input.trim().toLowerCase();
  return value.startsWith(ghostCryptLinkPrefix) ||
      value.startsWith(ghostCryptLinkPrefixShort);
}

/// Decodes a crypt link with the embedded install private key, or with
/// [privateKeyBase64] when a caller (tests, tooling) supplies one.
///
/// Throws [GhostCryptException] for malformed links, wrong key material and
/// authentication/JSON failures; the UI shows its message verbatim.
Future<GhostCryptPayload> decodeGhostCryptLink(
  String link, {
  String? privateKeyBase64,
}) async {
  final String value = link.trim();
  final String? encoded = _cryptPayloadOf(value);
  if (encoded == null || encoded.isEmpty) {
    throw const GhostCryptException('Not a ghost://crypt link');
  }
  if (encoded.length > _maxGhostCryptEncodedChars) {
    throw const GhostCryptException('Encrypted subscription link is too large');
  }
  final String keyBase64 = (privateKeyBase64 ?? ghostCryptPrivateKeyBase64)
      .trim();
  if (keyBase64.isEmpty) {
    throw const GhostCryptException(
      'Encrypted subscription links are not configured in this build '
      '(missing lib/backend/ghost_crypt_private_key.dart)',
    );
  }
  final Uint8List sealed;
  try {
    sealed = decodeGhostCryptBase64(encoded);
  } on FormatException {
    throw const GhostCryptException(
      'Encrypted subscription link has malformed base64',
    );
  }
  if (sealed.length > _maxGhostCryptCiphertextBytes) {
    throw const GhostCryptException('Encrypted subscription link is too large');
  }
  final Uint8List seed;
  try {
    seed = decodeGhostCryptBase64(keyBase64);
  } on FormatException {
    throw const GhostCryptException(
      'The embedded Ghost crypt private key is not valid base64',
    );
  }
  if (seed.length != ghostRawPublicKeyBytes) {
    throw const GhostCryptException(
      'The embedded Ghost crypt private key must be 32 bytes',
    );
  }
  final SimpleKeyPair keyPair = await ghostKeyPairFromSeed(seed);
  final List<int> plain;
  try {
    plain = await openGhostBoxWithInfo(sealed, keyPair, ghostCryptHkdfInfo);
  } on FormatException catch (error) {
    throw GhostCryptException(
      'Could not open encrypted link: ${error.message}',
    );
  }

  Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(plain));
  } on FormatException {
    throw const GhostCryptException(
      'Encrypted subscription payload is not valid UTF-8 JSON',
    );
  }
  if (decoded is! Map) {
    throw const GhostCryptException(
      'Encrypted subscription payload is not a JSON object',
    );
  }
  final Object? rawUrls = decoded['urls'];
  if (rawUrls is! List) {
    throw const GhostCryptException(
      'Encrypted subscription payload has no "urls" list',
    );
  }
  final List<String> urls = <String>[];
  for (final Object? entry in rawUrls) {
    if (urls.length >= _maxGhostCryptUrls) break;
    if (entry is! String) continue;
    final String url = entry.trim();
    final String lower = url.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      urls.add(url);
    }
  }
  if (urls.isEmpty) {
    throw const GhostCryptException(
      'Encrypted subscription payload has no usable http(s) URLs',
    );
  }
  final Object? rawName = decoded['name'];
  final String? name = rawName is String && rawName.trim().isNotEmpty
      ? rawName.trim()
      : null;
  return GhostCryptPayload(urls: urls, name: name);
}

/// Strips the crypt scheme prefix (either spelling) and returns the
/// remaining base64 text, or null when [value] is not a crypt link.
String? _cryptPayloadOf(String value) {
  final String lower = value.toLowerCase();
  if (lower.startsWith(ghostCryptLinkPrefix)) {
    return value.substring(ghostCryptLinkPrefix.length);
  }
  if (lower.startsWith(ghostCryptLinkPrefixShort)) {
    return value.substring(ghostCryptLinkPrefixShort.length);
  }
  return null;
}

/// Decodes standard base64 or base64url, with optional padding and
/// surrounding whitespace.
Uint8List decodeGhostCryptBase64(String input) {
  String normalized = input.trim().replaceAll(RegExp(r'\s+'), '');
  if (normalized.isEmpty) {
    throw const FormatException('empty base64 input');
  }
  normalized = normalized.replaceAll('-', '+').replaceAll('_', '/');
  final int remainder = normalized.length % 4;
  if (remainder == 1) {
    throw const FormatException('malformed base64 input');
  }
  if (remainder > 0) {
    normalized = normalized.padRight(normalized.length + (4 - remainder), '=');
  }
  return base64.decode(normalized);
}
