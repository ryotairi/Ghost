// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'app_settings.dart';

/// One published Ghost release from the public Forgejo instance
/// (`https://source.extera.xyz/rustyraven/Ghost`), reduced to the fields the
/// update UI needs.
class ForgejoRelease {
  const ForgejoRelease({
    required this.tagName,
    required this.name,
    required this.body,
    required this.htmlUrl,
  });

  /// Version tag (`tag_name`), trimmed - e.g. `v1.2.3`.
  final String tagName;

  /// Release title; falls back to [tagName] when the API omits one.
  final String name;

  /// Release notes body (possibly empty); not shown by the update dialog.
  final String body;

  /// Web page of the release; opened by the Download action.
  final String htmlUrl;
}

/// A newer stable release found for the installed app version.
class AppUpdate {
  const AppUpdate({required this.currentVersion, required this.release});

  /// The installed version the release was compared against.
  final String currentVersion;

  /// The newer stable release.
  final ForgejoRelease release;
}

/// Resolves the installed app version (a Dart-version-style string such as
/// `1.2.3`). A distinct name from device_identity's AppVersionResolver.
typedef UpdateVersionResolver = Future<String> Function();

/// Loads the latest stable release; [proxy] routes the request through a
/// local HTTP-capable inbound, null means a direct request.
typedef ForgejoReleaseLoader = Future<ForgejoRelease?> Function({
  LocalInbound? proxy,
});

/// Public releases API of the Ghost repository on source.extera.xyz.
const String forgejoReleasesUrl =
    'https://source.extera.xyz/api/v1/repos/rustyraven/Ghost/releases?limit=20';

/// Default [UpdateVersionResolver]: the installed version from
/// `package_info_plus`.
Future<String> resolveInstalledAppVersion() async {
  final PackageInfo info = await PackageInfo.fromPlatform();
  return info.version;
}

/// Whether [candidate] is a newer version than [current].
///
/// Both sides are trimmed and may carry a leading `v`/`V`; numeric dot
/// components compare numerically (so `1.10` > `1.9`, missing components are
/// zero) and `+build` metadata is ignored. A stable candidate beats a
/// same-core prerelease current; prerelease candidates are never offered.
/// Malformed or blank input returns false instead of throwing.
bool isNewerAppVersion(String candidate, String current) {
  final _ParsedVersion? next = _ParsedVersion.tryParse(candidate);
  if (next == null || next.prerelease) {
    return false;
  }
  final _ParsedVersion? installed = _ParsedVersion.tryParse(current);
  if (installed == null) {
    return false;
  }
  final int comparison = _compareComponents(
    next.components,
    installed.components,
  );
  if (comparison != 0) {
    return comparison > 0;
  }
  // Same core: only a stable candidate over a prerelease current is newer.
  return installed.prerelease;
}

/// Picks the local inbound an update request may tunnel through: the first
/// enabled inbound with a valid port that speaks `http`, otherwise the first
/// equivalent `mixed` inbound. Socks is never usable for HTTP requests.
///
/// This only reads the CURRENT settings; callers must additionally require a
/// connected running tunnel before using the returned inbound.
LocalInbound? updateProxyInbound(List<LocalInbound> inbounds) {
  LocalInbound? mixed;
  for (final LocalInbound inbound in inbounds) {
    if (!inbound.enabled || !LocalInbound.isValidPort(inbound.port)) {
      continue;
    }
    if (inbound.type == 'http') {
      return inbound;
    }
    if (inbound.type == 'mixed' && mixed == null) {
      mixed = inbound;
    }
  }
  return mixed;
}

