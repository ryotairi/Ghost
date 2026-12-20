// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'crypto/chacha20poly1305.dart';
import 'crypto/happ_keys.dart';
import 'crypto/rsa_pkcs1.dart';

/// Which bundled crypt-link family an input belongs to.
enum CryptSource { happ, v2RayTun }

/// User-Agent value Happ clients send when fetching subscriptions.
const String happUserAgent = 'Happ/4.13.0';

/// User-Agent value v2RayTun (Android) sends when fetching subscriptions.
const String v2RayTunUserAgent = 'v2raytun/android';

/// Thrown for link formats this decoder recognises but cannot handle.
class CryptUnsupportedException implements Exception {
  const CryptUnsupportedException(this.message);

  final String message;

  @override
  String toString() => 'CryptUnsupportedException: $message';
}

/// Thrown when a crypt link is structurally unusable: unknown markers,
/// malformed payloads, or a payload that no bundled key can decrypt.
class CryptLinkException implements Exception {
  const CryptLinkException(this.message);

  final String message;

  @override
  String toString() => 'CryptLinkException: $message';
}

/// True when the input (after peeling wrappers and up to two percent-decoding
/// levels) resolves to a `happ://crypt*`, `v2raytun://crypt*` or `incy://crypt*`
/// link. Never performs any decryption work.
bool isCryptLink(String input) {
  final String peeled = _peel(input, decrypt: false);
  return _startsCryptScheme(peeled);
}

/// The crypt-link family of the outermost app scheme found anywhere in the
/// input (after up to two percent-decoding levels), or `null` when the input
/// is a plain subscription URL or text. An `incy://` scheme maps to `null`
/// because INCY crypt links are not supported.
CryptSource? cryptSourceOf(String input) {
  var form = input;
  for (var level = 0; level < 3; level++) {
    final int index = _firstAppSchemeIndex(form);
    if (index >= 0) {
      final String rest = form.substring(index);
      if (rest.startsWith(_schemeHapp)) {
        return CryptSource.happ;
      }
      if (rest.startsWith(_schemeV2RayTun)) {
        return CryptSource.v2RayTun;
      }
      return null; // incy:// - recognised but unsupported.
    }
    if (level == 2) {
      break;
    }
    final String decoded = _uriDecodeFullSafe(form);
    if (decoded == form) {
      break;
    }
    form = decoded;
  }
  return null;
}

/// The matching client User-Agent for a crypt-link family.
String userAgentFor(CryptSource source) {
  return source == CryptSource.happ ? happUserAgent : v2RayTunUserAgent;
}

/// Fully local decapsulation: unwraps `happ://add`, `v2raytun://add|import`,
/// `incy://add|import` and decrypts `happ://crypt(2|3|4|5)`, `v2raytun://crypt`,
/// `incy://crypt*`, until a plain http(s) URL or raw subscription/config text
/// remains. Inputs may sit inside an http(s) URL and be percent-encoded up to
/// two levels. Unresolvable inputs are returned unchanged; malformed
/// crypt-linked data throws [CryptLinkException] or [FormatException], and
/// INCY crypt links throw [CryptUnsupportedException].
String resolveCryptLink(String input) => _peel(input, decrypt: true);

/// Result of [resolveSubscriptionInput].
class ResolvedSubscriptionInput {
  const ResolvedSubscriptionInput({this.url, this.content, this.source});

  /// http(s) URL to fetch, or `null` for literal subscription text.
  final String? url;

  /// Literal subscription/config text when no fetch is needed, else `null`.
  final String? content;

  /// Crypt-link family detected on the input, `null` for plain input.
  final CryptSource? source;
}

/// Resolves a profile input to either a fetchable URL or literal content,
/// running [resolveCryptLink] first and remembering which crypt-link family
/// the original input used (via [cryptSourceOf]).
ResolvedSubscriptionInput resolveSubscriptionInput(String input) {
  final CryptSource? source = cryptSourceOf(input);
  final String text = resolveCryptLink(input);
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return ResolvedSubscriptionInput(url: text, source: source);
  }
  return ResolvedSubscriptionInput(content: text, source: source);
}

