// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimplePublicKey;
import 'package:http/http.dart' as http;

import 'crypt_links.dart';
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

/// Loads subscription content for [input] in WHITELIST mode, mirroring
/// [fetchSubscriptionInput] but fetching the upstream subscription through
/// the encrypted Ghost subscription-server protocol, tunneled directly
/// through the Yandex Translate page cover.
///
///  - Literal (non-URL) payloads - e.g. a `happ://add/<base64 share link>`
///    that wraps config text - are returned as-is with only the metadata
///    their own `#key: value` body directives carry
///    ([SubscriptionInfo.fromBody]); NOTHING is sent anywhere.
///  - For a URL (after local crypt-link resolution) the final upstream
///    URL, the one-use client response RAW public key and the FINAL
///    resolved subscription/device header map (crypt-link User-Agent,
///    spoofed device headers) are each sealed (X25519 + HKDF-SHA256 +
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
///    client public key decrypted from `b` and answers 200 with a body
///    that is ONLY the (lower/upper-case) hex ciphertext. This module
///    treats that body verbatim as ciphertext: no HTML parsing, no
///    translation extraction - non-hex, malformed or tampered bodies and
///    failed authentication throw [FormatException].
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
}) async {
  final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(input);
  if (resolved.url == null) {
    final String body = resolved.content ?? '';
    return SubscriptionFetchResult(
      body: body,
      info: SubscriptionInfo.fromBody(body),
    );
  }
  final String url = resolved.url!;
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
    // Exactly like the direct fetcher: the final header map keeps the
    // crypt-link's client User-Agent (resolved locally, never sent to
    // Yandex in plaintext) and the identity/device headers.
    final Map<String, String> headers = subscriptionHeaders(
      identityHeaders,
      input,
    );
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
    // The body is the hex ciphertext, verbatim. No HTML parsing, no tag
    // stripping, no translation parsing: anything else throws here.
    final Uint8List plaintext = await openGhostBoxHex(
      response.body.trim(),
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
