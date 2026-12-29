// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_settings.dart';

/// Subscription and share-link parsing: converts subscription text (share
/// links, base64-encoded link lists, or JSON configs) into sing-box outbound
/// objects and WireGuard ENDPOINT objects (the sing-box-extended engine only
/// accepts WireGuard as a top-level endpoint, never as an outbound type).
///
/// Semantics intentionally mirror the share-link import behavior of Exclave:
/// every proxy becomes a complete sing-box outbound (or endpoint, see
/// [ParsedProxy.isEndpoint]) object, and the results are wrapped into a
/// runnable config by [buildSingboxConfig].

/// A single proxy parsed out of subscription content.
class ParsedProxy {
  const ParsedProxy({
    required this.name,
    required this.type,
    required this.outbound,
    this.isEndpoint = false,
  });

  /// Proxy display name; mirrors `tag` in [outbound].
  final String name;

  /// sing-box outbound (or endpoint) type, e.g. `vless`, `vmess`,
  /// `shadowsocks`, `wireguard`.
  final String type;

  /// Complete sing-box outbound JSON object with `tag` == [name]. When
  /// [isEndpoint] is true this carries a wireguard ENDPOINT map instead
  /// (sing-box-extended rejects `type: "wireguard"` outbounds), and it must
  /// go into the config's top-level `endpoints` array.
  final Map<String, Object?> outbound;

  /// Whether [outbound] is a sing-box ENDPOINT (placed in the top-level
  /// `endpoints` array) rather than a regular outbound; a selector outbound
  /// can still reference the endpoint's tag.
  final bool isEndpoint;
}

/// A single wrapper (limiter) outbound parsed out of subscription content.
///
/// Wrapper outbounds are routing layers, not selectable proxies: the
/// sing-box-extended limiter types (`bandwidth-limiter`, `connection-limiter`,
/// `traffic-limiter`, `rate-limiter`) sit on top of the real proxies and
/// forward through their own `route.final`. [buildSingboxConfig] keeps them
/// as a chain above the generated `proxy` selector and never lists them among
/// the selectable servers.
class ParsedWrapper {
  const ParsedWrapper({
    required this.tag,
    required this.type,
    required this.outbound,
  });

  /// Outbound tag; mirrors `tag` in [outbound].
  final String tag;

  /// sing-box-extended limiter outbound type, e.g. `bandwidth-limiter`.
  final String type;

  /// Complete sing-box outbound JSON object with `tag` == [tag]. Its `route`
  /// is replaced by [buildSingboxConfig] with a single `final` hop (its own
  /// rules are never imported), preserving every other field verbatim.
  final Map<String, Object?> outbound;
}

/// Proxies parsed from subscription text plus non-fatal warnings about the
/// content that was skipped.
class ParseResult {
  const ParseResult({
    required this.proxies,
    required this.warnings,
    this.wrappers = const <ParsedWrapper>[],
    this.wrapperEntryTag,
    this.routeFinal,
    this.routeRules = const <Object?>[],
    this.routeExtra = const <String, Object?>{},
  });

  /// Importable proxies, in the order they appear in the content.
  final List<ParsedProxy> proxies;

  /// Imported limiter wrapper outbounds ([ParsedWrapper]), in content order.
  /// They are routing layers, never selectable servers.
  final List<ParsedWrapper> wrappers;

  /// The raw top-level `route.final` string of a full config, when present.
  /// [buildSingboxConfig] follows it to the matching imported proxy, endpoint
  /// or wrapper instead of replacing it with the generated `proxy` selector.
  /// Null when the content has no string `route.final`.
  final String? routeFinal;

  /// Raw top-level `route.rules` entries from full configs, in input order.
  /// [buildSingboxConfig] copies them into the rebuilt route, remapping
  /// `outbound` tags to the rebuilt tags and dropping rules that reference an
  /// entry the rebuild does not carry.
  final List<Object?> routeRules;

  /// Other top-level `route` keys from full configs (`rule_set`,
  /// `auto_detect_interface`, `default_domain_resolver`, ...), with `final`
  /// and `rules` handled separately. [buildSingboxConfig] copies them into
  /// the rebuilt route so rule-set-based rules keep their definitions.
  final Map<String, Object?> routeExtra;

  /// The wrapper tag a full config's top-level `route.final` named, when it
  /// named an imported wrapper; [buildSingboxConfig] uses it to reconstruct
  /// the limiter chain order. Null for link-only imports.
  final String? wrapperEntryTag;

  /// Human readable notes about skipped or unparsable content.
  final List<String> warnings;
}

final RegExp _base64Charset = RegExp(r'^[A-Za-z0-9+/=_-]+$');

final RegExp _lineBreak = RegExp(r'\r?\n');

/// AmneziaWG header value (`h1`..`h4`): a bare number or a "N-M" range.
final RegExp _awgRangePattern = RegExp(r'^\d+(-\d+)?$');

/// Masque duration value: `N`, `N.N` with an ms/s/m/h unit.
final RegExp _durationPattern = RegExp(r'^\d+(\.\d+)?(ms|s|m|h)$');

/// Maximum accepted `vpn://` link length; larger payloads are skipped.
const int _maxVpnLinkLength = 64 * 1024;

/// Maximum plausible qCompress-decoded payload size for `vpn://` links: a
/// declared uncompressed length beyond this is rejected as "not a
/// qCompress stream" and the next decode fallback is tried.
const int _maxAmneziaPayloadBytes = 4 * 1024 * 1024;

/// Outbound types that import as proxies.
const Set<String> _supportedTypes = <String>{
  'vless',
  'vmess',
  'trojan',
  'shadowsocks',
  'hysteria2',
  'tuic',
  'socks',
  'http',
  'masque',
  // sing-box-extended native outbound; imported verbatim with its
  // room_url/key/transport/device_id and tuning fields.
  'jitsi',
  // sing-box-extended Jitsi TURN tunnel outbound; carries a KCP/Noise
  // stream through Jitsi TURN relays. Imported verbatim so a VLESS entry
  // can keep it as its `detour`.
  'jitsi-turn',
  // Native qWDTT client outbound (TURN + RTP-obfs + WireGuard/raw).
  'qwdtt',
  // sing-box-extended native DNS-tunnel outbound; imported verbatim with
  // its domain/resolvers and tuning fields. TLS is mandatory and the
  // outbound is TCP-only.
  'slipstream',
  // sing-box-extended native dnstt client outbound; imported verbatim with
  // its domain/public_key/transport and tuning fields. TCP only; TLS is
  // required only for transport "dot".
  'dnstt',
  // Built-in SSH outbound; carries TCP streams through an SSH session.
  'ssh',
};

/// Endpoint types that import as proxies: sing-box-extended only supports
/// these as ENDPOINT objects (top-level `endpoints` array), never as
/// outbounds; see [ParsedProxy.isEndpoint].
const Set<String> _supportedEndpointTypes = <String>{'wireguard'};

/// Config-envelope outbound types (not proxies); silently skipped.
const Set<String> _envelopeTypes = <String>{
  'selector',
  'urltest',
  'direct',
  'block',
  'dns',
};

/// sing-box-extended limiter outbound types. They are neither proxies nor
/// plain envelopes: they are imported as [ParsedWrapper] layers above the
/// generated `proxy` selector (see [buildSingboxConfig]).
const Set<String> _wrapperTypes = <String>{
  'bandwidth-limiter',
  'connection-limiter',
  'traffic-limiter',
  'rate-limiter',
};

/// Transport (stream) types that can be mapped to sing-box outbounds.
const Set<String> _transportTypes = <String>{
  '',
  'none',
  'tcp',
  'ws',
  'http',
  'grpc',
  'quic',
  'httpupgrade',
  'xhttp',
  'splithttp',
  'kcp',
};

const Map<String, String> _typeAliases = <String, String>{
  'ss': 'shadowsocks',
  'hy2': 'hysteria2',
};

/// Parses [text] (a pasted config, a remote subscription body, or raw share
/// links) into sing-box outbounds.
///
/// Supported formats:
/// - whole-text JSON: a sing-box config object with `outbounds` (and
///   `endpoints`), a JSON array of share-link strings, or xray-style flat
///   proxy objects with `protocol`;
/// - base64/base64url-encoded subscription blobs (padding is fixed up);
/// - one share link per line: `vless`, `vmess`, `trojan`, `ss` (SIP002 and
///   legacy), `hysteria2`/`hy2`, `tuic`, `socks`, `http`/`https`,
///   `wireguard`/`wg`/`awg`, AmneziaVPN `vpn`, `masque`, `slipstream`,
///   `dnstt`, `ssh`, and `ghost` (a base64/raw JSON outbound or whole
///   sing-box config).
///
/// WireGuard links (`wireguard`/`wg`/`awg`), Amnezia `vpn://` containers and
/// wireguard JSON objects become ENDPOINT proxies ([ParsedProxy.isEndpoint]):
/// the engine only supports WireGuard as an ENDPOINT type, so they land in
/// the config's top-level `endpoints` array. Everything else becomes an
/// outbound. sing-box-extended limiter outbounds (`bandwidth-limiter`,
/// `connection-limiter`, `traffic-limiter`, `rate-limiter`) are collected
/// into [ParseResult.wrappers] as routing layers instead of proxies; their
/// own `route.rules` are not imported (a warning says so).
///
/// Content that cannot be parsed is skipped and reported through
/// [ParseResult.warnings]; this function never throws.
ParseResult parseSubscriptionContent(String text) {
  final _ExtractState state = _ExtractState();

  final String trimmed = text.trim();
  if (trimmed.isEmpty) {
    state.warnings.add('Subscription content is empty.');
    return state.toResult();
  }

  // Whole-text JSON configs win over line-based parsing.
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    Object? decoded;
    bool isJson = false;
    try {
      decoded = jsonDecode(trimmed);
      isJson = true;
    } on FormatException {
      state.warnings.add(
        'Content is not valid JSON; trying share links instead.',
      );
    }
    if (isJson) {
      _extractFromJson(decoded, state);
      if (state.proxies.isEmpty) {
        state.warnings.add('JSON content contained no importable proxies.');
      }
      return state.toResult();
    }
  }

  // Some providers wrap a Base64 subscription at MIME-style line widths.
  // Decoding each line independently cannot work because only the combined
  // stream contains complete share links. Comments (including Happ metadata
  // directives) do not belong to that stream and are ignored here.
  final List<String> encodedLines = trimmed
      .split(_lineBreak)
      .map((String line) => line.trim())
      .where(
        (String line) =>
            line.isNotEmpty && !line.startsWith('#') && !line.startsWith('//'),
      )
      .toList();
  if (encodedLines.isNotEmpty && encodedLines.every(_base64Charset.hasMatch)) {
    final String? decoded = _tryDecodeBase64(encodedLines.join());
    if (decoded != null && decoded.contains('://')) {
      return parseSubscriptionContent(decoded);
    }
  }

  final List<String> lines = <String>[];
  _collectLines(trimmed, lines);

  for (int i = 0; i < lines.length; i++) {
    try {
      _parseShareLink(lines[i], state);
    } on Object {
      state.warnings.add('Skipped unparsable line: "${_snippet(lines[i])}".');
    }
  }

  if (state.proxies.isEmpty) {
    state.warnings.add('No supported proxies found.');
  }
  return state.toResult();
}

/// Mutable accumulator shared by the JSON/share-link parsing helpers so a
/// single pass can collect proxies, wrapper layers, warnings and the
/// wrapper entry tag a full config's `route.final` named.
class _ExtractState {
  final List<ParsedProxy> proxies = <ParsedProxy>[];
  final List<ParsedWrapper> wrappers = <ParsedWrapper>[];
  final List<String> warnings = <String>[];
  final List<Object?> routeRules = <Object?>[];
  final Map<String, Object?> routeExtra = <String, Object?>{};
  String? wrapperEntryTag;
  String? routeFinal;

  ParseResult toResult() => ParseResult(
    proxies: proxies,
    warnings: warnings,
    wrappers: wrappers,
    wrapperEntryTag: wrapperEntryTag,
    routeFinal: routeFinal,
    routeRules: List<Object?>.unmodifiable(routeRules),
    routeExtra: Map<String, Object?>.unmodifiable(routeExtra),
  );
}

/// Default port for the sing-box Clash API (`external_controller`).
///
/// Must stay in sync with the GUI defaults: `AppSettings.defaultClashApiUrl`
/// (`http://127.0.0.1:9090` in lib/backend/app_settings.dart) and
/// `ClashApiClient.defaultBaseUrl` (lib/backend/clash_api_client.dart).
const int defaultClashApiPort = 9090;

/// The tag of the FIRST non-local resolver inside a generated dns section
/// ([buildDnsSection]); the section's `final` field references it, which is
/// what pins that server as the default DNS transport for the whole box
/// (sing-box-extended dns/transport_manager.go). Later remote servers get
/// `dns-remote-2`, `dns-remote-3`, ... so every tag stays unique.
const String defaultDnsRemoteTag = 'dns-remote';

/// The tag of the FIRST local resolver inside a generated dns section
/// ([buildDnsSection]); later local servers get `local-dns-2`,
/// `local-dns-3`, ... . When every configured server is local (or the list
/// is empty) the section's `final` points at this tag.
const String defaultDnsLocalTag = 'local-dns';

