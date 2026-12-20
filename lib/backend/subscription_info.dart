// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;

/// Quota/subscription metadata carried by proxy subscription responses.
///
/// Mirrors the de-facto proxy-client standard and the Happ meta protocol:
/// servers describe traffic usage in a `subscription-userinfo` response
/// header, hand out web pages in `profile-web-page-url` / `support-url`,
/// and name/announce the subscription through `profile-title` / `announce`.
/// The same keys may also travel as `#key: value` comment lines inside the
/// body (see [mergedWithBody]); header values win over body directives.
/// Text values may be Base64-encoded behind a `base64:` prefix.
///
///  - `subscription-userinfo: upload=1; download=2; total=3;
///    expire=1700000000` (byte counters in seconds since the epoch for
///    `expire`; unknown keys are ignored),
///  - `profile-web-page-url` / `support-url`: absolute http(s) URLs only
///    (any other scheme is dropped so it can never reach the opener),
///  - `profile-title` / `announce`: display text, plain or `base64:`-prefixed.
///
/// All fields are optional; [SubscriptionInfo.none] is the "nothing known"
/// value and a stored [Profile] without a subscription carries it.
class SubscriptionInfo {
  const SubscriptionInfo({
    this.upload,
    this.download,
    this.total,
    this.expire,
    this.portalUrl,
    this.supportUrl,
    this.title,
    this.announce,
  });

  /// The constant "no subscription metadata" value (every field null).
  static const SubscriptionInfo none = SubscriptionInfo();

  /// Bytes uploaded so far, from `subscription-userinfo`'s `upload` key.
  final int? upload;

  /// Bytes downloaded so far, from `subscription-userinfo`'s `download` key.
  final int? download;

  /// Total traffic quota in bytes (from `subscription-userinfo`'s `total`
  /// key). A zero or absent quota means "unlimited"; derived getters treat
  /// `total <= 0` as unlimited.
  final int? total;

  /// Quota reset/expiry instant, from `subscription-userinfo`'s `expire`
  /// key (unix time; see [SubscriptionInfo.fromHeaders] for seconds vs.
  /// milliseconds disambiguation). Null means "no known expiry".
  final DateTime? expire;

  /// User-facing portal page from the `profile-web-page-url` response
  /// header. Always http(s); null when absent or not http(s).
  final String? portalUrl;

  /// Support/contact page from the `support-url` response header. Always
  /// http(s); null when absent or not http(s).
  final String? supportUrl;

  /// Provider-supplied subscription title from the `profile-title` header
  /// (or a `#profile-title:` body directive). Used to name a newly added
  /// subscription and shown next to the user's own profile name.
  final String? title;

  /// Short announcement text from the `announce` header (or a
  /// `#announce:` body directive): plain text or `base64:`-prefixed.
  final String? announce;

  /// Parses the metadata out of a subscription response's headers.
  ///
  /// Expected headers (case-insensitive; `package:http` lowercases keys but
  /// the lookup here tolerates any casing anyway):
  ///
  ///  - `subscription-userinfo`: `upload=1; download=2; total=3; expire=...`
  ///    - values are parsed with `int.tryParse`; malformed pairs
  ///      (no `=`, empty value, non-numeric) and unknown keys are ignored;
  ///    - `expire` is unix time: values `>= 1e11` are milliseconds
  ///      (a 5-digit+ seconds value would date past year 5138, far beyond
  ///      any plausible server value, so the magnitude disambiguates),
  ///      everything smaller is seconds; both land in a local [DateTime].
  ///  - `profile-web-page-url` / `support-url`: accepted only when
  ///    [Uri.tryParse] yields an absolute http(s) URL with a non-empty
  ///    host, otherwise the field stays null (so a non-http scheme can
  ///    never reach the URL opener).
  factory SubscriptionInfo.fromHeaders(Map<String, String> headers) {
    String? userInfo;
    String? portal;
    String? support;
    String? title;
    String? announce;
    for (final MapEntry<String, String> entry in headers.entries) {
      switch (entry.key.toLowerCase()) {
        case 'subscription-userinfo':
          userInfo = entry.value;
        case 'profile-web-page-url':
          portal = entry.value;
        case 'support-url':
          support = entry.value;
        case 'profile-title':
          title = _metaValue(entry.value);
        case 'announce':
          announce = _metaValue(entry.value);
      }
    }

    int? upload;
    int? download;
    int? total;
    DateTime? expire;
    if (userInfo != null) {
      for (final String pair in userInfo.split(';')) {
        final String trimmed = pair.trim();
        if (trimmed.isEmpty) {
          continue;
        }
        // key=value: split on the FIRST '=' so stray '=' inside the value
        // cannot corrupt the key.
        final int eq = trimmed.indexOf('=');
        if (eq <= 0) {
          // No separator, or an empty key: malformed, ignored.
          continue;
        }
        final String key = trimmed.substring(0, eq).trim();
        final int? value = int.tryParse(trimmed.substring(eq + 1).trim());
        if (value == null) {
          continue;
        }
        switch (key.toLowerCase()) {
          case 'upload':
            upload = value;
          case 'download':
            download = value;
          case 'total':
            total = value;
          case 'expire':
            // >= 1e11 cannot be seconds within any sane epoch window, so
            // treat the value as milliseconds; otherwise seconds.
            final int ms = value >= 100000000000 ? value : value * 1000;
            expire = DateTime.fromMillisecondsSinceEpoch(ms);
        }
      }
    }

    return SubscriptionInfo(
      upload: upload,
      download: download,
      total: total,
      expire: expire,
      portalUrl: _onlyHttp(portal),
      supportUrl: _onlyHttp(support),
      title: title,
      announce: announce,
    );
  }