/// Fetches the newest stable release from [forgejoReleasesUrl].
///
/// [proxy] selects a local HTTP/mixed inbound: the request then owns an
/// `IOClient(HttpClient())` whose `findProxy` returns only
/// `PROXY host:port`, so a failure can never silently fall back to a direct
/// request. Inbound username/password are registered as proxy credentials for
/// exactly that local host/port.
///
/// [client] is for deterministic tests and is DIRECT-ONLY: it is caller-owned
/// (never closed here) and cannot be combined with [proxy]. Without either,
/// the request owns and closes its own `http.Client`.
///
/// Non-2xx responses and malformed payloads throw; a well-formed array with
/// no usable stable release returns null. Drafts and prereleases are skipped.
Future<ForgejoRelease?> fetchLatestForgejoRelease({
  LocalInbound? proxy,
  http.Client? client,
}) async {
  if (proxy != null && client != null) {
    throw ArgumentError(
      'a caller-supplied test client cannot be combined with a proxy inbound',
    );
  }
  final Uri uri = Uri.parse(forgejoReleasesUrl);
  final http.Client? ownedClient = client == null && proxy == null
      ? http.Client()
      : null;
  IOClient? proxyClient;
  final http.Client effective;
  if (proxy != null) {
    final String host = _proxyHost(proxy.listen);
    final HttpClient httpClient = HttpClient()
      ..findProxy = ((Uri _) => 'PROXY ${_proxyAuthority(host, proxy.port)}');
    if (proxy.username.isNotEmpty) {
      httpClient.addProxyCredentials(
        host,
        proxy.port,
        'Basic',
        HttpClientBasicCredentials(proxy.username, proxy.password),
      );
    }
    proxyClient = IOClient(httpClient);
    effective = proxyClient;
  } else {
    effective = client ?? ownedClient!;
  }

  try {
    final http.Response response = await effective
        .get(uri, headers: <String, String>{'Accept': 'application/json'})
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw HttpException(
        'Forgejo releases request failed with HTTP ${response.statusCode}',
        uri: uri,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (error) {
      throw FormatException('Malformed Forgejo releases payload: $error');
    }
    if (decoded is! List) {
      throw const FormatException(
        'Malformed Forgejo releases payload: expected a JSON array',
      );
    }
    for (final Object? entry in decoded) {
      if (entry is! Map) {
        continue;
      }
      final ForgejoRelease? release = _parseRelease(entry);
      if (release != null) {
        return release;
      }
    }
    return null;
  } finally {
    if (proxyClient != null) {
      proxyClient.close();
    }
    if (ownedClient != null) {
      ownedClient.close();
    }
  }
}

/// Parses one array entry into a stable, usable release, or null when the
/// entry is a draft/prerelease, carries no tag, or has no usable web URL.
ForgejoRelease? _parseRelease(Map<Object?, Object?> entry) {
  if (entry['draft'] == true || entry['prerelease'] == true) {
    return null;
  }
  final Object? rawTag = entry['tag_name'];
  if (rawTag is! String || rawTag.trim().isEmpty) {
    return null;
  }
  final String tagName = rawTag.trim();
  final Object? rawUrl = entry['html_url'];
  if (rawUrl is! String || !_isUsableReleaseUrl(rawUrl.trim())) {
    return null;
  }
  final Object? rawName = entry['name'];
  final String trimmedName = rawName is String ? rawName.trim() : '';
  final Object? rawBody = entry['body'];
  return ForgejoRelease(
    tagName: tagName,
    name: trimmedName.isEmpty ? tagName : trimmedName,
    body: rawBody is String ? rawBody : '',
    htmlUrl: rawUrl.trim(),
  );
}

/// Whether [url] is an http(s) URL with a host, i.e. something the platform
/// URL opener accepts.
bool _isUsableReleaseUrl(String url) {
  final Uri? uri = Uri.tryParse(url);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// The normalized request host for a local inbound listen address: an empty
/// or wildcard IPv4 address becomes 127.0.0.1, the unspecified IPv6 address
/// becomes ::1, and surrounding brackets are stripped.
String _proxyHost(String listen) {
  String host = listen.trim();
  if (host.isEmpty || host == '0.0.0.0') {
    return '127.0.0.1';
  }
  if (host == '::' || host == '[::]') {
    return '::1';
  }
  if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
    host = host.substring(1, host.length - 1);
  }
  return host;
}

/// The proxy authority for [host]:[port], bracketing IPv6 literals.
String _proxyAuthority(String host, int port) {
  return host.contains(':') ? '[$host]:$port' : '$host:$port';
}

/// One parsed version: numeric dot components plus a prerelease flag.
class _ParsedVersion {
  const _ParsedVersion({required this.components, required this.prerelease});

  final List<int> components;

  /// Whether a non-empty `-suffix` was present; the suffix itself is not
  /// compared (only "stable beats same-core prerelease" matters here).
  final bool prerelease;

  /// Parses `v1.2.3-rc.1+build`, returning null for blank or malformed
  /// versions.
  static _ParsedVersion? tryParse(String raw) {
    String text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    if (text.startsWith('v') || text.startsWith('V')) {
      text = text.substring(1).trim();
    }
    if (text.isEmpty) {
      return null;
    }
    // Build metadata is irrelevant to ordering.
    final int buildIndex = text.indexOf('+');
    if (buildIndex >= 0) {
      text = text.substring(0, buildIndex);
    }
    bool prerelease = false;
    final int prereleaseIndex = text.indexOf('-');
    if (prereleaseIndex >= 0) {
      prerelease = true;
      text = text.substring(0, prereleaseIndex);
    }
    if (text.isEmpty) {
      return null;
    }
    final List<int> components = <int>[];
    for (final String part in text.split('.')) {
      if (part.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(part)) {
        return null;
      }
      final int? value = int.tryParse(part);
      if (value == null) {
        return null;
      }
      components.add(value);
    }
    return _ParsedVersion(components: components, prerelease: prerelease);
  }
}

/// Numeric comparison of dot components, padding the shorter side with
/// zeros so a missing component counts as 0.
int _compareComponents(List<int> a, List<int> b) {
  final int length = a.length > b.length ? a.length : b.length;
  for (int i = 0; i < length; i++) {
    final int left = i < a.length ? a[i] : 0;
    final int right = i < b.length ? b[i] : 0;
    if (left != right) {
      return left.compareTo(right);
    }
  }
  return 0;
}

/// Production check: resolves the installed version, loads the latest stable
/// release (directly, or through [proxy]), and returns an [AppUpdate] only
/// when the release tag is newer. Loader/network exceptions propagate for the
/// caller to map to direct-vs-proxy and silent-vs-manual behavior.
class AppUpdateChecker {
  const AppUpdateChecker({
    this.resolveVersion = resolveInstalledAppVersion,
    this.loadRelease = fetchLatestForgejoRelease,
  });

  /// Resolves the installed app version.
  final UpdateVersionResolver resolveVersion;

  /// Loads the latest stable release; receives exactly the supplied proxy.
  final ForgejoReleaseLoader loadRelease;

  Future<AppUpdate?> check({LocalInbound? proxy}) async {
    final String current = (await resolveVersion()).trim();
    if (current.isEmpty) {
      return null;
    }
    final ForgejoRelease? release = await loadRelease(proxy: proxy);
    if (release == null) {
      return null;
    }
    if (!isNewerAppVersion(release.tagName, current)) {
      return null;
    }
    return AppUpdate(currentVersion: current, release: release);
  }
}