/// Builds a fresh `dns` section from the user-configured [servers] list
/// ([DnsServer]), following the sing-box 1.12+ DNS schema of
/// sing-box-extended (option/dns.go: typed `servers`, `final`, `strategy`;
/// `rules` are deliberately omitted).
///
/// Per-entry shape (validated against the shipped binary with
/// `sing-box check -c`):
/// - `local` -> `{"type": "local", "tag": <tag>}` WITHOUT a `server` key:
///   the OS-resolver transport (LocalDNSServerOptions, which rejects a
///   `server` field). On desktop it reads the resolver the same way the
///   implicit fallback does; on Android it is the pure-Go transport with NO
///   usable resolver source (there is no /etc/resolv.conf to read and the
///   app's platform `LocalDNSTransport` hook returns null), so it must not
///   be the default server.
/// - `udp`/`tcp` -> RemoteDNSServerOptions: `{"type": ..., "tag": ...,
///   "server": <address>}` - `server_port` is omitted because the udp/tcp
///   transports default it to 53 (dns/transport/udp.go, tcp.go).
/// - `tls`/`quic` -> RemoteTLSDNSServerOptions: `{"type": ..., "tag": ...,
///   "server": <address>}` - `server_port` is omitted because those
///   transports default it to 853 (dns/transport/tls.go, quic/quic.go) and
///   the transport implicitly enables TLS on the dialer. No `tls` object is
///   emitted: an empty TlsOptions container is valid and the transport
///   fills it (enabled + server name from `server`).
///
/// Tags: every server gets a stable unique tag - the first `local` entry is
/// tagged [defaultDnsLocalTag], later locals get numbered variants; the
/// first non-local entry is tagged [defaultDnsRemoteTag], later remotes
/// likewise.
///
/// Domain-addressed remote servers gain `domain_resolver` (a one-liner:
/// sing-box 1.12+ hard-errors "missing domain resolver for domain server
/// address" when a remote dns server's address is a HOSTNAME, and the
/// settings UI hint text for tls/quic suggests hostnames, so a hostname is
/// a supported configuration that must bootstrap). A remote is
/// domain-addressed when `InternetAddress.tryParse(server)` returns null
/// (it handles IPv4 and IPv6 literals; anything else counts as a domain).
/// Resolver tag selection, first match wins:
/// - the tag of the FIRST remote server whose address IS an IP literal
///   (a plain IP server - e.g. the default `udp` 8.8.8.8 entry - bootstraps
///   the domains: the upstream-canonical pattern, sing-box-extended
///   migration notes "Servers with domain address", points
///   `domain_resolver` at a plain IP udp bootstrap server);
/// - else the first local server's tag (fallback: on Android/tun a
///   `local`-first resolver makes resolving the DoT/DoH hostname loop back
///   into the tunnel - "dns: lookup failed ... device or resource busy" - so
///   local is only a fallback and never gets a `detour`);
/// - else - when at least one domain-addressed remote exists - a fresh
///   implicit `{"type": "udp", "tag": "dns-bootstrap", "server": "8.8.8.8"}`
///   entry is APPENDED to `servers` and used as the resolver (it never
///   becomes the first remote tag and never wins `final`).
/// IP-addressed remotes never gain `domain_resolver`.
///
/// `final` pins the FIRST NON-LOCAL server as the default transport; when
/// every server is local, the first local tag is used instead, and an
/// empty [servers] list degenerates to a single `local` server so a
/// reference always exists (an empty list cannot be built in the GUI -
/// settings loading falls back to defaults - but the section must still
/// stay valid for callers that pass a degenerate list). The appended
/// implicit udp bootstrap server (resolver branch 3 above) does NOT change
/// `final`: the first remote tag still wins, so the appended entry only
/// ever acts as a bootstrap resolver, not as the default transport.
///
/// [strategy]: a DomainStrategy enum string (option/types.go) written as
/// the `strategy` key, or '' to omit it (sing-box then applies its
/// documented default of following the resolved address families).
/// `ipv4_only` is recommended for the Android tun: without it the tun's
/// dual-stack addresses can produce unusable AAAA-only answers.
Map<String, Object?> buildDnsSection(
  List<DnsServer> servers, {
  String strategy = AppSettings.defaultDnsStrategy,
}) {
  List<DnsServer> entries = servers;
  if (entries.isEmpty) {
    // Defensive: keep a runnable all-local section instead of an empty
    // `servers` array whose `final` reference would point at nothing.
    entries = const <DnsServer>[DnsServer(type: 'local')];
  }
  final List<Map<String, Object?>> serversJson = <Map<String, Object?>>[];
  String? firstRemoteTag;
  String? firstLocalTag;
  String? firstIpRemoteTag;
  int remoteCount = 0;
  int localCount = 0;
  // Indexes into [serversJson] of the domain-addressed remote entries; the
  // `domain_resolver` key is patched onto them once the resolver tag is
  // known below.
  final List<int> domainRemoteIndexes = <int>[];
  for (final DnsServer dns in entries) {
    if (dns.isLocal) {
      final String tag = localCount == 0
          ? defaultDnsLocalTag
          : '$defaultDnsLocalTag-${localCount + 1}';
      localCount++;
      firstLocalTag ??= tag;
      serversJson.add(<String, Object?>{'type': 'local', 'tag': tag});
      continue;
    }
    final String tag = remoteCount == 0
        ? defaultDnsRemoteTag
        : '$defaultDnsRemoteTag-${remoteCount + 1}';
    remoteCount++;
    firstRemoteTag ??= tag;
    final bool domainAddressed = InternetAddress.tryParse(dns.server) == null;
    if (!domainAddressed) {
      firstIpRemoteTag ??= tag;
    } else {
      domainRemoteIndexes.add(serversJson.length);
    }
    serversJson.add(<String, Object?>{
      'type': dns.type,
      'tag': tag,
      'server': dns.server,
    });
  }

  // `domain_resolver` on every domain-addressed remote: bootstrap them via
  // a plain IP-literal remote first (upstream-canonical, sing-box-extended
  // migration notes), else the first local, else a fresh appended udp
  // bootstrap server (no IP remotes and no locals configured).
  String? resolverTag = firstIpRemoteTag ?? firstLocalTag;
  if (resolverTag == null && domainRemoteIndexes.isNotEmpty) {
    // Repair infrastructure: appended after the loop, it never becomes
    // firstRemoteTag and never wins `final`.
    serversJson.add(<String, Object?>{
      'type': 'udp',
      'tag': 'dns-bootstrap',
      'server': '8.8.8.8',
    });
    resolverTag = 'dns-bootstrap';
  }
  if (resolverTag != null) {
    for (final int index in domainRemoteIndexes) {
      serversJson[index]['domain_resolver'] = resolverTag;
    }
  }

  return <String, Object?>{
    'servers': serversJson,
    // Neither the appended implicit udp bootstrap nor the first local wins
    // `final` while a remote exists: the first remote tag precedes them here.
    'final': firstRemoteTag ?? firstLocalTag ?? defaultDnsLocalTag,
    if (strategy.isNotEmpty) 'strategy': strategy,
  };
}

/// Builds a fresh default `dns` section: the same section
/// [buildDnsSection] generates for [AppSettings.defaultDnsServers] with
/// [AppSettings.defaultDnsStrategy] - the OS-resolver `local` transport
/// followed by a plain udp `8.8.8.8` server tagged [defaultDnsRemoteTag]
/// that `final` pins as the default (with `strategy: "ipv4_only"`).
///
/// The default remains in the app's dns server settings, so a user
/// override replaces this everywhere it is injected (profile configs and
/// the Android/desktop config-write paths).
///
/// A `dns` section matters even though the implicit fallback exists:
/// without one sing-box creates an implicit `local` transport (box.go
/// dnsTransportManager.Initialize), and on Android that fallback cannot
/// resolve anything, breaking every lookup - including the hostname of the
/// proxy servers themselves.
Map<String, Object?> buildDefaultDnsSection() {
  return buildDnsSection(
    AppSettings.defaultDnsServers,
    strategy: AppSettings.defaultDnsStrategy,
  );
}