  /// Reads the metadata a provider embeds in the subscription body as
  /// `#key: value` comment lines (the Happ meta protocol), currently
  /// `#profile-title:` and `#announce:`. Header values always win: a field
  /// already set on this instance is never overwritten.
  SubscriptionInfo mergedWithBody(String body) {
    String? bodyTitle;
    String? bodyAnnounce;
    for (final String rawLine in const LineSplitter().convert(body)) {
      final String line = rawLine.trim();
      if (!line.startsWith('#')) {
        continue;
      }
      final String directive = line.substring(1).trim();
      final int colon = directive.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      final String key = directive.substring(0, colon).trim().toLowerCase();
      final String value = directive.substring(colon + 1);
      switch (key) {
        case 'profile-title':
          bodyTitle ??= _metaValue(value);
        case 'announce':
          bodyAnnounce ??= _metaValue(value);
      }
    }
    if (bodyTitle == null && bodyAnnounce == null) {
      return this;
    }
    return SubscriptionInfo(
      upload: upload,
      download: download,
      total: total,
      expire: expire,
      portalUrl: portalUrl,
      supportUrl: supportUrl,
      title: title ?? bodyTitle,
      announce: announce ?? bodyAnnounce,
    );
  }

  /// The metadata carried by a subscription body alone (no response
  /// headers, e.g. decrypted crypt links and pasted payloads).
  factory SubscriptionInfo.fromBody(String body) => none.mergedWithBody(body);

  /// Restores the value encoded by [toJson]; unknown shapes degrade to the
  /// null-field default (never throws).
  factory SubscriptionInfo.fromJson(Map<String, Object?> json) {
    final Object? expireRaw = json['expire'];
    if (json['upload'] is! int && json['upload'] != null) {
      return none;
    }
    if (json['download'] is! int && json['download'] != null) {
      return none;
    }
    if (json['total'] is! int && json['total'] != null) {
      return none;
    }
    return SubscriptionInfo(
      upload: json['upload'] as int?,
      download: json['download'] as int?,
      total: json['total'] as int?,
      expire: expireRaw is String ? DateTime.tryParse(expireRaw) : null,
      portalUrl: _onlyHttp(json['portalUrl'] as String?),
      supportUrl: _onlyHttp(json['supportUrl'] as String?),
      title: json['title'] is String ? json['title'] as String : null,
      announce: json['announce'] is String ? json['announce'] as String : null,
    );
  }