/// Copies [identityHeaders]; when the remote URL is a crypt link the
/// `User-Agent` header is overridden with the matching app's UA so remote
/// subscription servers that gate on the importing client keep serving it.
Map<String, String> subscriptionHeaders(
  Map<String, String> identityHeaders,
  String remoteUrl,
) {
  final Map<String, String> headers = Map<String, String>.from(identityHeaders);
  final CryptSource? source = cryptSourceOf(remoteUrl);
  if (source != null) {
    headers['User-Agent'] = userAgentFor(source);
  }
  return headers;
}

// ---------------------------------------------------------------------------
// Layer peeling.
// ---------------------------------------------------------------------------

const String _schemeHapp = 'happ://';
const String _schemeV2RayTun = 'v2raytun://';
const String _schemeIncy = 'incy://';

/// Applies at most one unwrap/decrypt layer. Returns `null` when the text no
/// longer changes. Wrapper chains are bounded to 5 iterations so corrupt input
/// cannot loop.
String _peel(String input, {required bool decrypt}) {
  var text = input.trim();
  for (var iteration = 0; iteration < 5; iteration++) {
    final String? next = _peelOneLayer(text, decrypt: decrypt);
    if (next == null) {
      return text;
    }
    text = next.trim();
  }
  return text;
}

String? _peelOneLayer(String text, {required bool decrypt}) {
  if (text.startsWith(_schemeHapp)) {
    return _peelHappLayer(text.substring(_schemeHapp.length), decrypt: decrypt);
  }
  if (text.startsWith(_schemeV2RayTun)) {
    return _peelV2RayTunLayer(
      text.substring(_schemeV2RayTun.length),
      decrypt: decrypt,
    );
  }
  if (text.startsWith(_schemeIncy)) {
    return _peelIncyLayer(text.substring(_schemeIncy.length), decrypt: decrypt);
  }
  return _sliceFromEmbeddedScheme(text);
}

/// `happ://add/<...>` wrapper or `happ://crypt(2|3|4|5)/<payload>` link.
String? _peelHappLayer(String rest, {required bool decrypt}) {
  if (rest.startsWith('add/')) {
    return _unwrapPayload(rest.substring('add/'.length));
  }
  if (rest.startsWith('crypt')) {
    return decrypt ? _decryptHappCrypt(rest) : null;
  }
  return null;
}

/// `v2raytun://add/<...>` / `v2raytun://import/<...>` wrapper or crypt link.
String? _peelV2RayTunLayer(String rest, {required bool decrypt}) {
  if (rest.startsWith('add/')) {
    return _unwrapPayload(rest.substring('add/'.length));
  }
  if (rest.startsWith('import/')) {
    return _unwrapPayload(rest.substring('import/'.length));
  }
  if (rest.startsWith('crypt')) {
    return decrypt ? _decryptV2RayTun(rest) : null;
  }
  return null;
}

/// `incy://add/<...>` / `incy://import/<...>` wrapper. `incy://crypt*` has no
/// bundled keys and is rejected with [CryptUnsupportedException].
String? _peelIncyLayer(String rest, {required bool decrypt}) {
  if (rest.startsWith('add/')) {
    return _unwrapPayload(rest.substring('add/'.length));
  }
  if (rest.startsWith('import/')) {
    return _unwrapPayload(rest.substring('import/'.length));
  }
  if (rest.startsWith('crypt')) {
    if (decrypt) {
      throw const CryptUnsupportedException(
        'INCY encrypted links are not supported yet',
      );
    }
    return null;
  }
  return null;
}

/// Wrappers carry either a percent-encoded or base64 (standard/URL-safe)
/// encoded inner link.
String _unwrapPayload(String payload) {
  var value = _uriDecodeComponentSafe(payload);
  if (!value.contains('://')) {
    final String? decoded = _tryFlexibleBase64ToString(value);
    if (decoded != null) {
      value = decoded;
    }
  }
  return value;
}