/// Builds a runnable sing-box config around [proxies].
///
/// Structure: `log`, one mixed inbound on 127.0.0.1:2080, a `proxy` selector
/// listing every proxy tag first (endpoint tags included - a selector
/// outbound may reference endpoint tags), then the proxy outbounds, then a
/// `direct` outbound, and a route section sending private addresses to
/// `direct` with `proxy` as final. Endpoint proxies
/// ([ParsedProxy.isEndpoint], i.e. wireguard) are NOT outbounds: they are
/// collected into a top-level `endpoints` array, added after `inbounds`
/// when at least one exists (key order is irrelevant).
///
/// Imported limiter layers ([wrappers]) keep their own `route.final` when it
/// names another imported wrapper, proxy or endpoint: a wrapper can therefore
/// sit in front of one concrete chain (e.g. `limiter -> vless-hidden ->
/// jitsi-hidden`) instead of being forced over the `proxy` selector. Its own
/// `route.rules` are still dropped (only the `final` hop is kept), and an
/// unresolvable/missing hop falls back to `proxy`. Wrapper tags are
/// deduplicated like proxy tags and are never selector members. The
/// top-level `route.final` follows [routeFinal] (or [wrapperEntryTag]) to the
/// matching imported entry; when neither resolves, the outermost wrapper is
/// used, else `proxy`. Imported top-level [routeRules] are copied ahead of
/// the generated private-address rule, with `outbound` tags remapped to the
/// rebuilt entries; rules that name an entry the rebuild does not carry are
/// dropped. Other imported route keys ([routeExtra], e.g. `rule_set`) are
/// copied too; `final`/`rules` are always regenerated.
///
/// A default `dns` section ([buildDefaultDnsSection]) is also included so
/// domain resolution works on every platform: without one sing-box creates
/// an implicit `local` resolver fallback, and on Android that fallback has
/// no OS resolver source (the app's platform `LocalDNSTransport` hook stays
/// unused), so every lookup - including the proxy servers' own hostnames -
/// would fail.
///
/// An `experimental` section is also generated so sing-box serves the Clash
/// API on `127.0.0.1:[clashApiPort]` (the GUI polls it on start); without it
/// sing-box never opens the external controller.
///
/// Note: profiles saved by older app versions do not contain an
/// `experimental` section; re-validate and re-save them in the profile
/// editor to pick up the Clash API settings.
String buildSingboxConfig(
  List<ParsedProxy> proxies, {
  List<ParsedWrapper> wrappers = const <ParsedWrapper>[],
  String? wrapperEntryTag,
  String? routeFinal,
  List<Object?> routeRules = const <Object?>[],
  Map<String, Object?> routeExtra = const <String, Object?>{},
  String logLevel = 'info',
  int clashApiPort = defaultClashApiPort,
}) {
  final Set<String> usedTags = <String>{'proxy', 'direct', 'mixed-in'};
  final List<Map<String, Object?>> outbounds = <Map<String, Object?>>[];
  final List<Map<String, Object?>> endpoints = <Map<String, Object?>>[];
  final List<String> proxyTags = <String>[];
  // Original tag -> built tag for every imported entry, so explicit references
  // (link `detour`, wrapper `route.final`, top-level `route.final`) survive
  // _uniqueTag renames. First occurrence wins for duplicate source tags.
  final Map<String, String> importedProxyTags = <String, String>{};
  // A link may carry `detour=<original proxy tag>`. If _uniqueTag renames
  // that proxy, the detour must follow it or sing-box will fail to start.
  final Map<String, String> renamedTags = <String, String>{};

  for (int i = 0; i < proxies.length; i++) {
    final ParsedProxy proxy = proxies[i];
    String requestedTag = proxy.name.trim();
    if (requestedTag.isEmpty) {
      requestedTag = '${proxy.type}-${i + 1}';
    }
    final String tag = _uniqueTag(requestedTag, usedTags);
    importedProxyTags.putIfAbsent(requestedTag, () => tag);
    if (tag != requestedTag) {
      renamedTags[requestedTag] = tag;
    }
    usedTags.add(tag);
    final Map<String, Object?> outbound = Map<String, Object?>.from(
      proxy.outbound,
    );
    outbound['tag'] = tag;
    if (proxy.isEndpoint) {
      // WireGuard is an ENDPOINT type in sing-box-extended (a `type:
      // "wireguard"` outbound is rejected), so those entries belong in the
      // config's top-level `endpoints` array.
      endpoints.add(outbound);
    } else {
      outbounds.add(outbound);
    }
    proxyTags.add(tag);
  }

  void applyRenamedDetour(Map<String, Object?> outbound) {
    final Object? detour = outbound['detour'];
    if (detour is String) {
      final String? renamed = renamedTags[detour];
      if (renamed != null) outbound['detour'] = renamed;
    }
  }

  for (final Map<String, Object?> outbound in outbounds) {
    applyRenamedDetour(outbound);
  }
  for (final Map<String, Object?> endpoint in endpoints) {
    applyRenamedDetour(endpoint);
  }

  // Limiter layers, outermost first. Each wrapper's generated tag is kept in
  // [wrapperTags] so its chain hop can be resolved after all renames.
  final List<ParsedWrapper> wrapperChain = _orderWrappers(
    wrappers,
    wrapperEntryTag,
  );
  final List<String> wrapperTags = <String>[];
  final Map<String, String> importedWrapperTags = <String, String>{};
  for (final ParsedWrapper wrapper in wrapperChain) {
    String requestedTag = wrapper.tag.trim();
    if (requestedTag.isEmpty) {
      requestedTag = wrapper.type;
    }
    final String tag = _uniqueTag(requestedTag, usedTags);
    importedWrapperTags.putIfAbsent(requestedTag, () => tag);
    usedTags.add(tag);
    wrapperTags.add(tag);
  }
  final List<Map<String, Object?>> wrapperOutbounds = <Map<String, Object?>>[];
  for (int i = 0; i < wrapperChain.length; i++) {
    final ParsedWrapper wrapper = wrapperChain[i];
    final Map<String, Object?> outbound = Map<String, Object?>.from(
      wrapper.outbound,
    );
    outbound['tag'] = wrapperTags[i];
    outbound['type'] = wrapper.type;
    // Keep the wrapper's own explicit hop when it names an imported entry.
    // A limiter in front of a hidden VLESS clone must keep pointing at that
    // clone; forcing `proxy` here would silently choose another server from
    // the generated selector. Only the hop is kept - user/remote rules could
    // reference tags that the rebuild renames or drops.
    final String? hop = _resolveImportedHop(
      _wrapperRouteFinal(wrapper.outbound),
      importedProxyTags,
      importedWrapperTags,
    );
    outbound['route'] = <String, Object?>{'final': hop ?? 'proxy'};
    wrapperOutbounds.add(outbound);
  }

  final List<Map<String, Object?>> configOutbounds = <Map<String, Object?>>[
    <String, Object?>{
      'type': 'selector',
      'tag': 'proxy',
      'outbounds': proxyTags,
    },
    ...outbounds,
    ...wrapperOutbounds,
    <String, Object?>{'type': 'direct', 'tag': 'direct'},
  ];

  // Follow the parsed config's explicit entry point (route.final) when it
  // names an imported entry. Replacing it unconditionally with the generated
  // `proxy` selector was the bug that made a `limiter -> vless-hidden ->
  // jitsi-hidden` config run a different/random selector member.
  final String? requestedEntry = routeFinal ?? wrapperEntryTag;
  final String resolvedEntry = requestedEntry == null
      ? (wrapperTags.isEmpty ? 'proxy' : wrapperTags.first)
      : (_resolveImportedHop(
              requestedEntry,
              importedProxyTags,
              importedWrapperTags,
            ) ??
            'proxy');

  final List<Object?> importedRules = _sanitizeRouteRules(
    routeRules,
    importedProxyTags,
    importedWrapperTags,
  );
  final bool hasPrivateRule = _hasPrivateRule(importedRules);
  final Map<String, Object?> routeConfig =
      _copyJsonValue(routeExtra) as Map<String, Object?>;
  routeConfig['rules'] = <Object?>[
    ...importedRules,
    if (!hasPrivateRule)
      <String, Object?>{'ip_is_private': true, 'outbound': 'direct'},
  ];
  routeConfig['final'] = resolvedEntry;

  final Map<String, Object?> config = <String, Object?>{
    'log': <String, Object?>{'level': logLevel},
    'inbounds': <Map<String, Object?>>[
      <String, Object?>{
        'type': 'mixed',
        'tag': 'mixed-in',
        'listen': '127.0.0.1',
        'listen_port': 2080,
      },
    ],
    'outbounds': configOutbounds,
    // Only added when endpoint proxies were imported, placed directly after
    // `inbounds` for readability (key order is irrelevant).
    if (endpoints.isNotEmpty) 'endpoints': endpoints,
    'route': routeConfig,
    'dns': buildDefaultDnsSection(),
    'experimental': <String, Object?>{
      'clash_api': <String, Object?>{
        'external_controller': '127.0.0.1:$clashApiPort',
        'default_mode': 'rule',
      },
      'cache_file': <String, Object?>{'enabled': true},
    },
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

/// Returns [tag] or, when it is already taken, the first `tag-2`, `tag-3`, ...
/// suffix not present in [usedTags].
String _uniqueTag(String tag, Set<String> usedTags) {
  if (!usedTags.contains(tag)) {
    return tag;
  }
  int suffix = 2;
  String candidate = '$tag-$suffix';
  while (usedTags.contains(candidate)) {
    suffix += 1;
    candidate = '$tag-$suffix';
  }
  return candidate;
}

/// Orders limiter [wrappers] outermost first.
///
/// [entryTag] (a parsed config's own `route.final` naming a wrapper) starts
/// the explicit chain, which then follows each wrapper's original
/// `route.final` while it names another wrapper. Wrappers the explicit chain
/// did not reach - and every wrapper when [entryTag] does not resolve - follow
/// the upstream declaration convention: the LAST declared one is outermost
/// (sing-box-extended examples declare innermost first).
List<ParsedWrapper> _orderWrappers(
  List<ParsedWrapper> wrappers,
  String? entryTag,
) {
  if (wrappers.isEmpty) {
    return const <ParsedWrapper>[];
  }
  final Map<String, ParsedWrapper> byTag = <String, ParsedWrapper>{};
  for (final ParsedWrapper wrapper in wrappers) {
    byTag.putIfAbsent(wrapper.tag, () => wrapper);
  }
  final Set<String> seen = <String>{};
  final List<ParsedWrapper> chain = <ParsedWrapper>[];
  String? cursor = entryTag != null && byTag.containsKey(entryTag)
      ? entryTag
      : null;
  while (cursor != null && byTag.containsKey(cursor) && seen.add(cursor)) {
    final ParsedWrapper wrapper = byTag[cursor]!;
    chain.add(wrapper);
    cursor = _wrapperRouteFinal(wrapper.outbound);
  }
  for (final ParsedWrapper wrapper in wrappers.reversed) {
    if (seen.add(wrapper.tag)) {
      chain.add(wrapper);
    }
  }
  return chain;
}

/// Maps a source-config hop tag to the rebuilt config's tag.
///
/// `proxy` (the generated selector) and `direct` (the generated direct
/// outbound) are structural and win over a same-named imported entry; every
/// other tag is looked up among imported wrappers first, then proxies and
/// endpoints. Returns null when [tag] is null or names nothing imported, so
/// callers can apply their own fallback.
String? _resolveImportedHop(
  String? tag,
  Map<String, String> importedProxyTags,
  Map<String, String> importedWrapperTags,
) {
  if (tag == null || tag == 'proxy' || tag == 'direct') {
    return tag;
  }
  return importedWrapperTags[tag] ?? importedProxyTags[tag];
}

/// Copies top-level route rules into a rebuilt config.
///
/// Every rule map is deep-copied; a string `outbound` is remapped through
/// [importedProxyTags]/[importedWrapperTags] (structural `proxy`/`direct`
/// stay as-is). A rule naming an entry the rebuild does not carry is
/// dropped rather than emitted with a dangling tag, and a rule whose nested
/// `rules` list is (or becomes) empty is dropped too. Non-map entries are
/// skipped.
List<Object?> _sanitizeRouteRules(
  List<Object?> rules,
  Map<String, String> importedProxyTags,
  Map<String, String> importedWrapperTags,
) {
  final List<Object?> out = <Object?>[];
  for (final Object? raw in rules) {
    if (raw is! Map) {
      continue;
    }
    final Map<String, Object?> rule =
        _copyJsonValue(raw) as Map<String, Object?>;
    final Object? outbound = rule['outbound'];
    if (outbound != null) {
      if (outbound is! String) {
        continue;
      }
      final String? mapped = _resolveImportedHop(
        outbound,
        importedProxyTags,
        importedWrapperTags,
      );
      if (mapped == null) {
        continue;
      }
      rule['outbound'] = mapped;
    }
    final Object? nested = rule['rules'];
    if (nested is List) {
      final List<Object?> sanitized = _sanitizeRouteRules(
        List<Object?>.from(nested),
        importedProxyTags,
        importedWrapperTags,
      );
      // An empty logical rule is invalid (and a non-empty one may become
      // empty after dropping its dangling children): drop the whole rule.
      if (sanitized.isEmpty) {
        continue;
      }
      rule['rules'] = sanitized;
    }
    out.add(rule);
  }
  return out;
}

/// Whether [rules] already contains an `ip_is_private: true` rule, including
/// inside a logical rule tree. Keeps the generated private-address fallback
/// from overriding a caller-provided policy.
bool _hasPrivateRule(List<Object?> rules) {
  for (final Object? raw in rules) {
    if (raw is! Map) {
      continue;
    }
    if (raw['ip_is_private'] == true) {
      return true;
    }
    final Object? nested = raw['rules'];
    if (nested is List && _hasPrivateRule(List<Object?>.from(nested))) {
      return true;
    }
  }
  return false;
}

/// Deep-copies a JSON-shaped value so route-rule sanitizing never mutates the
/// caller's parsed input.
Object? _copyJsonValue(Object? value) {
  if (value is Map) {
    final Map<String, Object?> copy = <String, Object?>{};
    value.forEach((Object? key, Object? child) {
      copy[key is String ? key : '$key'] = _copyJsonValue(child);
    });
    return copy;
  }
  if (value is List) {
    return <Object?>[for (final Object? child in value) _copyJsonValue(child)];
  }
  return value;
}

/// The string `route.final` of a wrapper outbound, or null.
String? _wrapperRouteFinal(Map<String, Object?> outbound) {
  final Object? route = outbound['route'];
  final Object? finalValue = route is Map ? route['final'] : null;
  return finalValue is String ? finalValue : null;
}

/// Splits [content] into share-link lines, skipping blanks and comments and
/// transparently decoding base64/base64url subscription chunks.
void _collectLines(String content, List<String> out) {
  for (final String rawLine in content.split(_lineBreak)) {
    final String line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
      continue;
    }
    if (!line.contains('://') && _base64Charset.hasMatch(line)) {
      final String? decoded = _tryDecodeBase64(line);
      if (decoded != null && decoded.contains('://')) {
        _collectLines(decoded, out);
        continue;
      }
    }
    out.add(line);
  }
}

/// Decodes standard or base64url [input] with padding fixed up, returning null
/// when the input is not valid base64.
String? _tryDecodeBase64(String input) {
  final Uint8List? bytes = _tryDecodeBase64Bytes(input);
  if (bytes == null) {
    return null;
  }
  return utf8.decode(bytes, allowMalformed: true);
}

/// Decodes standard or base64url [input] with padding fixed up into raw
/// BYTES, returning null when the input is not valid base64.
Uint8List? _tryDecodeBase64Bytes(String input) {
  String normalized = input
      .replaceAll('=', '')
      .replaceAll('-', '+')
      .replaceAll('_', '/');
  final int remainder = normalized.length % 4;
  if (remainder == 1) {
    return null;
  }
  if (remainder > 0) {
    normalized = normalized.padRight(normalized.length + (4 - remainder), '=');
  }
  try {
    return base64.decode(normalized);
  } on FormatException {
    return null;
  }
}

/// True when a JSON object carries the qWDTT profile fields exported by the
/// qWDTT app (`peer` plus `password`/`pass`/`hashes`) and no sing-box `type`.
bool _looksLikeQwdttProfile(Map<String, Object?> entry) {
  if (entry['type'] is String || entry['protocol'] is String) {
    return false;
  }
  final Object? peer = entry['peer'] ?? entry['server'];
  if (peer is! String || peer.trim().isEmpty) {
    return false;
  }
  return entry.containsKey('password') ||
      entry.containsKey('pass') ||
      entry.containsKey('hashes') ||
      entry.containsKey('vkHashes');
}

/// Splits the qWDTT `hashes` field (a comma/space separated string, or a
/// JSON array) into individual VK call hashes.
List<String> _qwdttHashes(Object? value) {
  final List<String> values = <String>[];
  if (value is List) {
    for (final Object? item in value) {
      if (item is String && item.trim().isNotEmpty) {
        values.add(item.trim());
      }
    }
    return values;
  }
  if (value is String) {
    for (final String part in value.split(RegExp(r'[,;\s]+'))) {
      if (part.trim().isNotEmpty) {
        values.add(part.trim());
      }
    }
  }
  return values;
}

/// Adds a port to a qWDTT peer when the profile stores only a host, matching
/// the qWDTT app's `PeerAddress.ensurePort` behavior.
String _qwdttPeerWithPort(String peer, Object? portValue) {
  final String trimmed = peer.trim();
  if (trimmed.startsWith('[')) {
    final int close = trimmed.indexOf(']');
    if (close > 0 && trimmed.substring(close + 1).startsWith(':')) {
      return trimmed;
    }
    final int port = _toInt(portValue) ?? 56000;
    return '${trimmed.substring(0, close + 1)}:${port.clamp(1, 65535)}';
  }
  final int colon = trimmed.lastIndexOf(':');
  if (colon > 0 && int.tryParse(trimmed.substring(colon + 1)) != null) {
    return trimmed;
  }
  final int port = _toInt(portValue) ?? 56000;
  return '$trimmed:${port.clamp(1, 65535)}';
}

/// Returns [peer] with its port replaced by [port], keeping an IPv6 host
/// bracketed. Used to derive the raw/direct listener from the DTLS peer.
String _qwdttPeerPort(String peer, int port) {
  final MapEntry<String, int?> parsed = _parseHostPort(peer);
  final String host = parsed.key.trim();
  if (host.isEmpty) {
    return peer;
  }
  final int safePort = port.clamp(1, 65535);
  return host.contains(':') ? '[$host]:$safePort' : '$host:$safePort';
}

/// Normalizes the qWDTT app's connection mode names to the native outbound's
/// `wg`/`raw`. The app stores raw mode as `rawtun` (and the Go client accepts
/// that spelling), while links written by this app use `raw`.
String _qwdttMode(String mode) {
  switch (mode.trim().toLowerCase()) {
    case 'raw':
    case 'rawtun':
    case 'raw_tun':
      return 'raw';
    default:
      return 'wg';
  }
}

/// Maps a qWDTT profile object (link or subscription JSON) to the native
/// `qwdtt` outbound. VK call hashes are imported for diagnostics but the
/// native client currently uses the VK Teams guest credential flow.
void _mapQwdttProfile(
  Map<String, Object?> profile,
  int index,
  _ExtractState state,
) {
  final Object? rawPeer = profile['peer'] ?? profile['server'];
  final String peer = rawPeer is String ? rawPeer.trim() : '';
  if (peer.isEmpty) {
    state.warnings.add('Skipped qWDTT profile ${index + 1}: missing peer.');
    return;
  }
  final String name = _string(profile['name']).trim().isEmpty
      ? 'qwdtt-${index + 1}'
      : _string(profile['name']).trim();
  final String password = _string(profile['password']).isNotEmpty
      ? _string(profile['password'])
      : _string(profile['pass']);
  if (password.isEmpty) {
    state.warnings.add('Skipped qWDTT profile "$name": missing password.');
    return;
  }
  final Object? portValue = profile['dtls_port'] ?? profile['server_port'];
  final int requestedWorkers =
      _toInt(profile['workers']) ?? _toInt(profile['workersPerHash']) ?? 9;
  final int workers = requestedWorkers.clamp(1, 10);
  if (requestedWorkers > workers) {
    state.warnings.add(
      'qWDTT profile "$name": workers capped at $workers (TURN quota).',
    );
  }
  final List<String> hashes = _qwdttHashes(
    profile['hashes'] ?? profile['vkHashes'],
  );
  final String mode = _qwdttMode(_string(profile['mode']).trim().toLowerCase());
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'qwdtt',
    'tag': name,
    'peer': _qwdttPeerWithPort(peer, portValue),
    'password': password,
    'workers': workers,
    'mode': mode,
    'vk_auth': 'teams',
  };
  final bool noDtls =
      profile['no_dtls'] == true || profile['notls'] == true || mode == 'raw';
  if (noDtls) {
    outbound['no_dtls'] = true;
  }
  final Object? rawPortValue =
      profile['raw'] ?? profile['rawPort'] ?? profile['raw_port'];
  final int? rawPort = _toInt(rawPortValue);
  if (mode == 'raw') {
    // qWDTT's default raw listener. Keeping the DTLS peer separately lets the
    // same profile fall back to wg mode without losing the server address.
    outbound['raw_peer'] = _qwdttPeerPort(
      peer,
      rawPort != null && rawPort > 0 ? rawPort : 56003,
    );
  }
  final Object? directPortValue =
      profile['direct'] ?? profile['directPort'] ?? profile['direct_port'];
  final int? directPort = _toInt(directPortValue);
  if (directPort != null && directPort > 0) {
    outbound['direct_peer'] = _qwdttPeerPort(peer, directPort);
  }
  if (hashes.isNotEmpty) {
    outbound['vk_hashes'] = hashes;
    state.warnings.add(
      'qWDTT profile "$name": VK call hashes are imported but the native '
      'client uses the VK Teams guest credential flow.',
    );
  }
  state.proxies.add(ParsedProxy(name: name, type: 'qwdtt', outbound: outbound));
}

/// Routes whole-text JSON into proxy extraction.
void _extractFromJson(Object? decoded, _ExtractState state) {
  if (decoded is List) {
    for (int i = 0; i < decoded.length; i++) {
      final Object? entry = decoded[i];
      if (entry is String) {
        _parseShareLink(entry, state);
      } else if (entry is Map) {
        final Map<String, Object?> object = Map<String, Object?>.from(entry);
        if (_looksLikeQwdttProfile(object)) {
          _mapQwdttProfile(object, i, state);
        } else {
          _mapProxyObject(object, i, state);
        }
      } else if (entry != null) {
        state.warnings.add('Skipped JSON entry ${i + 1}: unsupported value.');
      }
    }
    return;
  }
  if (decoded is! Map) {
    state.warnings.add('Unsupported JSON content.');
    return;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);
  if (_looksLikeQwdttProfile(root)) {
    _mapQwdttProfile(root, 0, state);
    return;
  }
  final Object? profileList = root['profiles'] ?? root['servers'];
  if (profileList is List) {
    bool imported = false;
    for (int i = 0; i < profileList.length; i++) {
      final Object? entry = profileList[i];
      if (entry is Map) {
        final Map<String, Object?> object = Map<String, Object?>.from(entry);
        if (_looksLikeQwdttProfile(object)) {
          _mapQwdttProfile(object, i, state);
          imported = true;
        } else {
          _mapProxyObject(object, i, state);
          imported = true;
        }
      }
    }
    if (imported) {
      return;
    }
  }
  final Object? outbounds = root['outbounds'];
  final Object? endpoints = root['endpoints'];
  bool handled = false;
  if (outbounds is List) {
    handled = true;
    int index = 0;
    for (final Object? entry in outbounds) {
      if (entry is Map) {
        _mapProxyObject(Map<String, Object?>.from(entry), index++, state);
      } else if (entry is String) {
        _parseShareLink(entry, state);
      } else if (entry != null) {
        state.warnings.add('Skipped malformed "outbounds" entry.');
      }
    }
  } else if (endpoints is! List &&
      (root['protocol'] is String || root['type'] is String)) {
    _mapProxyObject(root, 0, state);
    return;
  }
  if (endpoints is List) {
    handled = true;
    int index = 0;
    for (final Object? entry in endpoints) {
      if (entry is Map) {
        _mapProxyObject(Map<String, Object?>.from(entry), index++, state);
      } else if (entry is String) {
        _parseShareLink(entry, state);
      } else if (entry != null) {
        state.warnings.add('Skipped malformed "endpoints" entry.');
      }
    }
  }
  if (!handled) {
    state.warnings.add('JSON object has no "outbounds" to import.');
  }
  // A full config names its entry point in `route.final`; when that is an
  // imported wrapper the limiter chain order comes from it. The raw value is
  // kept even when it names a proxy, so [buildSingboxConfig] can preserve the
  // caller's explicit entry point instead of substituting the `proxy`
  // selector.
  final Object? route = root['route'];
  final Object? finalValue = route is Map ? route['final'] : null;
  if (finalValue is String && finalValue.trim().isNotEmpty) {
    state.routeFinal = finalValue;
    if (state.wrappers.any((ParsedWrapper w) => w.tag == finalValue)) {
      state.wrapperEntryTag = finalValue;
    }
  }
  if (route is Map) {
    route.forEach((Object? key, Object? value) {
      if (key == 'final' || key == 'rules') {
        return;
      }
      state.routeExtra[key is String ? key : '$key'] = value;
    });
    final Object? rules = route['rules'];
    if (rules is List) {
      state.routeRules.addAll(rules);
    } else if (rules != null) {
      state.warnings.add('Ignored non-list route.rules.');
    }
  }
}