  /// Encodes the value for [Profile.toJson]. Nulls are omitted so the
  /// stored blob carries only meaningful keys.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (upload != null) 'upload': upload,
      if (download != null) 'download': download,
      if (total != null) 'total': total,
      if (expire != null) 'expire': expire!.toIso8601String(),
      if (portalUrl != null) 'portalUrl': portalUrl,
      if (supportUrl != null) 'supportUrl': supportUrl,
      if (title != null) 'title': title,
      if (announce != null) 'announce': announce,
    };
  }

  /// True when headers carried NO subscription metadata at all.
  bool get isEmpty =>
      upload == null &&
      download == null &&
      total == null &&
      expire == null &&
      portalUrl == null &&
      supportUrl == null &&
      title == null &&
      announce == null;

  /// True when the response reported any traffic counter
  /// (`upload` / `download` / `total`).
  bool get hasQuota => upload != null || download != null || total != null;

  /// Bytes consumed (upload + download); only non-null when the response
  /// reported at least one direction.
  int? get usedBytes {
    if (upload == null && download == null) {
      return null;
    }
    return (upload ?? 0) + (download ?? 0);
  }

  /// `total - used`, floored at zero; null without a positive `total`
  /// (unlimited / unknown quota has no "remaining" answer).
  int? get remainingBytes {
    if (total == null || total! <= 0) {
      return null;
    }
    final int? used = usedBytes;
    if (used == null) {
      return null;
    }
    return math.max(0, total! - used);
  }

  /// Fraction of the quota consumed, clamped to 0..1; null without a
  /// positive `total`.
  double? get usedFraction {
    if (total == null || total! <= 0) {
      return null;
    }
    final int? used = usedBytes;
    if (used == null) {
      return null;
    }
    return (used / total!).clamp(0.0, 1.0);
  }

  /// Days until [expire] at [now], rounded UP (a partial day still counts
  /// as a full remaining day); null without an expiry, and the value goes
  /// negative once the deadline passed.
  int? daysLeftAt(DateTime now) {
    final DateTime? at = expire;
    if (at == null) {
      return null;
    }
    final int diffMs = at.difference(now).inMilliseconds;
    // Ceil for the future (partial day rounds up to 1), floor for the past
    // (days since expiry go negative, partial past-day rounds to -1..0
    // towards minus infinity via `~/` - e.g. 12h past = -1).
    if (diffMs >= 0) {
      return (diffMs / Duration.millisecondsPerDay).ceil();
    }
    return diffMs ~/ Duration.millisecondsPerDay;
  }

  /// True when the expiry has passed at [now]; false without an expiry.
  bool expiredAt(DateTime now) {
    final DateTime? at = expire;
    return at != null && !at.isAfter(now);
  }
}

/// Removes Happ display-only body directives before the remaining payload is
/// handed to the proxy/config parser. Keeping them in [SubscriptionInfo] is
/// useful, but they are not part of a sing-box JSON document or an encoded
/// subscription blob. In particular, a `#announce:` line before JSON and a
/// line-wrapped Base64 subscription must not make the importer fall through
/// to the misleading "Expected a JSON object" validation error.
///
/// Unknown comments stay untouched: only directives this app consumes are
/// removed. Line order and all payload text are otherwise preserved.
String stripSubscriptionMetaDirectives(String body) {
  return const LineSplitter()
      .convert(body)
      .where((String line) => !_isDisplayMetaDirective(line))
      .join('\n');
}

bool _isDisplayMetaDirective(String rawLine) {
  final String line = rawLine.trim();
  if (!line.startsWith('#')) {
    return false;
  }
  final String directive = line.substring(1).trim();
  final int colon = directive.indexOf(':');
  if (colon <= 0) {
    return false;
  }
  final String key = directive.substring(0, colon).trim().toLowerCase();
  return key == 'profile-title' || key == 'announce';
}

/// Accepts only absolute http(s) URLs with a non-empty host (what
/// [Uri.tryParse] calls `hasScheme` + `host.isNotEmpty`); anything else -
/// other schemes, relative refs, unparseable junk - becomes null.
String? _onlyHttp(String? raw) {
  if (raw == null) {
    return null;
  }
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null) {
    return null;
  }
  if ((uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
    return raw;
  }
  return null;
}

/// Decodes one meta directive value. A leading `base64:` (case-insensitive)
/// marks Base64-encoded UTF-8 text (the Happ meta protocol); everything else
/// is plain text. Undecodable Base64 falls back to the raw remainder so a
/// provider typo never hides the text entirely; blank values become null.
String? _metaValue(String? raw) {
  if (raw == null) {
    return null;
  }
  final String value = raw.trim();
  if (value.isEmpty) {
    return null;
  }
  if (value.toLowerCase().startsWith('base64:')) {
    final String payload = value.substring('base64:'.length).trim();
    if (payload.isEmpty) {
      return null;
    }
    try {
      return utf8.decode(
        base64.decode(base64.normalize(payload)),
        allowMalformed: true,
      );
    } catch (_) {
      return payload;
    }
  }
  return value;
}
