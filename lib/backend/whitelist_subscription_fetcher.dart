// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimplePublicKey;
import 'package:http/http.dart' as http;

import 'ghost_crypt.dart';
import 'ghost_subscription_crypto.dart';
import 'subscription_fetcher.dart';
import 'subscription_info.dart';

/// Host of the sibling Ghost subscription server (the `/gh` endpoint the
/// Yandex wrapper tunnels to).
const String ghostSubscriptionServerHost = 'ghoststats.shareroute.org';

/// Production RAW 32-byte X25519 server public key (standard base64); safe
/// to embed in clients (the private key lives only on the server).
const String ghostSubscriptionServerPublicKeyBase64 =
    'yLWHbKx3yhmX3XpJnv0K1+dukJYwLqa0OT2JmBoqC0s=';

/// The hard-coded Yandex Translate wrapper used as the transport cover:
/// the outer GET goes to `https://translate.yandex.ru/translate` with the
/// complete inner HTTPS Ghost `/gh` URL behind `url` (percent-encoded as a
/// query value) and `lang` = `ru-en`.
const String ghostSubscriptionYandexHost = 'translate.yandex.ru';
const String ghostSubscriptionYandexPath = '/translate';
const String ghostSubscriptionYandexLang = 'ru-en';

/// The encrypted JSON envelope the Ghost server seals back to the
/// client's one-use response key: the upstream HTTP status,
/// body and captured metadata response headers.
class GhostSubscriptionEnvelope {
  const GhostSubscriptionEnvelope({
    required this.status,
    required this.body,
    required this.headers,
  });

  /// Upstream integer status (reproduces the direct fetch's error
  /// handling for non-2xx).
  final int status;

  /// Upstream body as text.
  final String body;

  /// Captured metadata response headers (lower-case keys on the server).
  final Map<String, String> headers;

  /// Strict parse of the plaintext JSON `{status: int, body: String,
  /// headers: Map of String}`. Missing keys, wrong types or non-string
  /// header entries throw [FormatException]; extra top-level keys are
  /// ignored (the production server sends exactly these three).
  factory GhostSubscriptionEnvelope.fromJson(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException {
      throw const FormatException('Ghost envelope is not valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Ghost envelope is not a JSON object');
    }
    final Object? status = decoded['status'];
    if (status is! int) {
      throw const FormatException('Ghost envelope status must be an integer');
    }
    final Object? body = decoded['body'];
    if (body is! String) {
      throw const FormatException('Ghost envelope body must be a string');
    }
    final Object? rawHeaders = decoded['headers'];
    if (rawHeaders is! Map<String, dynamic>) {
      throw const FormatException('Ghost envelope headers must be an object');
    }
    final Map<String, String> headers = <String, String>{};
    for (final MapEntry<String, dynamic> entry in rawHeaders.entries) {
      if (entry.value is! String) {
        throw const FormatException(
          'Ghost envelope header values must be strings',
        );
      }
      headers[entry.key] = entry.value as String;
    }
    return GhostSubscriptionEnvelope(
      status: status,
      body: body,
      headers: headers,
    );
  }
}

/// The decoded minimum for a legitimate Ghost `/gh` sealed-box response:
/// the 32-byte ephemeral X25519 header, 12-byte nonce, ciphertext and tag
/// put every honest body past 60 decoded bytes (120+ hex characters), so
/// tiny hex-looking fragments in page furniture can never win.
const int _minGhostCiphertextDecodedBytes = 60;

/// Whitespace stripper applied to `<pre>` contents before hex validation.
final RegExp _whitespacePattern = RegExp(r'\s+');

/// Case-insensitive `<pre>...</pre>` element scan: the ONLY "parsing" the
/// Yandex Translate wrapper gets - a regex, deliberately no HTML parser
/// dependency.
final RegExp _preElementPattern = RegExp(
  r'<pre\b[^>]*>([\s\S]*?)</pre>',
  caseSensitive: false,
);