/// Maps one JSON proxy object: native sing-box outbounds pass through with a
/// tag fallback, wireguard objects are re-homed into endpoint proxies
/// ([ParsedProxy.isEndpoint]) even when found inside `outbounds` (the engine
/// only supports WireGuard as an endpoint), limiter outbounds become
/// [ParsedWrapper] layers, and xray-style flat objects (`protocol` key) are
/// converted best-effort.
void _mapProxyObject(
  Map<String, Object?> entry,
  int index,
  _ExtractState state,
) {
  final Object? typeValue = entry['type'] ?? entry['protocol'];
  if (typeValue is! String || typeValue.trim().isEmpty) {
    state.warnings.add('Skipped JSON outbound ${index + 1}: missing type.');
    return;
  }
  final String type = _normalizeType(typeValue);
  if (_supportedEndpointTypes.contains(type)) {
    // Endpoint types pass through verbatim (only the tag gets the fallback)
    // and are flagged as endpoints.
    entry['type'] = type;
    String? tag;
    final Object? tagValue = entry['tag'];
    if (tagValue is String && tagValue.trim().isNotEmpty) {
      tag = tagValue.trim();
    }
    tag ??= '$type-${index + 1}';
    entry['tag'] = tag;
    state.proxies.add(
      ParsedProxy(name: tag, type: type, outbound: entry, isEndpoint: true),
    );
    return;
  }
  if (_wrapperTypes.contains(type)) {
    // Limiter layers are imported verbatim except for their `route`, which
    // [buildSingboxConfig] rebuilds as a single `final` hop: user rules from
    // remote content must not inject routing, and their tag references would
    // not survive the rebuild.
    final Map<String, Object?> outbound = Map<String, Object?>.from(entry);
    outbound['type'] = type;
    String? tag;
    final Object? tagValue = outbound['tag'];
    if (tagValue is String && tagValue.trim().isNotEmpty) {
      tag = tagValue.trim();
    }
    tag ??= '$type-${index + 1}';
    outbound['tag'] = tag;
    final Object? route = outbound['route'];
    final Object? rules = route is Map ? route['rules'] : null;
    if (rules is List && rules.isNotEmpty) {
      state.warnings.add(
        'Wrapper "$tag" route rules are not imported; only its final hop '
        'is kept.',
      );
    }
    state.wrappers.add(ParsedWrapper(tag: tag, type: type, outbound: outbound));
    return;
  }
  if (!entry.containsKey('type') && entry.containsKey('protocol')) {
    _mapXrayStyle(entry, type, index, state.proxies, state.warnings);
    return;
  }
  if (!_supportedTypes.contains(type)) {
    if (!_envelopeTypes.contains(type)) {
      state.warnings.add('Skipped outbound of unsupported type "$type".');
    }
    return;
  }
  final Map<String, Object?> outbound = Map<String, Object?>.from(entry);
  outbound['type'] = type;
  String? tag;
  final Object? tagValue = outbound['tag'];
  if (tagValue is String && tagValue.trim().isNotEmpty) {
    tag = tagValue.trim();
  }
  tag ??= '$type-${index + 1}';
  outbound['tag'] = tag;
  state.proxies.add(ParsedProxy(name: tag, type: type, outbound: outbound));
}

/// Converts an xray-style flat proxy object (fields `address`, `port`, `id`,
/// `security`, `sni`, `pbk`, `sid`, `network`, `path`, `host`, `serviceName`)
/// into a sing-box outbound, best-effort.
void _mapXrayStyle(
  Map<String, Object?> entry,
  String type,
  int index,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  if (!_supportedTypes.contains(type)) {
    warnings.add('Skipped outbound of unsupported protocol "$type".');
    return;
  }
  final String server = _string(
    entry['address'] ?? entry['add'] ?? entry['server'],
  );
  final int? port = _toInt(entry['port']);
  if (server.isEmpty || port == null || port <= 0) {
    warnings.add(
      'Skipped JSON outbound ${index + 1}: missing address or port.',
    );
    return;
  }
  final String id = _string(entry['id']);
  String name = _string(entry['tag'] ?? entry['ps'] ?? entry['remark']);
  if (name.isEmpty) {
    name = '$server:$port';
  }
  final Map<String, Object?> outbound = <String, Object?>{
    'type': type,
    'tag': name,
    'server': server,
    'server_port': port,
  };
  switch (type) {
    case 'vless':
    case 'vmess':
      if (id.isEmpty) {
        warnings.add('Skipped JSON outbound ${index + 1}: missing id.');
        return;
      }
      outbound['uuid'] = id;
      if (type == 'vmess') {
        outbound['alter_id'] = _toInt(entry['aid'] ?? entry['alterId']) ?? 0;
        final String scy = _string(entry['scy']);
        outbound['security'] = scy.isEmpty ? 'auto' : scy;
      }
    case 'trojan':
      if (id.isEmpty) {
        warnings.add('Skipped JSON outbound ${index + 1}: missing password.');
        return;
      }
      outbound['password'] = id;
    case 'shadowsocks':
      final String method = _string(entry['method']);
      String password = _string(entry['password']);
      if (password.isEmpty) {
        password = id;
      }
      if (method.isEmpty || password.isEmpty) {
        warnings.add(
          'Skipped JSON outbound ${index + 1}: missing method or password.',
        );
        return;
      }
      outbound['method'] = method;
      outbound['password'] = password;
    case 'socks':
    case 'http':
      final String username = _string(entry['username'] ?? entry['user']);
      if (username.isNotEmpty) {
        outbound['username'] = username;
        outbound['password'] = _string(entry['password']);
      }
  }

  final Map<String, Object?>? tls = _tlsFromXrayStyle(entry);
  if (tls != null) {
    outbound['tls'] = tls;
  }
  final String network = _string(entry['network'] ?? entry['net'])
      .trim()
      .toLowerCase();
  if (network.isNotEmpty && !_transportTypes.contains(network)) {
    warnings.add(
      'Skipped JSON outbound ${index + 1}: unsupported transport '
      '"$network".',
    );
    return;
  }
  final Map<String, Object?>? transport = _buildTransport(
    network,
    path: _string(entry['path']),
    host: _string(entry['host']),
    serviceName: _string(entry['serviceName'] ?? entry['service_name']),
    headerType: _string(entry['headerType']),
    mode: _string(entry['mode']),
    xPaddingBytes: _string(entry['x_padding_bytes'] ?? entry['xPaddingBytes'])
        .trim(),
  );
  if (transport != null) {
    outbound['transport'] = transport;
  }
  proxies.add(ParsedProxy(name: name, type: type, outbound: outbound));
}

/// Builds a TLS object from xray-style flat fields, or null without TLS.
Map<String, Object?>? _tlsFromXrayStyle(Map<String, Object?> entry) {
  final String security = _string(entry['security']).trim().toLowerCase();
  final String pbk = _string(entry['pbk']).trim();
  final bool reality = security == 'reality' || pbk.isNotEmpty;
  final bool enableTls = security == 'tls' || security == 'xtls' || reality;
  if (!enableTls) {
    return null;
  }
  final String sni = _string(entry['sni'] ?? entry['peer']).trim();
  final Map<String, Object?> tls = <String, Object?>{
    'enabled': true,
    if (sni.isNotEmpty) 'server_name': sni,
  };
  final String fp = _string(entry['fp']).trim();
  if (reality) {
    final String sid = _string(entry['sid']).trim();
    tls['reality'] = <String, Object?>{
      'enabled': true,
      if (pbk.isNotEmpty) 'public_key': pbk,
      if (sid.isNotEmpty) 'short_id': sid,
    };
    tls['utls'] = <String, Object?>{
      'enabled': true,
      'fingerprint': fp.isEmpty ? 'chrome' : fp,
    };
  } else if (fp.isNotEmpty) {
    tls['utls'] = <String, Object?>{'enabled': true, 'fingerprint': fp};
  }
  return tls;
}

/// Builds a sing-box transport object for [rawType], or null when the type
/// needs no transport (plain tcp/none).
///
/// For the `xhttp`/`splithttp` types an explicit `x_padding_bytes` is ALWAYS
/// written: sing-box-extended rejects xhttp transports whose padding bounds
/// are zero at config-parse time, so an unspecified value falls back to
/// `100-1000` (the fork's own normalization default).
Map<String, Object?>? _buildTransport(
  String rawType, {
  required String path,
  required String host,
  required String serviceName,
  required String headerType,
  int? maxEarlyData,
  String? earlyDataHeaderName,
  String mode = '',
  String xPaddingBytes = '',
}) {
  switch (rawType) {
    case '':
    case 'none':
    case 'tcp':
      if (headerType.trim().toLowerCase() == 'http') {
        return <String, Object?>{
          'type': 'http',
          if (path.isNotEmpty) 'path': path,
          if (host.isNotEmpty) 'headers': <String, Object?>{'Host': host},
        };
      }
      return null;
    case 'ws':
      return <String, Object?>{
        'type': 'ws',
        if (path.isNotEmpty) 'path': path,
        if (host.isNotEmpty) 'headers': <String, Object?>{'Host': host},
        if (maxEarlyData != null && maxEarlyData > 0)
          'max_early_data': maxEarlyData,
        if (earlyDataHeaderName != null && earlyDataHeaderName.isNotEmpty)
          'early_data_header_name': earlyDataHeaderName,
      };
    case 'http':
      return <String, Object?>{
        'type': 'http',
        if (path.isNotEmpty) 'path': path,
        if (host.isNotEmpty) 'headers': <String, Object?>{'Host': host},
      };
    case 'grpc':
      return <String, Object?>{
        'type': 'grpc',
        if (serviceName.isNotEmpty) 'service_name': serviceName,
      };
    case 'quic':
      return <String, Object?>{'type': 'quic'};
    case 'httpupgrade':
      return <String, Object?>{
        'type': 'httpupgrade',
        if (path.isNotEmpty) 'path': path,
        if (host.isNotEmpty) 'host': host,
      };
    case 'kcp':
      return <String, Object?>{'type': 'kcp'};
    case 'xhttp':
    case 'splithttp':
      return <String, Object?>{
        'type': 'xhttp',
        if (path.isNotEmpty) 'path': path,
        if (host.isNotEmpty) 'host': host,
        if (mode.isNotEmpty) 'mode': mode,
        // Mandatory in the fork's V2Ray transport decode (never 0-0), so the
        // key is always written and defaults to the fork's own normalization
        // default instead of the parse-failing zero padding.
        'x_padding_bytes': xPaddingBytes.isNotEmpty
            ? xPaddingBytes
            : '100-1000',
      };
    default:
      return null;
  }
}

class _Link {
  const _Link({
    required this.userInfo,
    required this.host,
    required this.hasPort,
    required this.port,
    required this.query,
    required this.fragment,
  });

  final String userInfo;
  final String host;
  final bool hasPort;
  final int port;
  final Map<String, String> query;
  final String? fragment;

  int effectivePort(int fallback) => hasPort && port > 0 ? port : fallback;
}

/// Parses a share link of the form `scheme://userinfo@host:port?query#name`
/// leniently: `Uri.parse` first, with a manual splitter as fallback (handles
/// credentials containing `@` and other characters `Uri` rejects).
_Link? _splitLink(String link) {
  try {
    final Uri uri = Uri.parse(link);
    if (!uri.hasAuthority) {
      return _splitLinkManual(link);
    }
    return _Link(
      userInfo: _decodeComponent(uri.userInfo),
      host: _normalizeHost(uri.host),
      hasPort: uri.hasPort,
      port: uri.port,
      query: _parseQuery(uri.query),
      fragment: uri.fragment.isEmpty ? null : _decodeComponent(uri.fragment),
    );
  } on FormatException {
    return _splitLinkManual(link);
  }
}

/// Manual split fallback used when [Uri.parse] rejects a link.
_Link? _splitLinkManual(String link) {
  final int schemeEnd = link.indexOf('://');
  if (schemeEnd < 0) {
    return null;
  }
  String rest = link.substring(schemeEnd + 3);
  String? fragment;
  final int hash = rest.indexOf('#');
  if (hash >= 0) {
    fragment = _decodeComponent(rest.substring(hash + 1));
    rest = rest.substring(0, hash);
  }
  String query = '';
  final int question = rest.indexOf('?');
  if (question >= 0) {
    query = rest.substring(question + 1);
    rest = rest.substring(0, question);
  }
  String userInfo = '';
  String authority = rest;
  final int at = rest.lastIndexOf('@');
  if (at >= 0) {
    userInfo = _decodeComponent(rest.substring(0, at));
    authority = rest.substring(at + 1);
  }
  final int slash = authority.indexOf('/');
  if (slash >= 0) {
    authority = authority.substring(0, slash);
  }
  final String host;
  final bool hasPort;
  final int port;
  final MapEntry<String, int?> parsed = _parseHostPort(authority);
  host = parsed.key;
  hasPort = parsed.value != null;
  port = parsed.value ?? 0;
  return _Link(
    userInfo: userInfo,
    host: host,
    hasPort: hasPort,
    port: port,
    query: _parseQuery(query),
    fragment: fragment,
  );
}

/// Splits `host`, `[v6]:port`, or `host:port` into host and optional port.
MapEntry<String, int?> _parseHostPort(String hostport) {
  final String value = hostport.trim();
  if (value.startsWith('[')) {
    final int close = value.indexOf(']');
    if (close > 0) {
      final String host = value.substring(1, close);
      final String tail = value.substring(close + 1);
      final int? port = tail.startsWith(':')
          ? int.tryParse(tail.substring(1))
          : null;
      return MapEntry<String, int?>(host, port);
    }
  }
  final int colon = value.lastIndexOf(':');
  if (colon > 0) {
    final int? port = int.tryParse(value.substring(colon + 1));
    if (port != null) {
      return MapEntry<String, int?>(value.substring(0, colon), port);
    }
  }
  return MapEntry<String, int?>(value, null);
}

/// Parses a raw query string leniently (`+` is preserved, invalid escapes are
/// kept as-is).
Map<String, String> _parseQuery(String? query) {
  if (query == null || query.isEmpty) {
    return const <String, String>{};
  }
  final Map<String, String> params = <String, String>{};
  for (final String pair in query.split('&')) {
    if (pair.isEmpty) {
      continue;
    }
    final int eq = pair.indexOf('=');
    final String key = eq >= 0 ? pair.substring(0, eq) : pair;
    final String value = eq >= 0 ? pair.substring(eq + 1) : '';
    params[_decodeComponent(key)] = _decodeComponent(value);
  }
  return params;
}

String _normalizeHost(String host) {
  if (host.contains('%')) {
    return _decodeComponent(host);
  }
  return host;
}

String _decodeComponent(String value) {
  try {
    return Uri.decodeComponent(value);
  } on FormatException {
    return value;
  }
}

