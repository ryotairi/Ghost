// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:http/http.dart' as http;

import 'crypt_links.dart';
import 'subscription_info.dart';

/// A subscription GET's body plus the metadata parsed from its headers.
///
/// The body is the (possibly sing-box-shaped) config the profile stores;
/// [info] is what the server described about traffic/time/contacts in the
/// response headers (see [SubscriptionInfo]).
class SubscriptionFetchResult {
  const SubscriptionFetchResult({required this.body, required this.info});

  /// Raw response body as text.
  final String body;

  /// Subscription metadata parsed from the response headers.
  final SubscriptionInfo info;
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

/// Loads subscription content for [input], which may be a plain http(s)
/// subscription URL or a Happ/v2RayTun crypt link (resolved fully locally).
/// For crypt links the User-Agent is replaced with the matching client's
/// ([happUserAgent] or [v2RayTunUserAgent]) so providers that gate on the
/// importing app keep serving the full profile list; identity headers other
/// than the User-Agent (HWID, device model/OS) are always forwarded.
///
/// Literal (non-URL) payloads - e.g. a `happ://add/<base64 share link>` that
/// wraps config text instead of a remote URL - are returned as-is with only
/// the metadata their own `#key: value` body directives carry
/// ([SubscriptionInfo.fromBody]), and crypt-linked http(s) URLs are fetched
/// with every response header parsed normally.
Future<SubscriptionFetchResult> fetchSubscriptionInput(
  String input, {
  required Map<String, String> identityHeaders,
}) async {
  final ResolvedSubscriptionInput resolved = resolveSubscriptionInput(input);
  if (resolved.url != null) {
    return fetchSubscription(
      resolved.url!,
      headers: subscriptionHeaders(identityHeaders, input),
    );
  }
  final String body = resolved.content ?? '';
  return SubscriptionFetchResult(
    body: body,
    info: SubscriptionInfo.fromBody(body),
  );
}
