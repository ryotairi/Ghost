// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:http/http.dart' as http;

import 'ghost_crypt.dart';
import 'subscription_info.dart';

/// A subscription GET's body plus the metadata parsed from its headers.
///
/// The body is the (possibly sing-box-shaped) config the profile stores;
/// [info] is what the server described about traffic/time/contacts in the
/// response headers (see [SubscriptionInfo]).
class SubscriptionFetchResult {
  const SubscriptionFetchResult({
    required this.body,
    required this.info,
    this.suggestedName,
  });

  /// Raw response body as text.
  final String body;

  /// Subscription metadata parsed from the response headers.
  final SubscriptionInfo info;

  /// Optional profile title carried by a `ghost://crypt1/...` link's
  /// plaintext `name`. Null for ordinary subscription fetches; the add
  /// dialog uses it only when the user leaves the profile name empty.
  final String? suggestedName;
}

/// GETs [url] and returns the body together with the subscription metadata
/// (userinfo, portal, support, title, announce) carried in the HTTP response
/// headers - unlike the body, headers cannot be re-derived later, which is
/// exactly why they are captured here on every successful fetch
/// (see [SubscriptionInfo.fromHeaders] for the exact header names). Metadata
/// a provider embeds as `#key: value` body directives fills in whatever the
/// headers left empty ([SubscriptionInfo.mergedWithBody]).
///
/// Contract mirrors the existing remote-config fetcher:
///  - [url] must parse to an absolute http(s) URL with a host, otherwise
///    the same `Not a valid http(s) URL: $url` error is thrown;
///  - non-2xx replies throw the same `HTTP <status>` error;
///  - the request times out after [timeout];
///  - a [client] the caller passed is left open (the caller closes it);
///    only a client this function created is closed.
Future<SubscriptionFetchResult> fetchSubscription(
  String url, {
  required Map<String, String> headers,
  http.Client? client,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw Exception('Not a valid http(s) URL: $url');
  }
  final bool ownsClient = client == null;
  final http.Client effectiveClient = client ?? http.Client();
  try {
    final http.Response response = await effectiveClient
        .get(uri, headers: headers)
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('HTTP ${response.statusCode}');
    }
    return SubscriptionFetchResult(
      body: response.body,
      info: SubscriptionInfo.fromHeaders(response.headers)
          .mergedWithBody(response.body),
    );
  } finally {
    if (ownsClient) {
      effectiveClient.close();
    }
  }
}

/// Loads subscription content for [input]: an http(s) subscription URL is
/// fetched with [identityHeaders], a `ghost://crypt1/...` link is decrypted
/// and its `urls` are tried in fail-over order (the first successful
/// response wins), while any other non-URL payload is treated as literal
/// subscription/config text (no fetch, metadata only from its own
/// `#key: value` body directives, [SubscriptionInfo.fromBody]).
///
/// [cryptPrivateKeyBase64] overrides the embedded install private key for
/// the crypt path (tests/tooling only); production calls omit it.
Future<SubscriptionFetchResult> fetchSubscriptionInput(
  String input, {
  required Map<String, String> identityHeaders,
  String? cryptPrivateKeyBase64,
}) async {
  final String text = input.trim();
  if (isGhostCryptLink(text)) {
    return _fetchGhostCryptSubscription(
      text,
      identityHeaders: identityHeaders,
      privateKeyBase64: cryptPrivateKeyBase64,
    );
  }
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return fetchSubscription(text, headers: identityHeaders);
  }
  return SubscriptionFetchResult(
    body: input,
    info: SubscriptionInfo.fromBody(input),
  );
}

/// Decrypts [link] and GETs its `urls` in order, returning the first
/// successful response annotated with the link's optional profile title.
Future<SubscriptionFetchResult> _fetchGhostCryptSubscription(
  String link, {
  required Map<String, String> identityHeaders,
  String? privateKeyBase64,
}) async {
  final GhostCryptPayload payload = await decodeGhostCryptLink(
    link,
    privateKeyBase64: privateKeyBase64,
  );
  Object? lastError;
  for (final String url in payload.urls) {
    try {
      final SubscriptionFetchResult result = await fetchSubscription(
        url,
        headers: identityHeaders,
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