/// Dispatches one share link by scheme.
void _parseShareLink(String line, _ExtractState state) {
  // qWDTT uses `qwdtt:config?...` in some exports and `qwdtt://config?...`
  // in others; normalize the former so the shared link splitter sees an
  // authority component.
  if (line.startsWith('qwdtt:config')) {
    line = line.replaceFirst('qwdtt:config', 'qwdtt://config');
  }
  final int schemeEnd = line.indexOf('://');
  if (schemeEnd <= 0) {
    state.warnings.add('Skipped unparsable line: "${_snippet(line)}".');
    return;
  }
  final String scheme = line.substring(0, schemeEnd).toLowerCase();
  switch (scheme) {
    case 'vless':
      _parseVlessTrojan(line, 'vless', state.proxies, state.warnings);
    case 'trojan':
      _parseVlessTrojan(line, 'trojan', state.proxies, state.warnings);
    case 'vmess':
      _parseVmess(line, state.proxies, state.warnings);
    case 'ss':
      _parseShadowsocks(line, state.proxies, state.warnings);
    case 'hysteria2':
    case 'hy2':
      _parseHysteria2(line, state.proxies, state.warnings);
    case 'tuic':
    case 'tuic5':
      _parseTuic(line, state.proxies, state.warnings);
    case 'socks':
    case 'socks4':
    case 'socks5':
      _parseSocksHttp(
        line,
        'socks',
        state.proxies,
        state.warnings,
        defaultTls: false,
      );
    case 'http':
      _parseSocksHttp(
        line,
        'http',
        state.proxies,
        state.warnings,
        defaultTls: false,
      );
    case 'https':
      _parseSocksHttp(
        line,
        'http',
        state.proxies,
        state.warnings,
        defaultTls: true,
      );
    case 'wireguard':
    case 'wg':
    case 'awg':
      _parseWireguard(line, state.proxies, state.warnings);
    case 'vpn':
      _parseAmneziaVpn(line, state.proxies, state.warnings);
    case 'masque':
      _parseMasque(line, state.proxies, state.warnings);
    case 'slipstream':
      _parseSlipstream(line, state.proxies, state.warnings);
    case 'dnstt':
      _parseDnstt(line, state.proxies, state.warnings);
    case 'ssh':
      _parseSsh(line, state.proxies, state.warnings);
    case 'ghost':
      _parseGhostLink(line, state);
    case 'wdtt':
      _parseLegacyWdttLink(line, state);
    case 'qwdtt':
      _parseQwdttLink(line, state);
    case 'ssr':
      state.warnings.add('ssr share links are not supported; skipped.');
    default:
      state.warnings.add('Skipped link with unsupported scheme "$scheme".');
  }
}

/// Legacy `wdtt://<host>:<dtlsPort>:<directPort>:<localPort>:<password>:<hash>`
/// links written by older WDTT clients. The local listen port is irrelevant to
/// the native outbound; the direct port is kept as the no-DTLS listener.
void _parseLegacyWdttLink(String line, _ExtractState state) {
  final String body = line.substring('wdtt://'.length).split('#').first.trim();
  final List<String> parts = body.split(':');
  if (parts.length < 5) {
    state.warnings.add('Skipped wdtt:// link: malformed fields.');
    return;
  }
  final String host = parts[0].trim();
  final int dtlsPort = int.tryParse(parts[1]) ?? 56000;
  final int? directPort = int.tryParse(parts[2]);
  final String password = parts[4];
  final String hash = parts.length > 5 ? parts.sublist(5).join(':').trim() : '';
  if (host.isEmpty || password.isEmpty) {
    state.warnings.add('Skipped wdtt:// link: missing host or password.');
    return;
  }
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'qwdtt',
    'tag': 'WDTT $host',
    'peer': _qwdttPeerWithPort(host, dtlsPort),
    'password': password,
    'workers': 9,
    'mode': 'wg',
    'vk_auth': 'teams',
  };
  if (directPort != null && directPort > 0) {
    outbound['direct_peer'] = _qwdttPeerPort(
      outbound['peer']! as String,
      directPort,
    );
  }
  final List<String> hashes = _qwdttHashes(hash);
  if (hashes.isNotEmpty) {
    outbound['vk_hashes'] = hashes;
    state.warnings.add(
      'WDTT link "$host": VK call hashes are imported but the native client '
      'uses the VK Teams guest credential flow.',
    );
  }
  state.proxies.add(
    ParsedProxy(name: 'WDTT $host', type: 'qwdtt', outbound: outbound),
  );
}

/// `qwdtt://config?...` / `qwdtt:config?...` profile links. The qWDTT app
/// exports `name`, `peer`, `hashes`, `workers`, `port`, `pass` and `dk`;
/// `port` is the app's local listen port, not the server port, so it is not
/// mapped to the outbound. Optional `raw`/`direct` ports are the server's
/// raw-IP and no-DTLS listeners.
void _parseQwdttLink(String line, _ExtractState state) {
  final _Link? link = _splitLink(line);
  if (link == null) {
    state.warnings.add('Skipped unparsable qWDTT link.');
    return;
  }
  final Map<String, String> query = link.query;
  final String peer = (query['peer'] ?? '').trim();
  if (peer.isEmpty) {
    state.warnings.add('Skipped qWDTT link: missing peer.');
    return;
  }
  final String password = (query['pass'] ?? query['password'] ?? '').trim();
  if (password.isEmpty) {
    state.warnings.add('Skipped qWDTT link: missing password.');
    return;
  }
  final String name = (query['name'] ?? '').trim().isEmpty
      ? 'qwdtt'
      : query['name']!.trim();
  final int requestedWorkers = int.tryParse(query['workers'] ?? '') ?? 9;
  final int workers = requestedWorkers.clamp(1, 10);
  if (requestedWorkers > workers) {
    state.warnings.add(
      'qWDTT link "$name": workers capped at $workers (TURN quota).',
    );
  }
  final List<String> hashes = _qwdttHashes(query['hashes']);
  final bool rawtun = query['rawtun'] == '1' || query['rawtun'] == 'true';
  final String mode = _qwdttMode(
    (query['mode'] ?? (rawtun ? 'raw' : '')).toLowerCase(),
  );
  final String peerWithPort = _qwdttPeerWithPort(
    peer,
    query['dtls_port'] ?? query['server_port'],
  );
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'qwdtt',
    'tag': name,
    'peer': peerWithPort,
    'password': password,
    'workers': workers,
    'mode': mode,
    'vk_auth': 'teams',
  };
  final bool noDtls =
      query['no_dtls'] == '1' ||
      query['no_dtls'] == 'true' ||
      query['notls'] == '1' ||
      query['notls'] == 'true' ||
      mode == 'raw';
  if (noDtls) {
    outbound['no_dtls'] = true;
  }
  final int? rawPort = int.tryParse((query['raw'] ?? '').trim());
  if (mode == 'raw') {
    outbound['raw_peer'] = rawPort != null && rawPort > 0
        ? _qwdttPeerPort(peerWithPort, rawPort)
        : _qwdttPeerPort(peerWithPort, 56003);
  }
  final int? directPort = int.tryParse(
    (query['direct'] ?? query['direct_port'] ?? '').trim(),
  );
  if (directPort != null && directPort > 0) {
    outbound['direct_peer'] = _qwdttPeerPort(peerWithPort, directPort);
  }
  if (hashes.isNotEmpty) {
    outbound['vk_hashes'] = hashes;
    state.warnings.add(
      'qWDTT link "$name": VK call hashes are imported but the native '
      'client uses the VK Teams guest credential flow.',
    );
  }
  state.proxies.add(ParsedProxy(name: name, type: 'qwdtt', outbound: outbound));
}

/// `ghost://<payload>` links carry either one outbound object or a whole
/// sing-box config (`outbounds`/`endpoints`, or a JSON array): the payload is
/// JSON encoded as base64/base64url (padding optional, percent-encoding
/// tolerated) or supplied as raw JSON. Any `#fragment` is ignored. Limiter
/// outbounds in the payload become [ParsedWrapper] layers.
void _parseGhostLink(String link, _ExtractState state) {
  final int schemeEnd = link.indexOf('://');
  final String payload = schemeEnd < 0
      ? ''
      : link.substring(schemeEnd + 3).trim();
  if (payload.isEmpty) {
    state.warnings.add('Skipped ghost link without a payload.');
    return;
  }
  // Try the payload as-is first (base64 JSON, then raw JSON), then without a
  // trailing `#fragment`, then percent-decoded: only then can a mangled raw
  // JSON document lose characters it legitimately contains (e.g. `%20`).
  final List<String> candidates = <String>[payload];
  final int fragment = payload.lastIndexOf('#');
  if (fragment >= 0) {
    candidates.add(payload.substring(0, fragment));
  }
  if (payload.contains('%')) {
    try {
      final String percentDecoded = Uri.decodeComponent(payload);
      if (!candidates.contains(percentDecoded)) {
        candidates.add(percentDecoded);
        final int decodedFragment = percentDecoded.lastIndexOf('#');
        if (decodedFragment >= 0) {
          candidates.add(percentDecoded.substring(0, decodedFragment));
        }
      }
    } on ArgumentError {
      // Not percent-encoded after all; keep the raw payload.
    }
  }
  Object? decoded;
  for (final String candidate in candidates) {
    decoded = _decodeGhostPayload(candidate);
    if (decoded != null) {
      break;
    }
  }
  if (decoded == null) {
    state.warnings.add('Skipped unparsable ghost link: "${_snippet(link)}".');
    return;
  }
  final int proxiesBefore = state.proxies.length;
  final int wrappersBefore = state.wrappers.length;
  final int warningsBefore = state.warnings.length;
  _extractFromJson(decoded, state);
  if (state.proxies.length == proxiesBefore &&
      state.wrappers.length == wrappersBefore &&
      state.warnings.length == warningsBefore) {
    state.warnings.add('ghost link contained no importable proxies.');
  }
}

/// Decodes one `ghost://` payload: base64/base64url JSON first, then a raw
/// JSON document. Returns null when the payload is neither.
Object? _decodeGhostPayload(String payload) {
  final Uint8List? bytes = _tryDecodeBase64Bytes(payload);
  if (bytes != null) {
    final Object? decoded = _tryJsonDecode(
      utf8.decode(bytes, allowMalformed: true),
    );
    if (decoded != null) {
      return decoded;
    }
  }
  if (payload.startsWith('{') || payload.startsWith('[')) {
    return _tryJsonDecode(payload);
  }
  return null;
}

Object? _tryJsonDecode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// Applies the common `?security/sni/pbk/sid/fp/alpn/type|net/path/host/...`
/// share-link parameters to [outbound]. Returns a skip reason when the proxy
/// should be dropped (unsupported transports such as meek/mekya), or null on
/// success.
String? _applyTlsAndTransport(
  Map<String, Object?> outbound,
  Map<String, String> query,
  bool tlsDefault,
) {
  final String transportType = (query['type'] ?? query['net'] ?? '')
      .trim()
      .toLowerCase();
  if (!_transportTypes.contains(transportType)) {
    return 'Unsupported transport "$transportType"; proxy skipped.';
  }
  String security = (query['security'] ?? '').trim().toLowerCase();
  if (security == 'xtls') {
    security = 'tls';
  }
  final String pbk = (query['pbk'] ?? '').trim();
  final bool reality = security == 'reality' || pbk.isNotEmpty;
  final bool enableTls = security == 'none'
      ? false
      : (security == 'tls' || reality || tlsDefault);
  if (enableTls) {
    final Map<String, Object?> tls = <String, Object?>{'enabled': true};
    final String sni = (query['sni'] ?? query['peer'] ?? '').trim();
    if (sni.isNotEmpty) {
      tls['server_name'] = sni;
    }
    if (reality) {
      final String sid = (query['sid'] ?? '').trim();
      tls['reality'] = <String, Object?>{
        'enabled': true,
        if (pbk.isNotEmpty) 'public_key': pbk,
        if (sid.isNotEmpty) 'short_id': sid,
      };
      final String fp = (query['fp'] ?? '').trim();
      tls['utls'] = <String, Object?>{
        'enabled': true,
        'fingerprint': fp.isEmpty ? 'chrome' : fp,
      };
    } else {
      final String fp = (query['fp'] ?? '').trim();
      if (fp.isNotEmpty) {
        tls['utls'] = <String, Object?>{'enabled': true, 'fingerprint': fp};
      }
    }
    final String insecure = (query['insecure'] ?? query['allowInsecure'] ?? '')
        .trim();
    if (_isTruthy(insecure)) {
      tls['insecure'] = true;
    }
    final List<String> alpn = _splitList(query['alpn']);
    if (alpn.isNotEmpty) {
      tls['alpn'] = alpn;
    }
    outbound['tls'] = tls;
  }
  final Map<String, Object?>? transport = _buildTransport(
    transportType,
    path: query['path'] ?? '',
    host: query['host'] ?? '',
    serviceName: query['serviceName'] ?? query['service_name'] ?? '',
    headerType: query['headerType'] ?? '',
    maxEarlyData: _toInt(query['ed']),
    earlyDataHeaderName: query['eh'] ?? '',
    mode: (query['mode'] ?? '').trim(),
    xPaddingBytes: (query['x_padding_bytes'] ?? query['xPaddingBytes'] ?? '')
        .trim(),
  );
  if (transport != null) {
    outbound['transport'] = transport;
  }
  // Non-standard convenience parameter used by subscription injectors to
  // pre-wire a proxy chain (e.g. VLESS over a Jitsi outbound). Xray/other
  // clients ignore unknown query keys, so the same link still works elsewhere.
  final String detour = (query['detour'] ?? '').trim();
  if (detour.isNotEmpty) {
    outbound['detour'] = detour;
  }
  return null;
}

/// vless/trojan links: `scheme://secret@host:port?params#name`.
void _parseVlessTrojan(
  String link,
  String type,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable $type link: "${_snippet(link)}".');
    return;
  }
  final String secret = parts.userInfo.trim();
  if (secret.isEmpty) {
    warnings.add('Skipped $type link: missing credentials.');
    return;
  }
  final String host = parts.host;
  final int port = parts.effectivePort(443);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': type,
    'server': host,
    'server_port': port,
  };
  if (type == 'vless') {
    outbound['uuid'] = secret;
    final String flow = (parts.query['flow'] ?? '').trim();
    if (flow.isNotEmpty) {
      outbound['flow'] = flow;
    }
    final String encryption = (parts.query['encryption'] ?? '').trim();
    if (encryption.isNotEmpty && encryption.toLowerCase() != 'none') {
      outbound['encryption'] = encryption;
    }
  } else {
    outbound['password'] = secret;
  }
  final String? skipReason = _applyTlsAndTransport(
    outbound,
    parts.query,
    type == 'trojan',
  );
  if (skipReason != null) {
    warnings.add(skipReason);
    return;
  }
  final String name = _proxyName(parts.fragment, host, port);
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: type, outbound: outbound));
}