/// Extracts the Ghost `/gh` hex ciphertext from a `/gh`-response body as
/// it comes back through the Yandex Translate wrapper.
///
///  - A body that is already strict hex (even length, [0-9a-fA-F] only,
///    per [decodeGhostHex]) is returned as-is - the plain-hex fast path.
///  - Otherwise every `<pre>` element is scanned in document order
///    (case-insensitive regex, still NO HTML parser dependency): all
///    whitespace is stripped from its contents and the remainder must
///    strict-decode as hex AND decode to at least
///    [_minGhostCiphertextDecodedBytes] bytes (the sealed-box minimum;
///    120+ hex characters), so hex-like page-furniture fragments never
///    win. The first qualifying stripped hex string is returned.
///  - Anything else (no `<pre>` at all, non-hex or too-short pre
///    contents) throws [FormatException] - a whole page or partial
///    garbage is never accepted.
String extractGhostCiphertext(String body) {
  final String trimmed = body.trim();
  try {
    decodeGhostHex(trimmed);
    return trimmed;
  } on FormatException {
    // Not plain hex - fall through to the Yandex <pre> scan below.
  }
  for (final RegExpMatch match in _preElementPattern.allMatches(trimmed)) {
    final String stripped = match.group(1)!.replaceAll(_whitespacePattern, '');
    try {
      final Uint8List decoded = decodeGhostHex(stripped);
      if (decoded.length >= _minGhostCiphertextDecodedBytes) {
        return stripped;
      }
    } on FormatException {
      // Non-hex contents, or page-furniture short hex - keep scanning.
    }
  }
  throw const FormatException(
    'Ghost ciphertext not found in the Yandex wrapper response body',
  );
}