/// Input may be embedded in an http(s) URL with percent encoding up to two
/// levels (the scheme itself is then escaped); slice the inner link text from
/// the first app scheme occurrence. Returns `null` when no app scheme shows up.
String? _sliceFromEmbeddedScheme(String text) {
  var decoded = text;
  for (var level = 0; level <= 2; level++) {
    final int index = _firstAppSchemeIndex(decoded);
    if (index >= 0) {
      return decoded.substring(index);
    }
    if (level == 2) {
      return null;
    }
    final String next = _uriDecodeFullSafe(decoded);
    if (next == decoded) {
      return null;
    }
    decoded = next;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Decryption.
// ---------------------------------------------------------------------------

/// `happ://crypt`, `crypt2`, `crypt3`, `crypt4`, `crypt5`: dispatches on the
/// variant before the first `/`. Variants `crypt`..`crypt4` carry base64 RSA
/// ciphertext that is decrypted block by block with the matching bundled key
/// and then read as UTF-8 text; `crypt5` uses the ChaCha20-Poly1305 scheme.
String _decryptHappCrypt(String rest) {
  final int slash = rest.indexOf('/');
  if (slash < 0) {
    throw const CryptLinkException('happ crypt link has no payload separator');
  }
  final String variant = rest.substring(0, slash);
  final String payload = rest.substring(slash + 1);
  if (variant == 'crypt5') {
    return _decryptHappCrypt5(payload);
  }
  final RsaPrivateKey? key = _parsedHappCryptKeys[variant];
  if (key == null) {
    throw CryptLinkException('unknown happ crypt variant: $variant');
  }
  final Uint8List ciphertext = _flexibleBase64(payload);
  return utf8.decode(rsaDecryptPkcs1V15Blocks(key, ciphertext));
}

/// `v2raytun://crypt[/<b64>]`: same block scheme, but the payload has to be
/// tried against all bundled v2RayTun keys; a key "works" when the PKCS#1
/// unpadding succeeds and the UTF-8 text is non-empty and looks like a link or
/// config (contains `://` or starts with `{` or `[`).
String _decryptV2RayTun(String rest) {
  String payload = rest.substring('crypt'.length);
  if (payload.startsWith('/')) {
    payload = payload.substring(1);
  }
  if (payload.isEmpty) {
    throw const CryptLinkException('v2raytun crypt link has no payload');
  }
  final Uint8List ciphertext = _flexibleBase64(payload);
  for (final RsaPrivateKey key in _parsedV2RayTunKeys) {
    try {
      final String text = utf8.decode(
        rsaDecryptPkcs1V15Blocks(key, ciphertext),
      );
      if (_looksLikeSubscriptionText(text)) {
        return text;
      }
    } on FormatException {
      // Not this key (bad padding), unusable plaintext, or invalid UTF-8.
      continue;
    }
  }
  throw const CryptLinkException(
    'v2raytun crypt link does not decrypt with any bundled key',
  );
}

bool _looksLikeSubscriptionText(String text) {
  if (text.trim().isEmpty) {
    return false;
  }
  return text.contains('://') || text.startsWith('{') || text.startsWith('[');
}

/// `happ://crypt5/<payload>` per the Happ client algorithm:
///
/// 1. `blockPairSwap` the payload (inside each 4-char block the halves are
///    exchanged, the remainder is left alone);
/// 2. the marker is first 4 + last 4 characters of the swapped text and
///    selects one of the 36 bundled RSA-4096 keys;
/// 3. `body` = the swapped text minus those 8 marker characters;
/// 4. the body starts with the 12-character ChaCha nonce and then either the
///    legacy layout (decimal segment length directly after the nonce) or the
///    salted layout (2-character tag, 8-character salt, decimal length). The
///    decimal length is that of the base64-encoded ChaCha ciphertext;
/// 5. the text after that holds one skipped character, the base64 ChaCha
///    ciphertext, then the base64 RSA ciphertext;
/// 6. RSA decryption (a latin-1 base64 string), `swapPairs`, base64 decode
///    yields exactly 32 key bytes; in the salted layout they are XORed with
///    the cycling salt bytes first;
/// 7. ChaCha20-Poly1305 decryption of the payload ciphertext gives a latin-1
///    base64 string, `swapPairs`ed and base64-decoded to the final UTF-8 text.
///
/// The heuristic order (legacy when the char after the nonce is a digit,
/// salted otherwise) is tried first, and the other layout is retried when the
/// first attempt fails authentication or formatting.
String _decryptHappCrypt5(String payload) {
  final String swapped = _blockPairSwap(payload);
  if (swapped.length < 20) {
    throw const CryptLinkException('happ crypt5 payload is too short');
  }
  final String marker =
      swapped.substring(0, 4) + swapped.substring(swapped.length - 4);
  final RsaPrivateKey? key = _parsedCrypt5Keys[marker];
  if (key == null) {
    throw CryptLinkException('unknown happ crypt5 marker: $marker');
  }
  final String body = swapped.substring(4, swapped.length - 4);
  final bool heuristicLegacy =
      body.length > 12 && _isAsciiDigit(body.codeUnitAt(12));
  final List<bool> attemptOrder = heuristicLegacy
      ? <bool>[true, false]
      : <bool>[false, true];
  Object? lastError;
  for (final bool legacy in attemptOrder) {
    try {
      return _decryptCrypt5Layout(body, key, legacy: legacy);
    } on FormatException catch (error) {
      lastError = error;
    }
  }
  if (lastError is FormatException) {
    throw lastError;
  }
  throw const CryptLinkException('happ crypt5 payload could not be decrypted');
}

String _decryptCrypt5Layout(
  String body,
  RsaPrivateKey key, {
  required bool legacy,
}) {
  if (body.length < 12) {
    throw const FormatException('crypt5 body too short for a nonce');
  }
  final String nonce = body.substring(0, 12);
  var index = 12;
  String? salt;
  if (!legacy) {
    if (body.length < 22) {
      throw const FormatException('crypt5 salted layout too short');
    }
    // body[12:14] is a tag the client ignores.
    salt = body.substring(14, 22);
    index = 22;
  }
  int digitsEnd = index;
  while (digitsEnd < body.length && _isAsciiDigit(body.codeUnitAt(digitsEnd))) {
    digitsEnd++;
  }
  if (digitsEnd == index || digitsEnd - index > 9) {
    throw const FormatException('crypt5 segment length missing or too large');
  }
  final int segmentLength;
  try {
    segmentLength = int.parse(body.substring(index, digitsEnd));
  } on FormatException {
    throw const FormatException('crypt5 segment length is out of range');
  }
  final String packed = body.substring(digitsEnd);
  if (segmentLength < 0 || packed.length < 1 + segmentLength + 1) {
    throw const FormatException('crypt5 packed segment too short');
  }
  final String urlB64 = packed.substring(1, 1 + segmentLength);
  final String rsaCipherB64 = packed.substring(1 + segmentLength);

  final Uint8List rsaCipher = _flexibleBase64(rsaCipherB64);
  final String rsaPlain = latin1.decode(rsaDecryptPkcs1V15(key, rsaCipher));
  final Uint8List keyBytes = _flexibleBase64(_swapPairs(rsaPlain));
  if (keyBytes.length != 32) {
    throw const FormatException('crypt5 RSA payload is not a 32-byte key');
  }
  final Uint8List chachaKey = Uint8List(32);
  if (salt == null) {
    chachaKey.setAll(0, keyBytes);
  } else {
    final Uint8List saltBytes = _latin1Bytes(salt, 'salt');
    for (var i = 0; i < 32; i++) {
      chachaKey[i] = keyBytes[i] ^ saltBytes[i % saltBytes.length];
    }
  }

  final Uint8List ciphertextAndTag = _flexibleBase64(urlB64);
  final Uint8List intermediate = chacha20Poly1305Decrypt(
    key: chachaKey,
    nonce: _latin1Bytes(nonce, 'nonce'),
    ciphertextAndTag: ciphertextAndTag,
    aad: Uint8List(0),
  );
  final String finalB64 = _swapPairs(latin1.decode(intermediate));
  return utf8.decode(_flexibleBase64(finalB64));
}

// ---------------------------------------------------------------------------
// Key caches. The PEM strings are parsed once; the key material itself is
// never logged anywhere.
// ---------------------------------------------------------------------------

final Map<String, RsaPrivateKey> _parsedHappCryptKeys = <String, RsaPrivateKey>{
  for (final MapEntry<String, String> entry in happCryptKeys.entries)
    entry.key: parseRsaPrivateKeyPem(entry.value),
};

final Map<String, RsaPrivateKey> _parsedCrypt5Keys = <String, RsaPrivateKey>{
  for (final MapEntry<String, String> entry in happCrypt5Keys.entries)
    entry.key: parseRsaPrivateKeyPem(entry.value),
};

final List<RsaPrivateKey> _parsedV2RayTunKeys = <RsaPrivateKey>[
  for (final String pem in v2RayTunKeys) parseRsaPrivateKeyPem(pem),
];

// ---------------------------------------------------------------------------
// Small text / encoding helpers.
// ---------------------------------------------------------------------------

/// True when [text] starts with one of the app schemes followed by `crypt`.
bool _startsCryptScheme(String text) {
  for (final String scheme in <String>[
    _schemeHapp,
    _schemeV2RayTun,
    _schemeIncy,
  ]) {
    if (!text.startsWith(scheme)) {
      continue;
    }
    final String rest = text.substring(scheme.length);
    if (rest.startsWith('crypt')) {
      return true;
    }
  }
  return false;
}

int _firstAppSchemeIndex(String text) {
  int best = -1;
  for (final String scheme in <String>[
    _schemeHapp,
    _schemeV2RayTun,
    _schemeIncy,
  ]) {
    final int index = text.indexOf(scheme);
    if (index >= 0 && (best < 0 || index < best)) {
      best = index;
    }
  }
  return best;
}

String _uriDecodeFullSafe(String text) {
  try {
    return Uri.decodeFull(text);
  } catch (_) {
    return text;
  }
}

String _uriDecodeComponentSafe(String text) {
  try {
    return Uri.decodeComponent(text);
  } catch (_) {
    return text;
  }
}

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

Uint8List _latin1Bytes(String input, String what) {
  final Uint8List bytes = Uint8List(input.length);
  for (var i = 0; i < input.length; i++) {
    final int codeUnit = input.codeUnitAt(i);
    if (codeUnit > 0xff) {
      throw FormatException('crypt5 $what must be latin-1 text');
    }
    bytes[i] = codeUnit;
  }
  return bytes;
}

/// `"abcd" -> "cdab"` for every 4-character block; the remainder is untouched.
/// The swap is an involution, so applying it again restores the input.
String _blockPairSwap(String input) {
  final StringBuffer buffer = StringBuffer();
  var index = 0;
  for (; index + 4 <= input.length; index += 4) {
    buffer.write(input.substring(index + 2, index + 4));
    buffer.write(input.substring(index, index + 2));
  }
  buffer.write(input.substring(index));
  return buffer.toString();
}

/// `"abcd" -> "badc"`, swapping adjacent characters; an unpaired final
/// character stays in place.
String _swapPairs(String input) {
  final StringBuffer buffer = StringBuffer();
  for (var index = 0; index < input.length; index += 2) {
    if (index + 1 < input.length) {
      buffer.write(input.substring(index + 1, index + 2));
      buffer.write(input.substring(index, index + 1));
    } else {
      buffer.write(input.substring(index));
    }
  }
  return buffer.toString();
}

/// Standard or URL-safe base64; whitespace is stripped and missing padding is
/// added. Throws [FormatException] on anything un-decodable.
Uint8List _flexibleBase64(String input) {
  var normalized = input.replaceAll('=', '');
  final StringBuffer buffer = StringBuffer();
  for (final int rune in normalized.runes) {
    if (rune == 0x20 || rune == 0x09 || rune == 0x0a || rune == 0x0d) {
      continue;
    }
    buffer.writeCharCode(rune);
  }
  normalized = buffer.toString().replaceAll('-', '+').replaceAll('_', '/');
  final int missing = (4 - normalized.length % 4) % 4;
  return base64.decode(normalized + '=' * missing);
}

/// [_flexibleBase64] plus a UTF-8 decode, `null` on any failure.
String? _tryFlexibleBase64ToString(String input) {
  try {
    return utf8.decode(_flexibleBase64(input));
  } on FormatException {
    return null;
  }
}