/// vmess links: base64 v2rayN JSON body, or URL-style `vmess://uuid@host:port`.
void _parseVmess(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final String remainderWithSuffix = link.substring('vmess://'.length);
  String remainder = remainderWithSuffix;
  String explicitName = '';
  final int hash = remainder.indexOf('#');
  if (hash >= 0) {
    explicitName = _decodeComponent(remainder.substring(hash + 1)).trim();
    remainder = remainder.substring(0, hash);
  }

  if (remainder.contains('@')) {
    // URL-style: vless-like params plus uuid and scy.
    final _Link? parts = _splitLink(link);
    if (parts == null || parts.host.isEmpty) {
      warnings.add('Skipped unparsable vmess link: "${_snippet(link)}".');
      return;
    }
    final String uuid = parts.userInfo.trim();
    if (uuid.isEmpty) {
      warnings.add('Skipped vmess link: missing uuid.');
      return;
    }
    final String host = parts.host;
    final int port = parts.effectivePort(443);
    final Map<String, Object?> outbound = <String, Object?>{
      'type': 'vmess',
      'server': host,
      'server_port': port,
      'uuid': uuid,
      'alter_id': _toInt(parts.query['aid'] ?? parts.query['alterId']) ?? 0,
    };
    String scy = (parts.query['scy'] ?? parts.query['encryption'] ?? '').trim();
    if (scy.isEmpty) {
      scy = 'auto';
    }
    outbound['security'] = scy;
    final bool tlsDefault =
        _isTruthy(parts.query['tls']) ||
        (parts.query['security'] ?? '').trim().toLowerCase() == 'tls';
    final String? skipReason = _applyTlsAndTransport(
      outbound,
      parts.query,
      tlsDefault,
    );
    if (skipReason != null) {
      warnings.add(skipReason);
      return;
    }
    final String name = _proxyName(parts.fragment, host, port);
    outbound['tag'] = name;
    proxies.add(ParsedProxy(name: name, type: 'vmess', outbound: outbound));
    return;
  }

  // Base64 v2rayN JSON body.
  final String? jsonText = _tryDecodeBase64(remainder);
  Object? decoded;
  bool isJson = false;
  if (jsonText != null) {
    try {
      decoded = jsonDecode(jsonText);
      isJson = true;
    } on FormatException {
      isJson = false;
    }
  }
  if (!isJson || decoded is! Map) {
    warnings.add('Skipped unparsable vmess link: "${_snippet(link)}".');
    return;
  }
  final Map<String, Object?> payload = Map<String, Object?>.from(decoded);
  final String server = _string(payload['add'] ?? payload['address']);
  final int? port = _toInt(payload['port']);
  final String uuid = _string(payload['id']);
  if (server.isEmpty || port == null || port <= 0 || uuid.isEmpty) {
    warnings.add('Skipped vmess link: missing server settings.');
    return;
  }
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'vmess',
    'server': server,
    'server_port': port,
    'uuid': uuid,
    'alter_id': _toInt(payload['aid'] ?? payload['alterId']) ?? 0,
  };
  String scy = _string(payload['scy']);
  final String legacySecurity = _string(payload['security']);
  final String legacyLower = legacySecurity.trim().toLowerCase();
  if (scy.isEmpty &&
      legacySecurity.isNotEmpty &&
      legacyLower != 'tls' &&
      legacyLower != 'reality' &&
      legacyLower != 'none') {
    scy = legacySecurity;
  }
  outbound['security'] = scy.isEmpty ? 'auto' : scy;
  final String host = _string(payload['host']);
  final String sniField = _string(payload['sni'] ?? payload['peer']);
  final bool legacySecurityIsTls =
      legacyLower == 'tls' || legacyLower == 'reality' || legacyLower == 'xtls';
  final Map<String, String> query = <String, String>{
    'net': _string(payload['net']),
    'headerType': _string(payload['type']),
    'host': host,
    'path': _string(payload['path']),
    'sni': sniField.isNotEmpty ? sniField : host,
    'fp': _string(payload['fp']),
    'security': legacySecurityIsTls ? legacyLower : '',
    'insecure': _string(payload['insecure'] ?? payload['allowInsecure']),
    'alpn': _string(payload['alpn']),
  };
  final String? skipReason = _applyTlsAndTransport(
    outbound,
    query,
    _tlsFieldTruthy(payload['tls']),
  );
  if (skipReason != null) {
    warnings.add(skipReason);
    return;
  }
  String name = _string(payload['ps']);
  if (name.isEmpty && explicitName.isNotEmpty) {
    name = explicitName;
  }
  if (name.isEmpty) {
    name = '$server:$port';
  }
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: 'vmess', outbound: outbound));
}

/// Shadowsocks links: SIP002 (`ss://userinfo@host:port?plugin=...`) and the
/// legacy all-base64 form (`ss://base64(method:password@host:port)`).
void _parseShadowsocks(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final String body = link.substring('ss://'.length);
  Map<String, String> query = const <String, String>{};
  String fragment = '';
  String host;
  int? port;
  String userInfo;

  if (body.contains('@')) {
    final _Link? parts = _splitLink(link);
    if (parts == null || parts.host.isEmpty) {
      warnings.add('Skipped unparsable ss link: "${_snippet(link)}".');
      return;
    }
    userInfo = parts.userInfo;
    host = parts.host;
    port = parts.hasPort && parts.port > 0 ? parts.port : null;
    query = parts.query;
    fragment = parts.fragment ?? '';
  } else {
    // Legacy: base64 body decodes to method:password@host:port.
    String blob = body;
    final int bodyHash = blob.indexOf('#');
    if (bodyHash >= 0) {
      fragment = _decodeComponent(blob.substring(bodyHash + 1)).trim();
      blob = blob.substring(0, bodyHash);
    }
    final int bodyQuestion = blob.indexOf('?');
    if (bodyQuestion >= 0) {
      query = _parseQuery(blob.substring(bodyQuestion + 1));
      blob = blob.substring(0, bodyQuestion);
    }
    final String? decoded = _tryDecodeBase64(blob);
    if (decoded == null || !decoded.contains('@')) {
      warnings.add('Skipped unparsable ss link: "${_snippet(link)}".');
      return;
    }
    final int at = decoded.lastIndexOf('@');
    userInfo = decoded.substring(0, at);
    final MapEntry<String, int?> parsed = _parseHostPort(
      decoded.substring(at + 1),
    );
    host = parsed.key;
    port = parsed.value;
  }

  String method;
  String password;
  final int colon = userInfo.indexOf(':');
  if (colon >= 0) {
    // Plain SIP002 userinfo (already percent-decoded).
    method = userInfo.substring(0, colon).trim();
    password = userInfo.substring(colon + 1);
  } else {
    final String? decodedPair = _tryDecodeBase64(userInfo);
    if (decodedPair == null) {
      warnings.add('Skipped ss link: could not decode credentials.');
      return;
    }
    final int pairColon = decodedPair.indexOf(':');
    if (pairColon < 0) {
      warnings.add('Skipped ss link: could not decode credentials.');
      return;
    }
    method = decodedPair.substring(0, pairColon).trim();
    password = decodedPair.substring(pairColon + 1);
  }
  if (method.isEmpty || password.isEmpty) {
    warnings.add('Skipped ss link: missing method or password.');
    return;
  }
  if (port == null) {
    warnings.add('Skipped ss link: missing port.');
    return;
  }

  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'shadowsocks',
    'server': host,
    'server_port': port,
    'method': method,
    'password': password,
  };
  final String pluginRaw = (query['plugin'] ?? '').trim();
  if (pluginRaw.isNotEmpty) {
    final int semi = pluginRaw.indexOf(';');
    final String pluginName =
        (semi >= 0 ? pluginRaw.substring(0, semi) : pluginRaw).trim();
    final String pluginOpts = semi >= 0 ? pluginRaw.substring(semi + 1) : '';
    if (pluginName.isNotEmpty) {
      outbound['plugin'] = _normalizePluginName(pluginName);
      if (pluginOpts.isNotEmpty) {
        outbound['plugin_opts'] = pluginOpts;
      }
    }
  }
  final String name = _proxyName(fragment, host, port);
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: 'shadowsocks', outbound: outbound));
}

/// Maps plugin names to their sing-box executables (`simple-obfs`/`obfs`
/// ship as `obfs-local`).
String _normalizePluginName(String plugin) {
  final String lower = plugin.trim().toLowerCase();
  if (lower == 'simple-obfs' || lower == 'obfs') {
    return 'obfs-local';
  }
  return plugin.trim();
}

/// hysteria2/hy2 links: `hysteria2://password@host:port?params#name`.
void _parseHysteria2(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable hysteria2 link: "${_snippet(link)}".');
    return;
  }
  final String host = parts.host;
  final int port = parts.effectivePort(443);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'hysteria2',
    'server': host,
    'server_port': port,
  };
  final String password = parts.userInfo.trim();
  if (password.isNotEmpty) {
    outbound['password'] = password;
  }
  final String obfs = (parts.query['obfs'] ?? '').trim();
  final String obfsPassword = (parts.query['obfs-password'] ?? '').trim();
  if (obfs.isNotEmpty && obfs.toLowerCase() != 'none') {
    outbound['obfs'] = <String, Object?>{
      'type': obfs,
      if (obfsPassword.isNotEmpty) 'password': obfsPassword,
    };
  }
  final String mport = (parts.query['mport'] ?? '').trim();
  if (mport.isNotEmpty) {
    final List<String> ports = mport
        .split(',')
        .map((String p) => p.trim().replaceAll('-', ':'))
        .where((String p) => p.isNotEmpty)
        .toList();
    if (ports.isNotEmpty) {
      outbound['server_ports'] = ports;
    }
  }
  final Map<String, Object?> tls = <String, Object?>{'enabled': true};
  final String sni = (parts.query['sni'] ?? '').trim();
  if (sni.isNotEmpty) {
    tls['server_name'] = sni;
  }
  if (_isTruthy(parts.query['insecure'])) {
    tls['insecure'] = true;
  }
  final List<String> alpn = _splitList(parts.query['alpn']);
  if (alpn.isNotEmpty) {
    tls['alpn'] = alpn;
  }
  outbound['tls'] = tls;
  final String name = _proxyName(parts.fragment, host, port);
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: 'hysteria2', outbound: outbound));
}

/// tuic links: `tuic://uuid:password@host:port?params#name`.
void _parseTuic(String link, List<ParsedProxy> proxies, List<String> warnings) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable tuic link: "${_snippet(link)}".');
    return;
  }
  final String host = parts.host;
  final int port = parts.effectivePort(443);
  final String congestion = (parts.query['congestion_control'] ?? '').trim();
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'tuic',
    'server': host,
    'server_port': port,
    'congestion_control': congestion.isEmpty ? 'bbr' : congestion,
  };
  final String info = parts.userInfo;
  if (info.isNotEmpty) {
    final int colon = info.indexOf(':');
    if (colon >= 0) {
      final String uuid = info.substring(0, colon).trim();
      final String password = info.substring(colon + 1).trim();
      if (uuid.isNotEmpty) {
        outbound['uuid'] = uuid;
      }
      if (password.isNotEmpty) {
        outbound['password'] = password;
      }
    } else {
      outbound['uuid'] = info.trim();
    }
  }
  final String udpRelay = (parts.query['udp_relay_mode'] ?? '').trim();
  if (udpRelay.isNotEmpty) {
    outbound['udp_relay_mode'] = udpRelay;
  }
  final Map<String, Object?> tls = <String, Object?>{'enabled': true};
  final String sni = (parts.query['sni'] ?? '').trim();
  if (sni.isNotEmpty) {
    tls['server_name'] = sni;
  }
  if (_isTruthy(parts.query['disable_sni'])) {
    tls['disable_sni'] = true;
  }
  final List<String> alpn = _splitList(parts.query['alpn']);
  if (alpn.isNotEmpty) {
    tls['alpn'] = alpn;
  }
  outbound['tls'] = tls;
  final String name = _proxyName(parts.fragment, host, port);
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: 'tuic', outbound: outbound));
}

/// socks/http(s) links: `scheme://user:pass@host:port#name`; `https` scheme or
/// a `security=tls` query parameter enables TLS.
void _parseSocksHttp(
  String link,
  String type,
  List<ParsedProxy> proxies,
  List<String> warnings, {
  required bool defaultTls,
}) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable $type link: "${_snippet(link)}".');
    return;
  }
  final int fallbackPort = type == 'http' ? (defaultTls ? 443 : 80) : 1080;
  final String host = parts.host;
  final int port = parts.effectivePort(fallbackPort);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': type,
    'server': host,
    'server_port': port,
  };
  if (type == 'socks') {
    outbound['version'] = '5';
  }
  final String userInfo = parts.userInfo;
  if (userInfo.isNotEmpty) {
    final int colon = userInfo.indexOf(':');
    if (colon >= 0) {
      outbound['username'] = userInfo.substring(0, colon);
      outbound['password'] = userInfo.substring(colon + 1);
    } else {
      outbound['username'] = userInfo;
    }
  }
  if (defaultTls ||
      (parts.query['security'] ?? '').trim().toLowerCase() == 'tls') {
    final Map<String, Object?> tls = <String, Object?>{'enabled': true};
    final String sni = (parts.query['sni'] ?? '').trim();
    if (sni.isNotEmpty) {
      tls['server_name'] = sni;
    }
    if (_isTruthy(parts.query['insecure'])) {
      tls['insecure'] = true;
    }
    outbound['tls'] = tls;
  }
  final String name = _proxyName(parts.fragment, host, port);
  outbound['tag'] = name;
  proxies.add(ParsedProxy(name: name, type: type, outbound: outbound));
}

/// wireguard/wg/awg links: `scheme://PRIVATE_KEY@host:port?params#name`.
///
/// The result is a WireGuard ENDPOINT ([ParsedProxy.isEndpoint]); the
/// sing-box-extended engine does not support wireguard outbounds. The peer
/// fields come from the query (`publickey`, `presharedkey`, `allowedips`,
/// `keepalive`), the endpoint interface addresses from `address` (bare IPs
/// gain a /32 or /128 prefix), and amnezia obfuscation parameters
/// (`jc`/`jmin`/`jmax`/`s1`..`s4`/`h1`..`h4`/`i1`..`i5`) nest into the
/// endpoint's `amnezia` object (with mtu clamped to at most 1280, default
/// 1280; without amnezia mtu defaults to 1408). This fork's engine schema
/// has no `reserved` field, so it is ignored with a warning.
void _parseWireguard(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable wireguard link: "${_snippet(link)}".');
    return;
  }
  final Map<String, String> query = parts.query;
  final String host = parts.host;
  final int port = parts.effectivePort(51820);
  final String name = _proxyName(parts.fragment, host, port);
  // The fork's wireguard endpoint/peer schema carries no `reserved` field;
  // nothing is emitted for it.
  if (query.containsKey('reserved') || query.containsKey('client_id')) {
    warnings.add(
      'wireguard "reserved" is not supported by this sing-box build; ignored.',
    );
  }
  final String userInfo = parts.userInfo.trim();
  final String queryKey = (query['privatekey'] ?? query['private_key'] ?? '')
      .trim();
  final String privateKey = userInfo.isNotEmpty ? userInfo : queryKey;
  if (privateKey.isEmpty) {
    warnings.add('Skipped wireguard link: missing private key.');
    return;
  }
  final String publicKey = (query['publickey'] ?? query['public_key'] ?? '')
      .trim();
  if (publicKey.isEmpty) {
    warnings.add('Skipped wireguard link: missing peer public key.');
    return;
  }
  final List<String> addressItems = _splitList(query['address']);
  if (addressItems.isEmpty) {
    warnings.add('Skipped wireguard link: missing endpoint address.');
    return;
  }
  final String preSharedKey =
      (query['presharedkey'] ?? query['preshared_key'] ?? '').trim();
  final List<String> allowedIps = _splitList(
    query['allowedips'] ?? query['allowed_ips'],
  );
  final int? keepalive = _toInt(query['keepalive']);
  final Map<String, Object?>? amnezia = _parseAwgQuery(query, warnings);
  final int? mtuParam = _toInt(query['mtu']);
  final int mtu = amnezia != null
      ? (mtuParam == null ? 1280 : (mtuParam < 1280 ? mtuParam : 1280))
      : (mtuParam ?? 1408);
  final Map<String, Object?> endpoint = <String, Object?>{
    'type': 'wireguard',
    'tag': name,
    'mtu': mtu,
    'address': _cidrizeAddressList(addressItems),
    'private_key': privateKey,
    'peers': <Map<String, Object?>>[
      <String, Object?>{
        'address': host,
        'port': port,
        'public_key': publicKey,
        if (preSharedKey.isNotEmpty) 'pre_shared_key': preSharedKey,
        'allowed_ips': allowedIps.isNotEmpty
            ? allowedIps
            : const <String>['0.0.0.0/0', '::/0'],
        'persistent_keepalive_interval': ?keepalive,
      },
    ],
    'amnezia': ?amnezia,
  };
  proxies.add(
    ParsedProxy(
      name: name,
      type: 'wireguard',
      outbound: endpoint,
      isEndpoint: true,
    ),
  );
}