/// Loads subscription content for [input] in WHITELIST mode, mirroring
/// [fetchSubscriptionInput] but fetching the upstream subscription through
/// the encrypted Ghost subscription-server protocol, tunneled directly
/// through the Yandex Translate page cover.
///
///  - Literal (non-URL) payloads are returned as-is with only the metadata
///    their own `#key: value` body directives carry
///    ([SubscriptionInfo.fromBody]); NOTHING is sent anywhere.
///  - For an http(s) URL the final upstream URL, the one-use client response
///    RAW public key and the FINAL resolved subscription/device header map
///    (spoofed device headers) are each sealed (X25519 + HKDF-SHA256 +
///    ChaCha20-Poly1305, lib/backend/ghost_subscription_crypto.dart) to
///    the embedded server public key and travel as the hex query values
///    `a`/`b`/`h` of an inner `https://[ghostSubscriptionServerHost]/gh`
///    URL. Nothing sensitive ever appears in plaintext outside that
///    encrypted URL.
///  - The one GET goes DIRECTLY (plain [http.Client]) to the Yandex
///    wrapper `https://[ghostSubscriptionYandexHost]/translate` with
///    `url` = the whole inner URL (percent-encoded as a query value) and
///    `lang` = `ru-en`. It NEVER touches the app's local inbound, Clash
///    API, system proxy or any native Android channel. The outer request
///    carries ONLY `Accept: text/plain` - no identity/device headers
///    leave the encrypted envelope.
///  - A NEW one-use X25519 request/response key pair is generated per
///    fetch; the server seals the JSON envelope
///    `{status: int, body: String, headers: Map of String}` back to the
///    client public key decrypted from `b` and answers 200 with the
///    (lower/upper-case) hex ciphertext either as the plain body or as
///    the only content of the Yandex Translate page's `<pre>` element.
///    [extractGhostCiphertext] tries the plain-hex body first and then
///    regex-scans `<pre>` elements (no HTML parser dependency): their
///    contents are whitespace-stripped, must strict-decode as hex and
///    must decode to at least 60 bytes (the sealed-box minimum, 120+
///    hex characters), so page-furniture hex fragments never win.
///    Non-qualifying bodies (no such `<pre>`, non-hex or too-short
///    contents) and failed authentication throw [FormatException].
///  - A non-2xx OUTER status throws `Exception('HTTP <status>')` like the
///    direct fetcher; then the envelope is opened, non-2xx envelope
///    statuses throw the same `Exception('HTTP <status>')`, and a 2xx
///    envelope yields `SubscriptionFetchResult(body, info)` with
///    [SubscriptionInfo.fromHeaders] . [SubscriptionInfo.mergedWithBody]
///    - so profile titles, announcements, userinfo, portal/support URLs
///    and body directives all survive the encrypted tunnel.
///
/// Caller parameters mirror the direct fetcher: [client] stays open when
/// the caller passed one (only an internally created one is closed in
/// `finally`), [timeout] bounds the single outer GET, and
/// [serverPublicKeyBase64] defaults to the production key (tests pass
/// their own generated one).
Future<SubscriptionFetchResult> fetchWhitelistSubscriptionInput(
  String input, {
  required Map<String, String> identityHeaders,
  http.Client? client,
  Duration timeout = const Duration(seconds: 30),
  String serverPublicKeyBase64 = ghostSubscriptionServerPublicKeyBase64,
  String? cryptPrivateKeyBase64,
}) async {
  final String url = input.trim();
  if (isGhostCryptLink(url)) {
    // Decrypt first, then seal each candidate subscription URL through the
    // same whitelist transport; the first one that answers wins.
    final GhostCryptPayload payload = await decodeGhostCryptLink(
      url,
      privateKeyBase64: cryptPrivateKeyBase64,
    );
    Object? lastError;
    for (final String candidate in payload.urls) {
      try {
        final SubscriptionFetchResult result =
            await fetchWhitelistSubscriptionInput(
              candidate,
              identityHeaders: identityHeaders,
              client: client,
              timeout: timeout,
              serverPublicKeyBase64: serverPublicKeyBase64,
              cryptPrivateKeyBase64: cryptPrivateKeyBase64,
            );
        return SubscriptionFetchResult(
          body: result.body,
          info: result.info,
          suggestedName: payload.name,
        );
      } catch (error) {
        lastError = error;
      }
    }
    throw Exception(
      'No encrypted subscription URL answered'
      '${lastError == null ? '' : ': $lastError'}',
    );
  }
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    return SubscriptionFetchResult(
      body: input,
      info: SubscriptionInfo.fromBody(input),
    );
  }
  // Same shape as the direct fetcher: only absolute http(s) URLs with a
  // host are fetchable at all (the error text mirrors
  // [fetchSubscription]).
  final Uri? upstreamUri = Uri.tryParse(url);
  if (upstreamUri == null ||
      (upstreamUri.scheme != 'http' && upstreamUri.scheme != 'https') ||
      upstreamUri.host.isEmpty) {
    throw Exception('Not a valid http(s) URL: $url');
  }

  final bool ownsClient = client == null;
  final http.Client effectiveClient = client ?? http.Client();
  try {
    // Device identity headers travel only inside the encrypted envelope.
    final Map<String, String> headers = identityHeaders;
    final SimplePublicKey serverKey = importGhostRawPublicKey(
      Uint8List.fromList(base64.decode(serverPublicKeyBase64)),
    );

    // One-use request/response key pair: its RAW public key is sealed as
    // `b`; the same key pair opens the response sealed back to it.
    final GhostRequestKeyPair keyPair = await generateGhostRequestKeyPair();
    final String a = await sealGhostBoxHex(utf8.encode(url), serverKey);
    final String b = await sealGhostBoxHex(
      ghostRawPublicKeyOf(keyPair.publicKey),
      serverKey,
    );
    final String h = await sealGhostBoxHex(
      utf8.encode(jsonEncode(headers)),
      serverKey,
    );
    final Uri inner = Uri.https(
      ghostSubscriptionServerHost,
      '/gh',
      <String, String>{'a': a, 'b': b, 'h': h},
    );
    final Uri outer = Uri.https(
      ghostSubscriptionYandexHost,
      ghostSubscriptionYandexPath,
      <String, String>{
        'url': inner.toString(),
        'lang': ghostSubscriptionYandexLang,
      },
    );

    // The single, direct outer GET. Only Accept: text/plain - the
    // identity headers exist solely inside the encrypted `h`.
    final http.Response response = await effectiveClient
        .get(outer, headers: const <String, String>{'Accept': 'text/plain'})
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('HTTP ${response.statusCode}');
    }
    // The ciphertext arrives either as plain hex or embedded in the
    // Yandex Translate page's <pre> wrapper; [extractGhostCiphertext]
    // handles both with strict hex validation only - no HTML parser.
    // Anything else throws before any crypto work.
    final Uint8List plaintext = await openGhostBoxHex(
      extractGhostCiphertext(response.body),
      keyPair.keyPair,
    );
    final GhostSubscriptionEnvelope envelope =
        GhostSubscriptionEnvelope.fromJson(utf8.decode(plaintext));
    if (envelope.status < 200 || envelope.status >= 300) {
      throw Exception('HTTP ${envelope.status}');
    }
    return SubscriptionFetchResult(
      body: envelope.body,
      info: SubscriptionInfo.fromHeaders(envelope.headers)
          .mergedWithBody(envelope.body),
    );
  } finally {
    if (ownsClient) {
      effectiveClient.close();
    }
  }
}