/// Builds the sing-box-extended `amnezia` object out of an amnezia share-link
/// query, or null when the query carries no amnezia parameters. The
/// masquerade sugar keys `id`/`ip`/`ib` have no equivalent in this fork's
/// schema and are ignored with a warning (once, when any is present).
Map<String, Object?>? _parseAwgQuery(
  Map<String, String> query,
  List<String> warnings,
) {
  if (query.containsKey('id') ||
      query.containsKey('ip') ||
      query.containsKey('ib')) {
    warnings.add(
      'amnezia masquerade sugar (id/ip/ib) is not supported by this '
      'sing-box build; ignored.',
    );
  }
  return _parseAwgParams(query, warnings);
}

/// Shared amnezia-parameter collector, operating on a map whose keys are
/// already lowercase (a share-link query map, or a lowercased WireGuard INI
/// section map). Recognizes:
///
/// - `jc`, `jmin`, `jmax`, `s1`..`s4`: integers; values that fail to parse
///   as integers are omitted with a warning;
/// - `h1`..`h4`: `\d+(-\d+)?` header values - pure integers pass through as
///   JSON numbers, `N-M` ranges as the verbatim string (the engine's
///   `badoption.Range<uint32>` accepts either shape; there is no other
///   amnezia field in this fork);
/// - `i1`..`i5`: verbatim obfuscation templates; empty values are omitted.
///
/// Returns null when none of the amnezia keys are present.
Map<String, Object?>? _parseAwgParams(
  Map<String, String> params,
  List<String> warnings,
) {
  const Set<String> amneziaKeys = <String>{
    'jc',
    'jmin',
    'jmax',
    's1',
    's2',
    's3',
    's4',
    'h1',
    'h2',
    'h3',
    'h4',
    'i1',
    'i2',
    'i3',
    'i4',
    'i5',
  };
  bool any = false;
  for (final String key in amneziaKeys) {
    if (params.containsKey(key)) {
      any = true;
      break;
    }
  }
  if (!any) {
    return null;
  }
  final Map<String, Object?> amnezia = <String, Object?>{};
  for (final String key in const <String>[
    'jc',
    'jmin',
    'jmax',
    's1',
    's2',
    's3',
    's4',
  ]) {
    if (!params.containsKey(key)) {
      continue;
    }
    final int? value = _toInt(params[key]);
    if (value == null) {
      warnings.add('amnezia "$key" is not an integer; ignored.');
      continue;
    }
    amnezia[key] = value;
  }
  for (final String key in const <String>['h1', 'h2', 'h3', 'h4']) {
    if (!params.containsKey(key)) {
      continue;
    }
    final String raw = (params[key] ?? '').trim();
    if (!_awgRangePattern.hasMatch(raw)) {
      warnings.add('amnezia "$key" is not a number or "N-M" range; ignored.');
      continue;
    }
    final int? numeric = int.tryParse(raw);
    amnezia[key] = raw.contains('-') || numeric == null ? raw : numeric;
  }
  for (final String key in const <String>['i1', 'i2', 'i3', 'i4', 'i5']) {
    if (!params.containsKey(key)) {
      continue;
    }
    final String raw = (params[key] ?? '').trim();
    if (raw.isNotEmpty) {
      amnezia[key] = raw;
    }
  }
  return amnezia.isEmpty ? null : amnezia;
}

/// CIDRizes wireguard interface address entries: items without a prefix get
/// `/32` when they parse as IPv4 addresses, `/128` otherwise (the engine's
/// wireguard endpoint `address` list expects `ip/prefix` entries).
List<String> _cidrizeAddressList(List<String> items) {
  final List<String> result = <String>[];
  for (final String item in items) {
    if (item.contains('/')) {
      result.add(item);
      continue;
    }
    final bool isIpv4 =
        InternetAddress.tryParse(item) != null && !item.contains(':');
    result.add(isIpv4 ? '$item/32' : '$item/128');
  }
  return result;
}

/// AmneziaVPN `vpn://` links: a base64url/base64 payload wrapping the
/// app's export JSON - qCompress-packed (4-byte big-endian uncompressed
/// length + zlib stream), raw zlib, or plain UTF-8 JSON. The root
/// `containers` list (or a root-level `awg`/`wireguard` entry acting as a
/// single implicit container) holds client configs; the container entry
/// keyed `awg`/`wireguard` carries the WireGuard INI in `last_config`
/// (preferred) or `config`, which becomes a WireGuard ENDPOINT
/// ([ParsedProxy.isEndpoint]). `$PRIMARY_DNS`/`$SECONDARY_DNS` placeholders
/// in the INI are substituted from the root `dns1`/`dns2`
/// (defaults `1.1.1.1`/`1.0.0.1`).
void _parseAmneziaVpn(
  String line,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  if (line.length > _maxVpnLinkLength) {
    warnings.add('Skipped vpn:// link: payload exceeds the 64 KiB limit.');
    return;
  }
  String body = line.substring(line.indexOf('://') + 3);
  String? fragment;
  final int hash = body.indexOf('#');
  if (hash >= 0) {
    final String label = _decodeComponent(body.substring(hash + 1)).trim();
    if (label.isNotEmpty) {
      fragment = label;
    }
    body = body.substring(0, hash);
  }
  final Uint8List? bytes = _tryDecodeBase64Bytes(body);
  if (bytes == null || bytes.isEmpty) {
    warnings.add('Skipped vpn:// link: could not decode the payload.');
    return;
  }
  String? jsonText;
  // Fallback order: (a) qCompress stream, (b) raw zlib, (c) plain UTF-8
  // JSON; the first successful decode wins.
  if (bytes.length > 4) {
    final int uncompressedLength =
        (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    if (uncompressedLength <= _maxAmneziaPayloadBytes) {
      jsonText = _tryZlibDecode(bytes.sublist(4));
    }
  }
  jsonText ??= _tryZlibDecode(bytes);
  jsonText ??= utf8.decode(bytes, allowMalformed: true);
  Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException {
    warnings.add('Skipped vpn:// link: payload is not valid JSON.');
    return;
  }
  if (decoded is! Map) {
    warnings.add('Skipped vpn:// link: payload is not a JSON object.');
    return;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);
  final Object? containersValue = root['containers'];
  final List<Object?>? containers = containersValue is List
      ? List<Object?>.from(containersValue)
      : (root['awg'] is Map || root['wireguard'] is Map)
      ? <Object?>[root]
      : null;
  if (containers == null) {
    warnings.add('Skipped vpn:// link: no wireguard container found.');
    return;
  }
  final String primaryDns = _dnsOrDefault(_string(root['dns1']), '1.1.1.1');
  final String secondaryDns = _dnsOrDefault(_string(root['dns2']), '1.0.0.1');
  final List<Map<String, Object?>> endpoints = <Map<String, Object?>>[];
  final List<int> containerIndexes = <int>[];
  for (int i = 0; i < containers.length; i++) {
    final Map<String, Object?>? endpoint = _amneziaContainerEndpoint(
      containers[i],
      primaryDns,
      secondaryDns,
      warnings,
    );
    if (endpoint == null) {
      warnings.add(
        'Skipped Amnezia container without a usable wireguard config.',
      );
      continue;
    }
    endpoints.add(endpoint);
    containerIndexes.add(i);
  }
  if (endpoints.isEmpty) {
    return;
  }
  String baseName = fragment ?? _string(root['description']).trim();
  if (baseName.isEmpty) {
    baseName = 'amnezia-awg';
  }
  for (int i = 0; i < endpoints.length; i++) {
    final String name = endpoints.length > 1
        ? '$baseName-${containerIndexes[i] + 1}'
        : baseName;
    final Map<String, Object?> endpoint = Map<String, Object?>.from(
      endpoints[i],
    );
    endpoint['tag'] = name;
    proxies.add(
      ParsedProxy(
        name: name,
        type: 'wireguard',
        outbound: endpoint,
        isEndpoint: true,
      ),
    );
  }
}

/// Extracts the wireguard endpoint map (WITHOUT a `tag`; the caller adds it)
/// from one Amnezia container: the container entry keyed `awg`/`wireguard`
/// (its lowercase key contains `awg` or equals `wireguard`) holds the
/// WireGuard INI in `last_config` (preferred) or `config`. Returns null when
/// the container has no parseable wireguard INI.
Map<String, Object?>? _amneziaContainerEndpoint(
  Object? containerValue,
  String primaryDns,
  String secondaryDns,
  List<String> warnings,
) {
  if (containerValue is! Map) {
    return null;
  }
  final Map<String, Object?> container = Map<String, Object?>.from(
    containerValue,
  );
  for (final MapEntry<String, Object?> entry in container.entries) {
    final String key = entry.key.trim().toLowerCase();
    final bool keyMatches = key.contains('awg') || key == 'wireguard';
    if (!keyMatches || entry.value is! Map) {
      continue;
    }
    final Map<String, Object?> containerEntry = Map<String, Object?>.from(
      entry.value! as Map,
    );
    final Object? lastConfig = containerEntry['last_config'];
    final Object? config = containerEntry['config'];
    String? ini;
    if (lastConfig is String && lastConfig.trim().isNotEmpty) {
      ini = lastConfig;
    } else if (config is String && config.trim().isNotEmpty) {
      ini = config;
    }
    if (ini == null) {
      continue;
    }
    final String prepared = ini
        .replaceAll('\$PRIMARY_DNS', primaryDns)
        .replaceAll('\$SECONDARY_DNS', secondaryDns);
    return _parseWireguardIni(prepared, warnings);
  }
  return null;
}

/// Substitution source for the Amnezia INI DNS placeholders: [value] when it
/// is a non-empty string, else [fallback].
String _dnsOrDefault(String value, String fallback) {
  final String trimmed = value.trim();
  return trimmed.isEmpty ? fallback : trimmed;
}

/// zlib-inflates [bytes] into UTF-8 text, or null when it is not a valid
/// zlib stream (or inflates to nothing).
String? _tryZlibDecode(List<int> bytes) {
  try {
    final List<int> inflated = ZLibDecoder().convert(bytes);
    if (inflated.isEmpty) {
      return null;
    }
    return utf8.decode(inflated, allowMalformed: true);
  } on Object {
    return null;
  }
}

/// Parses a WireGuard INI config (an Amnezia container's `last_config`) into
/// a sing-box WireGuard endpoint map WITHOUT a `tag` (the caller adds it), or
/// null when a required field is missing: the interface PrivateKey, or any
/// peer's PublicKey / `host:port` Endpoint (bracketed IPv6 endpoints are
/// fine). Keys are matched case-insensitively; `#`/`;` lines are comments.
/// `[Interface]` contributes PrivateKey (required), Address (comma list;
/// bare IPs gain a /32 or /128 prefix; the key is omitted when absent), MTU
/// and the amnezia keys (`Jc`/`Jmin`/`Jmax`/`S1`..`S4`/`H1`..`H4`/
/// `I1`..`I5`, same rules as the share-link query). ALL `[Peer]` sections
/// (usually one) contribute peers: PublicKey (required), PresharedKey,
/// AllowedIPs (defaults `0.0.0.0/0` + `::/0`), Endpoint (required),
/// PersistentKeepalive (integer seconds). The mtu rules match the share
/// links: at most 1280 with amnezia (default 1280), else 1408.
Map<String, Object?>? _parseWireguardIni(String ini, List<String> warnings) {
  final Map<String, String> interfaceKeys = <String, String>{};
  final List<Map<String, String>> peerSections = <Map<String, String>>[];
  // Keys before a section header (or in unknown sections) land here and are
  // discarded.
  Map<String, String> current = <String, String>{};
  for (final String rawLine in ini.split(_lineBreak)) {
    final String line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
      continue;
    }
    if (line.startsWith('[') && line.endsWith(']')) {
      final String section = line
          .substring(1, line.length - 1)
          .trim()
          .toLowerCase();
      if (section == 'interface') {
        current = interfaceKeys;
      } else if (section == 'peer') {
        final Map<String, String> peerKeys = <String, String>{};
        peerSections.add(peerKeys);
        current = peerKeys;
      } else {
        current = <String, String>{};
      }
      continue;
    }
    final int eq = line.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final String key = line.substring(0, eq).trim().toLowerCase();
    if (key.isEmpty) {
      continue;
    }
    current[key] = line.substring(eq + 1).trim();
  }

  final String privateKey =
      (interfaceKeys['privatekey'] ?? interfaceKeys['private_key'] ?? '')
          .trim();
  if (privateKey.isEmpty) {
    return null;
  }
  final List<String> address = _cidrizeAddressList(
    _splitList(interfaceKeys['address']),
  );
  final Map<String, Object?>? amnezia = _parseAwgParams(
    interfaceKeys,
    warnings,
  );
  final List<Map<String, Object?>> peers = <Map<String, Object?>>[];
  for (final Map<String, String> peerKeys in peerSections) {
    final String publicKey =
        (peerKeys['publickey'] ?? peerKeys['public_key'] ?? '').trim();
    final String endpointValue = (peerKeys['endpoint'] ?? '').trim();
    if (publicKey.isEmpty || endpointValue.isEmpty) {
      return null;
    }
    final MapEntry<String, int?> parsed = _parseHostPort(endpointValue);
    final String peerHost = parsed.key;
    final int? peerPort = parsed.value;
    if (peerHost.isEmpty || peerPort == null) {
      return null;
    }
    final String preSharedKey =
        (peerKeys['presharedkey'] ?? peerKeys['preshared_key'] ?? '').trim();
    final int? keepalive = _toInt(peerKeys['persistentkeepalive']);
    final List<String> allowedIps = _splitList(peerKeys['allowedips']);
    peers.add(<String, Object?>{
      'address': peerHost,
      'port': peerPort,
      'public_key': publicKey,
      if (preSharedKey.isNotEmpty) 'pre_shared_key': preSharedKey,
      'allowed_ips': allowedIps.isNotEmpty
          ? allowedIps
          : const <String>['0.0.0.0/0', '::/0'],
      'persistent_keepalive_interval': ?keepalive,
    });
  }
  if (peers.isEmpty) {
    return null;
  }
  final int? mtuParam = _toInt(interfaceKeys['mtu']);
  final int mtu = amnezia != null
      ? (mtuParam == null ? 1280 : (mtuParam < 1280 ? mtuParam : 1280))
      : (mtuParam ?? 1408);
  return <String, Object?>{
    'type': 'wireguard',
    'mtu': mtu,
    if (address.isNotEmpty) 'address': address,
    'private_key': privateKey,
    'peers': peers,
    'amnezia': ?amnezia,
  };
}

/// masque links (format defined by this app; there is no widely adopted
/// share-link form for MASQUE):
/// `masque://[profile_private_key@]host:port?params#label`.
///
/// Query parameters (all optional): `system`, `use_http2`/`http2` and
/// `use_ipv6`/`ipv6` booleans; `allowed_ips`/`allowedips` (comma list);
/// `udp_timeout`, `udp_keepalive_period`, `reconnect_delay` durations
/// (`N`, `N.N` with an ms/s/m/h unit; a bare integer gains an `s`);
/// `udp_initial_packet_size` and `cwnd` integers; `congestion_controller`
/// and `name` verbatim. The Cloudflare profile object is built from
/// `id`, `auth_token`/`token`, `private_key`/`pk`, `license_key`/`license`
/// and `recreate`, with the userinfo supplying `private_key` when the query
/// does not (query wins when both exist); it is emitted only when at least
/// one subfield is present - without one the engine self-registers a fresh
/// profile on first run. `sni` and `insecure` become the outbound's `tls`
/// object. The engine defaults the port to 443 when `port` is omitted, so
/// the key is only written for an explicit port.
void _parseMasque(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable masque link: "${_snippet(link)}".');
    return;
  }
  final Map<String, String> query = parts.query;
  final String host = parts.host;
  final int port = parts.effectivePort(0);
  final String name = _proxyName(parts.fragment, host, port > 0 ? port : 443);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'masque',
    'tag': name,
    'address': host,
    if (port > 0) 'port': port,
  };
  if (_isTruthy(query['system'])) {
    outbound['system'] = true;
  }
  if (_isTruthy(query['use_http2'] ?? query['http2'])) {
    outbound['use_http2'] = true;
  }
  if (_isTruthy(query['use_ipv6'] ?? query['ipv6'])) {
    outbound['use_ipv6'] = true;
  }
  final List<String> allowedIps = _splitList(
    query['allowed_ips'] ?? query['allowedips'],
  );
  if (allowedIps.isNotEmpty) {
    outbound['allowed_ips'] = allowedIps;
  }
  for (final String key in const <String>[
    'udp_timeout',
    'udp_keepalive_period',
    'reconnect_delay',
  ]) {
    if (!query.containsKey(key)) {
      continue;
    }
    final String raw = (query[key] ?? '').trim();
    if (_durationPattern.hasMatch(raw)) {
      outbound[key] = raw;
    } else if (int.tryParse(raw) != null) {
      outbound[key] = '${raw}s';
    } else {
      warnings.add('masque "$key" is not a valid duration; ignored.');
    }
  }
  final int? packetSize = _toInt(query['udp_initial_packet_size']);
  if (packetSize != null) {
    outbound['udp_initial_packet_size'] = packetSize;
  }
  final int? cwnd = _toInt(query['cwnd']);
  if (cwnd != null) {
    outbound['cwnd'] = cwnd;
  }
  final String congestion = (query['congestion_controller'] ?? '').trim();
  if (congestion.isNotEmpty) {
    outbound['congestion_controller'] = congestion;
  }
  final String masqueName = (query['name'] ?? '').trim();
  if (masqueName.isNotEmpty) {
    outbound['name'] = masqueName;
  }
  final Map<String, Object?> profile = <String, Object?>{};
  final String profileId = (query['id'] ?? '').trim();
  if (profileId.isNotEmpty) {
    profile['id'] = profileId;
  }
  final String authToken = (query['auth_token'] ?? query['token'] ?? '').trim();
  if (authToken.isNotEmpty) {
    profile['auth_token'] = authToken;
  }
  final String profileKey = (query['private_key'] ?? query['pk'] ?? '').trim();
  if (profileKey.isNotEmpty) {
    profile['private_key'] = profileKey;
  }
  final String licenseKey = (query['license_key'] ?? query['license'] ?? '')
      .trim();
  if (licenseKey.isNotEmpty) {
    profile['license_key'] = licenseKey;
  }
  if (_isTruthy(query['recreate'])) {
    profile['recreate'] = true;
  }
  final String userInfo = parts.userInfo.trim();
  if (userInfo.isNotEmpty && !profile.containsKey('private_key')) {
    profile['private_key'] = userInfo;
  }
  if (profile.isNotEmpty) {
    outbound['profile'] = profile;
  }
  final String sni = (query['sni'] ?? '').trim();
  final bool insecure = _isTruthy(query['insecure']);
  if (sni.isNotEmpty || insecure) {
    outbound['tls'] = <String, Object?>{
      if (sni.isNotEmpty) 'server_name': sni,
      if (insecure) 'insecure': true,
    };
  }
  proxies.add(ParsedProxy(name: name, type: 'masque', outbound: outbound));
}

/// slipstream links (format defined by this app; there is no widely adopted
/// share-link form for slipstream):
/// `slipstream://host[:port]?domain=zone&sni=...&insecure=1`
/// `&keep_alive=400ms#label`.
///
/// Links are direct-mode only: `resolvers` is never emitted. `domain` is
/// required; a link without one is skipped with a warning. Duration
/// parameters - `keep_alive_interval`/`keep_alive`, `poll_interval`/`poll`,
/// `handshake_timeout`/`handshake` and `idle_timeout`/`idle` - accept `N`,
/// `N.N` with an ms/s/m/h unit (a bare integer gains an `s`); the first
/// alias present in the query wins. `sni` and `insecure` become the
/// outbound's `tls` object, which is always emitted with `enabled: true`
/// because the protocol requires TLS. The engine defaults the port to 53
/// when `port` is omitted, so the key is only written for an explicit port.
void _parseSlipstream(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable slipstream link: "${_snippet(link)}".');
    return;
  }
  final Map<String, String> query = parts.query;
  final String host = parts.host;
  final String domain = (query['domain'] ?? '').trim();
  if (domain.isEmpty) {
    warnings.add(
      'Skipped slipstream link without "domain": "${_snippet(link)}".',
    );
    return;
  }
  final int port = parts.effectivePort(0);
  final String name = _proxyName(parts.fragment, host, port > 0 ? port : 53);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'slipstream',
    'tag': name,
    'server': host,
    if (port > 0) 'server_port': port,
    'domain': domain,
  };
  // Duration parameters; each key accepts alias parameters and the first
  // alias present in the query wins.
  const Map<String, List<String>> durationAliases = <String, List<String>>{
    'keep_alive_interval': <String>['keep_alive', 'keep_alive_interval'],
    'poll_interval': <String>['poll', 'poll_interval'],
    'handshake_timeout': <String>['handshake_timeout', 'handshake'],
    'idle_timeout': <String>['idle_timeout', 'idle'],
  };
  _applyDurationQuery(outbound, query, durationAliases, warnings, 'slipstream');
  final String sni = (query['sni'] ?? '').trim();
  final bool insecure = _isTruthy(query['insecure']);
  // The protocol requires TLS, so `enabled` is never omitted.
  outbound['tls'] = <String, Object?>{
    'enabled': true,
    if (sni.isNotEmpty) 'server_name': sni,
    if (insecure) 'insecure': true,
  };
  proxies.add(ParsedProxy(name: name, type: 'slipstream', outbound: outbound));
}

/// Applies the duration parameters keyed by [aliases] to [outbound]: each key
/// accepts alias parameters and the first alias present in [query] wins.
/// Values matching [_durationPattern] are copied verbatim and bare integers
/// gain an `s`; anything else is ignored with a
/// `<label> "<key>" is not a valid duration; ignored.` warning.
void _applyDurationQuery(
  Map<String, Object?> outbound,
  Map<String, String> query,
  Map<String, List<String>> aliases,
  List<String> warnings,
  String label,
) {
  for (final MapEntry<String, List<String>> entry in aliases.entries) {
    String? raw;
    for (final String alias in entry.value) {
      if (query.containsKey(alias)) {
        raw = (query[alias] ?? '').trim();
        break;
      }
    }
    if (raw == null) {
      continue;
    }
    if (_durationPattern.hasMatch(raw)) {
      outbound[entry.key] = raw;
    } else if (int.tryParse(raw) != null) {
      outbound[entry.key] = '${raw}s';
    } else {
      warnings.add('$label "${entry.key}" is not a valid duration; ignored.');
    }
  }
}

/// dnstt links (format defined by this app; the dnstt outbound has no widely
/// adopted share-link form):
/// `dnstt://host[:port]?domain=zone&public_key=hex[&transport=dot|udp]`
/// `[&sni=name][&insecure=1|allowInsecure=1][&idle_timeout=2m]`
/// `[&setup_timeout=10s]#label`.
///
/// `domain` (alias `zone`) and `public_key` (alias `pubkey`) are required; a
/// link without either is skipped with a warning. `transport` defaults to
/// `udp` and only `udp`/`dot` are accepted. TLS is only emitted for `dot`
/// (with `enabled: true`): `sni` and `insecure`/`allowInsecure` become that
/// `tls` object there and are ignored for `udp`. Duration parameters -
/// `idle_timeout`/`idle` and `setup_timeout`/`setup` - follow the
/// [_applyDurationQuery] rules. The engine defaults the port to 53 (udp) and
/// 853 (dot) when `port` is omitted, so the key is only written for an
/// explicit port.
void _parseDnstt(
  String link,
  List<ParsedProxy> proxies,
  List<String> warnings,
) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable dnstt link: "${_snippet(link)}".');
    return;
  }
  final Map<String, String> query = parts.query;
  final String host = parts.host;
  final String domain = (query['domain'] ?? query['zone'] ?? '').trim();
  if (domain.isEmpty) {
    warnings.add('Skipped dnstt link without "domain": "${_snippet(link)}".');
    return;
  }
  final String publicKey = (query['public_key'] ?? query['pubkey'] ?? '')
      .trim();
  if (publicKey.isEmpty) {
    warnings.add(
      'Skipped dnstt link without "public_key": "${_snippet(link)}".',
    );
    return;
  }
  final String rawTransport = (query['transport'] ?? '').trim().toLowerCase();
  final String transport = rawTransport.isEmpty ? 'udp' : rawTransport;
  if (transport != 'udp' && transport != 'dot') {
    warnings.add(
      'dnstt transport "$transport" is not supported; link skipped.',
    );
    return;
  }
  final bool isDot = transport == 'dot';
  final int port = parts.effectivePort(0);
  final String name = _proxyName(
    parts.fragment,
    host,
    port > 0 ? port : (isDot ? 853 : 53),
  );
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'dnstt',
    'tag': name,
    'server': host,
    if (port > 0) 'server_port': port,
    'domain': domain,
    'public_key': publicKey,
  };
  // Duration parameters; each key accepts alias parameters and the first
  // alias present in the query wins.
  const Map<String, List<String>> durationAliases = <String, List<String>>{
    'idle_timeout': <String>['idle', 'idle_timeout'],
    'setup_timeout': <String>['setup', 'setup_timeout'],
  };
  _applyDurationQuery(outbound, query, durationAliases, warnings, 'dnstt');
  if (isDot) {
    final String sni = (query['sni'] ?? '').trim();
    final bool insecure =
        _isTruthy(query['insecure']) || _isTruthy(query['allowInsecure']);
    outbound['tls'] = <String, Object?>{
      'enabled': true,
      if (sni.isNotEmpty) 'server_name': sni,
      if (insecure) 'insecure': true,
    };
  }
  proxies.add(ParsedProxy(name: name, type: 'dnstt', outbound: outbound));
}

/// ssh links (format defined by this app; there is no widely adopted
/// share-link form for ssh):
/// `ssh://[user[:password]@]host[:port]?password=...&private_key=...`
/// `&private_key_path=...&private_key_passphrase=...&host_key=...`
/// `&host_key_algorithm=...&cipher=...&mac=...&kex=...`
/// `&client_version=...` `#label`.
///
/// The userinfo carries `user` and `password` (split at the first `:`); a
/// `password` query parameter is only used when the userinfo has none.
/// `host_key_algorithms`/`host_key_algorithm`, `cipher`, `mac` and
/// `kex_algorithm`/`kex` are comma lists: more than one element becomes a
/// JSON list, a single element stays a plain string. No `tls` object is ever
/// emitted. The engine defaults the port to 22 when `port` is omitted, so the
/// key is only written for an explicit port.
void _parseSsh(String link, List<ParsedProxy> proxies, List<String> warnings) {
  final _Link? parts = _splitLink(link);
  if (parts == null || parts.host.isEmpty) {
    warnings.add('Skipped unparsable ssh link: "${_snippet(link)}".');
    return;
  }
  final Map<String, String> query = parts.query;
  final String host = parts.host;
  final String userInfo = parts.userInfo;
  String user = userInfo;
  String password = '';
  final int colon = userInfo.indexOf(':');
  if (colon >= 0) {
    user = userInfo.substring(0, colon);
    password = userInfo.substring(colon + 1);
  }
  if (password.isEmpty) {
    password = query['password'] ?? '';
  }
  final int port = parts.effectivePort(0);
  final String name = _proxyName(parts.fragment, host, port > 0 ? port : 22);
  final Map<String, Object?> outbound = <String, Object?>{
    'type': 'ssh',
    'tag': name,
    'server': host,
    if (port > 0) 'server_port': port,
    if (user.isNotEmpty) 'user': user,
    if (password.isNotEmpty) 'password': password,
  };
  for (final String key in const <String>[
    'private_key',
    'private_key_path',
    'private_key_passphrase',
    'host_key',
    'client_version',
  ]) {
    final String value = (query[key] ?? '').trim();
    if (value.isNotEmpty) {
      outbound[key] = value;
    }
  }
  const Map<String, List<String>> listAliases = <String, List<String>>{
    'host_key_algorithms': <String>[
      'host_key_algorithm',
      'host_key_algorithms',
    ],
    'cipher': <String>['cipher'],
    'mac': <String>['mac'],
    'kex_algorithm': <String>['kex', 'kex_algorithm'],
  };
  for (final MapEntry<String, List<String>> entry in listAliases.entries) {
    String? raw;
    for (final String alias in entry.value) {
      if (query.containsKey(alias)) {
        raw = query[alias];
        break;
      }
    }
    final List<String> values = _splitList(raw);
    if (values.isEmpty) {
      continue;
    }
    outbound[entry.key] = values.length > 1 ? values : values.single;
  }
  proxies.add(ParsedProxy(name: name, type: 'ssh', outbound: outbound));
}

String _proxyName(String? fragment, String host, int port) {
  final String name = (fragment ?? '').trim();
  if (name.isNotEmpty) {
    return name;
  }
  return '$host:$port';
}

String _normalizeType(String raw) {
  final String type = raw.trim().toLowerCase();
  return _typeAliases[type] ?? type;
}

String _string(Object? value) {
  if (value is String) {
    return value;
  }
  if (value == null) {
    return '';
  }
  return value.toString();
}

int? _toInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return int.tryParse(trimmed);
  }
  return null;
}

bool _tlsFieldTruthy(Object? value) {
  if (value is bool) {
    return value;
  }
  final String text = _string(value).trim().toLowerCase();
  return text == '1' || text == 'true' || text == 'yes' || text == 'tls';
}

bool _isTruthy(String? value) {
  if (value == null) {
    return false;
  }
  final String lower = value.trim().toLowerCase();
  return lower == '1' || lower == 'true' || lower == 'yes';
}

List<String> _splitList(String? value) {
  if (value == null || value.isEmpty) {
    return const <String>[];
  }
  return value
      .split(',')
      .map((String e) => e.trim())
      .where((String e) => e.isNotEmpty)
      .toList();
}

String _snippet(String value) {
  final String oneLine = value.replaceAll('\n', ' ');
  final String trimmed = oneLine.trim();
  return trimmed.length > 48 ? '${trimmed.substring(0, 48)}...' : trimmed;
}
