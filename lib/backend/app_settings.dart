// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'connection_mode.dart';
import 'routing_rule.dart';

/// One local proxy inbound (mixed, http or socks) the user can enable.
///
/// Each type is an independent entry in [AppSettings.localInbounds] and can
/// run simultaneously on its own listen address/port.
class LocalInbound {
  const LocalInbound({
    this.type = 'mixed',
    this.enabled = true,
    this.listen = defaultListen,
    this.port = 2080,
    this.username = '',
    this.password = '',
  });

  /// Inbound types accepted for [type]. Unknown values loaded from storage
  /// fall back to `mixed`.
  static const Set<String> types = <String>{'mixed', 'http', 'socks'};

  /// Default listen address for local inbounds.
  static const String defaultListen = '127.0.0.1';

  /// Default port for [type]: 2080 (mixed), 2081 (http) or 2082 (socks).
  static int defaultPortFor(String type) {
    switch (type) {
      case 'http':
        return 2081;
      case 'socks':
        return 2082;
      default:
        return 2080;
    }
  }

  /// Whether [port] is a valid TCP/UDP port (1..65535).
  static bool isValidPort(int port) => port >= 1 && port <= 65535;

  final String type;

  /// Whether this inbound is written into configs at connect time.
  final bool enabled;

  /// Address this inbound listens on.
  final String listen;

  /// Port this inbound listens on (1..65535).
  final int port;

  /// Optional inbound auth; an empty username means no `users` block.
  final String username;
  final String password;

  LocalInbound copyWith({
    String? type,
    bool? enabled,
    String? listen,
    int? port,
    String? username,
    String? password,
  }) {
    return LocalInbound(
      type: type ?? this.type,
      enabled: enabled ?? this.enabled,
      listen: listen ?? this.listen,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'type': type,
      'enabled': enabled,
      'listen': listen,
      'port': port,
      'username': username,
      'password': password,
    };
  }

  /// Normalizing factory: unknown types become `mixed`, out-of-range ports
  /// fall back to [defaultPortFor] of the (normalized) type, and a missing
  /// `enabled` flag is treated conservatively as disabled.
  factory LocalInbound.fromJson(Map<String, Object?> json) {
    final String type = types.contains(json['type'])
        ? json['type']! as String
        : 'mixed';
    final Object? rawPort = json['port'];
    final int port = rawPort is int && isValidPort(rawPort)
        ? rawPort
        : defaultPortFor(type);
    return LocalInbound(
      type: type,
      enabled: json['enabled'] is bool ? json['enabled']! as bool : false,
      listen: json['listen'] is String
          ? json['listen']! as String
          : defaultListen,
      port: port,
      username: json['username'] is String ? json['username']! as String : '',
      password: json['password'] is String ? json['password']! as String : '',
    );
  }
}

/// One user-configured DNS server, injected into the effective sing-box
/// config's `dns.servers` list (sing-box 1.12+ typed server schema of
/// sing-box-extended, option/dns.go).
///
/// A remote server whose address is a hostname (not an IP literal) gains
/// `domain_resolver` in the generated section so sing-box 1.12+ can
/// bootstrap it (see buildDnsSection in lib/backend/subscription_parser.dart).
///
/// The supported types are exactly the DNS transports the binary registers
/// for plain address-based resolvers (constant/dns.go, dns/transport/*.go):
/// - `udp`/`tcp`: RemoteDNSServerOptions - `server` + optional
///   `server_port` (transport default 53, dns/transport/udp.go and tcp.go).
/// - `tls`/`quic`: RemoteTLSDNSServerOptions - `server` + optional
///   `server_port` (transport default 853, dns/transport/tls.go and
///   transport/quic/quic.go) with TLS enabled implicitly by the transport.
/// - `local`: LocalDNSServerOptions - takes NO `server` field (it is the
///   OS resolver; sing-box's check rejects a `server` key on it).
class DnsServer {
  const DnsServer({this.type = 'udp', this.server = ''});

  /// DNS server types accepted for [type], in dropdown display order.
  /// Unknown values loaded from storage fall back to `udp`.
  static const List<String> types = <String>[
    'udp',
    'tcp',
    'tls',
    'quic',
    'local',
  ];

  /// sing-box dns server type; see [types].
  final String type;

  /// Server address for the remote types (`udp`, `tcp`, `tls`, `quic`): an
  /// IP or hostname; the transport applies its documented default port
  /// when no `server_port` is emitted (53 for udp/tcp, 853 for tls/quic).
  ///
  /// Only meaningful for `local` in the negative sense: a `local` server
  /// ignores this value (sing-box's LocalDNSServerOptions has no `server`
  /// field) and the section builder omits the key for it. Storage keeps an
  /// empty [server] only for `local`; remote entries without an address
  /// are dropped when loading settings.
  final String server;

  /// Whether [type] is the OS-resolver transport.
  bool get isLocal => type == 'local';

  DnsServer copyWith({String? type, String? server}) {
    return DnsServer(type: type ?? this.type, server: server ?? this.server);
  }

  @override
  bool operator ==(Object other) {
    return other is DnsServer && other.type == type && other.server == server;
  }

  @override
  int get hashCode => Object.hash(type, server);

  Map<String, Object?> toJson() {
    return <String, Object?>{'type': type, 'server': server};
  }

  /// Normalizing factory: unknown types become `udp`; a missing/invalid
  /// `server` becomes ''. A remote entry with an empty [server] stays
  /// rejected by the list loader (see [AppSettings._dnsServersFromJson])
  /// because it would fail sing-box's config check ("invalid server
  /// address: :53").
  factory DnsServer.fromJson(Map<String, Object?> json) {
    final Object? rawType = json['type'];
    final String type = rawType is String && types.contains(rawType)
        ? rawType
        : 'udp';
    return DnsServer(
      type: type,
      server: json['server'] is String ? json['server']! as String : '',
    );
  }
}

/// One persisted WARP exit configuration (Cloudflare via the engine's
/// native `warp` endpoint / `masque` outbound, sing-box-extended): when
/// enabled AND configured, the connect-time config merge
/// ([ensureWarpConfig] in lib/backend/config_merge.dart) re-routes every
/// proxied connection of the effective sing-box config through native WARP
/// so the chain becomes client -> chosen proxy -> WARP -> internet.
///
/// Two transports are supported:
/// - `wireguard`: the native Cloudflare WireGuard WARP transport, emitted
///   as a top-level `endpoints` entry of type `warp` (sing-box 1.11+
///   typed endpoints, like `wireguard`). This engine auto-generates and
///   registers Cloudflare credentials on first run when the profile
///   carries no id/token, caching them by the endpoint tag
///   (`experimental.cache_file.store_warp_config`).
/// - `masque`: the MASQUE (CONNECT-UDP over HTTP/3 or HTTP/2) transport,
///   emitted as a top-level `outbounds` entry of type `masque`, cached by
///   the outbound tag (`store_masque_config`).
///
/// The [mode] and [generation] are folded into the generated wrapper tags
/// (`ghost-warp-g<generation>-<mode>-<index>`) so each transport reads
/// only its own cache entries and every WARP settings revision gets a
/// fresh registration/cache identity.
class WarpSettings {
  const WarpSettings({
    this.enabled = false,
    this.configured = false,
    this.generation = 0,
    this.mode = defaultMode,
    this.masqueHttpMode = defaultMasqueHttpMode,
    this.endpoint = '',
    this.port = 0,
    this.masqueSni = '',
  });

  /// WARP transports accepted for [mode], in dropdown display order.
  /// Unknown values loaded from storage fall back to [defaultMode].
  static const List<String> modes = <String>['wireguard', 'masque'];

  /// Default WARP transport: the native WireGuard WARP endpoint.
  static const String defaultMode = 'wireguard';

  /// MASQUE HTTP modes accepted for [masqueHttpMode], in dropdown display
  /// order. Unknown values loaded from storage fall back to
  /// [defaultMasqueHttpMode].
  static const List<String> masqueHttpModes = <String>['h3', 'h2'];

  /// Default MASQUE HTTP mode: HTTP/3 (QUIC), the standard MASQUE transport;
  /// `h2` is the CONNECT-UDP over HTTP/2 fallback (`use_http2: true`).
  static const String defaultMasqueHttpMode = 'h3';

  /// Whether the WARP exit is applied at connect time. Only a
  /// [configured] state is persisted with [enabled] (the loader forces it
  /// false otherwise).
  final bool enabled;

  /// Whether the WARP exit is set up at all (feature on/off in the UI).
  /// [enabled] without this is never persisted and never applied.
  final bool configured;

  /// Bumped by the Generate/Regenerate WARP config action (not on every
  /// settings change) so the next connect regenerates fresh wrapper tags:
  /// the engine caches generated Cloudflare credentials by tag, and the
  /// generation is part of the tag ([generation] 0 means unset/automatic).
  final int generation;

  /// WARP transport from [modes]: `wireguard` (native `warp` endpoint)
  /// or `masque` (`masque` outbound).
  final String mode;

  /// MASQUE HTTP mode from [masqueHttpModes]: `h3` (default) or `h2`.
  /// Only meaningful when [isMasque].
  final String masqueHttpMode;

  /// Optional WARP endpoint address (host part), emitted as the wrapper's
  /// `address` when non-empty. The empty string uses the engine's default
  /// Cloudflare endpoint.
  final String endpoint;

  /// Optional WARP endpoint port: 0 = engine default (automatic),
  /// otherwise 1..65535.
  final int port;

  /// Optional MASQUE TLS `server_name`: emitted as the wrapper's
  /// `tls.server_name` when non-empty. Only meaningful when [isMasque].
  final String masqueSni;

  /// Whether [mode] is the MASQUE transport.
  bool get isMasque => mode == 'masque';

  /// Whether [masqueHttpMode] is `h2`: true ONLY for `h2` (`h3` maps to
  /// the wrapper's `use_http2: false`).
  bool get useHttp2 => masqueHttpMode == 'h2';

  WarpSettings copyWith({
    bool? enabled,
    bool? configured,
    int? generation,
    String? mode,
    String? masqueHttpMode,
    String? endpoint,
    int? port,
    String? masqueSni,
  }) {
    return WarpSettings(
      enabled: enabled ?? this.enabled,
      configured: configured ?? this.configured,
      generation: generation ?? this.generation,
      mode: mode ?? this.mode,
      masqueHttpMode: masqueHttpMode ?? this.masqueHttpMode,
      endpoint: endpoint ?? this.endpoint,
      port: port ?? this.port,
      masqueSni: masqueSni ?? this.masqueSni,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is WarpSettings &&
        other.enabled == enabled &&
        other.configured == configured &&
        other.generation == generation &&
        other.mode == mode &&
        other.masqueHttpMode == masqueHttpMode &&
        other.endpoint == endpoint &&
        other.port == port &&
        other.masqueSni == masqueSni;
  }

  @override
  int get hashCode {
    return Object.hash(
      enabled,
      configured,
      generation,
      mode,
      masqueHttpMode,
      endpoint,
      port,
      masqueSni,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'enabled': enabled,
      'configured': configured,
      'generation': generation,
      'mode': mode,
      'masqueHttpMode': masqueHttpMode,
      'endpoint': endpoint,
      'port': port,
      'masqueSni': masqueSni,
    };
  }

  /// Normalizing factory from the raw persisted [raw] value (a Map or
  /// anything else): unknown [mode]/[masqueHttpMode] fall back to the
  /// defaults, an out-of-range [port] falls back to 0, strings are
  /// trimmed, and a configured state always carries generation >= 1 - a
  /// missing/non-int/negative/zero generation is lifted to 1 exactly when
  /// `configured` is true (0 otherwise). A loaded [enabled] flag is forced
  /// false when `configured` is false - WARP never applies when the
  /// feature is off, regardless of what was persisted.
  factory WarpSettings.fromJson(Object? raw) {
    if (raw is! Map) {
      return const WarpSettings();
    }
    final bool configured = raw['configured'] is bool
        ? raw['configured']! as bool
        : false;
    final bool loadedEnabled = raw['enabled'] is bool
        ? raw['enabled']! as bool
        : false;
    final Object? rawGeneration = raw['generation'];
    final int generation = rawGeneration is int && rawGeneration > 0
        ? rawGeneration
        : (configured ? 1 : 0);
    final Object? rawMode = raw['mode'];
    final String trimMode = rawMode is String ? rawMode.trim() : '';
    final Object? rawMasqueHttpMode = raw['masqueHttpMode'];
    final String trimMasqueHttpMode = rawMasqueHttpMode is String
        ? rawMasqueHttpMode.trim()
        : '';
    final Object? rawPort = raw['port'];
    final int port = rawPort is int && rawPort >= 1 && rawPort <= 65535
        ? rawPort
        : 0;
    return WarpSettings(
      enabled: configured && loadedEnabled,
      configured: configured,
      generation: generation,
      mode: modes.contains(trimMode) ? trimMode : defaultMode,
      masqueHttpMode: masqueHttpModes.contains(trimMasqueHttpMode)
          ? trimMasqueHttpMode
          : defaultMasqueHttpMode,
      endpoint: raw['endpoint'] is String
          ? (raw['endpoint']! as String).trim()
          : '',
      port: port,
      masqueSni: raw['masqueSni'] is String
          ? (raw['masqueSni']! as String).trim()
          : '',
    );
  }
}

/// Application-level settings persisted via [SharedPreferences].
class AppSettings {
  const AppSettings({
    this.clashApiUrl = defaultClashApiUrl,
    this.clashSecret = '',
    this.delayTestUrl = defaultDelayTestUrl,
    this.logLevel = defaultLogLevel,
    this.enableSystemProxy = false,
    this.connectionMode = defaultConnectionMode,
    this.localInbounds = defaultLocalInbounds,
    this.dnsServers = defaultDnsServers,
    this.dnsStrategy = defaultDnsStrategy,
    this.tunStack = defaultTunStack,
    this.splitTunnelMode = defaultSplitTunnelMode,
    this.splitTunnelPackages = defaultSplitTunnelPackages,
    this.routingRules = defaultRoutingRules,
    this.sniffEnabled = true,
    this.dnsHijack = false,
    this.warp = const WarpSettings(),
    this.checkForUpdates = true,
  });

  static const String defaultClashApiUrl = 'http://127.0.0.1:9090';
  static const String defaultLogLevel = 'info';

  /// URL probed through each outbound by the server-list delay tests. A
  /// tiny 204 response keeps the measurement about latency/connectivity
  /// rather than payload size.
  static const String defaultDelayTestUrl =
      'https://www.gstatic.com/generate_204';

  /// Default connection mode id: tun (see [ConnectionMode.defaultMode]).
  /// Every platform with a TUN implementation - Android and Linux - starts
  /// there; platforms without one ignore the value and connect in proxy
  /// mode (see PlatformCapabilities.effectiveMode).
  static const String defaultConnectionMode = 'tun';

  /// Default DNS servers: the OS resolver first, then a plain udp/53
  /// fallback (Google's 8.8.8.8) that pins `dns.final` so Android gets a
  /// resolver with an actual source (see buildDefaultDnsSection in
  /// lib/backend/subscription_parser.dart).
  static const List<DnsServer> defaultDnsServers = <DnsServer>[
    DnsServer(type: 'local'),
    DnsServer(type: 'udp', server: '8.8.8.8'),
  ];

  /// Default dns domain strategy - a documented DomainStrategy enum value
  /// (sing-box-extended option/types.go) writing `strategy: "ipv4_only"`
  /// into the generated `dns` section so the tun's dual-stack addresses
  /// cannot turn lookups into unusable AAAA-only answers.
  static const String defaultDnsStrategy = 'ipv4_only';

  /// Domain strategies accepted for [dnsStrategy]. The empty string is
  /// representable too: the section builder then omits the `strategy` key
  /// and sing-box applies its default (as-connectable). The settings page
  /// dropdown only offers the four named values.
  static const Set<String> dnsStrategies = <String>{
    '',
    'ipv4_only',
    'ipv6_only',
    'prefer_ipv4',
    'prefer_ipv6',
  };

  /// Default tun TCP/IP stack for the Android VPN - `gvisor`: the userspace
  /// network stack that registers TCP flows from the tun in libbox
  /// (the injected stack `mixed` never led to an `inbound connection` on
  /// the device, only UDP/DNS flows arrived). Written into the injected
  /// tun inbound's `stack` key (sing-box-extended option/tun.go TunInboundOptions,
  /// stack enum system/gvisor/mixed).
  static const String defaultTunStack = 'gvisor';

  /// Tun stacks accepted for [tunStack], in dropdown display order:
  /// - `gvisor`: userspace TCP+UDP (recommended),
  /// - `system`: kernel stack (needs root),
  /// - `mixed`: gvisor TCP + system UDP.
  /// Unknown values loaded from storage fall back to [defaultTunStack].
  static const List<String> tunStacks = <String>['gvisor', 'system', 'mixed'];

  /// Default local inbounds: mixed and http enabled on their default ports,
  /// socks disabled. Everything listens on 127.0.0.1 with no auth.
  static const List<LocalInbound> defaultLocalInbounds = <LocalInbound>[
    LocalInbound(type: 'mixed', enabled: true, listen: '127.0.0.1', port: 2080),
    LocalInbound(type: 'http', enabled: true, listen: '127.0.0.1', port: 2081),
    LocalInbound(
      type: 'socks',
      enabled: false,
      listen: '127.0.0.1',
      port: 2082,
    ),
  ];

  /// Split tunneling modes accepted for [splitTunnelMode], in dropdown
  /// display order:
  /// - `off`: every app except ghost itself uses the tunnel (default),
  /// - `proxy`: only the listed apps go through the tunnel, and the
  ///   tunneling app itself is always excluded from the tunnel (see
  ///   ensureAndroidVpnConfig in lib/backend/config_merge.dart),
  /// - `bypass`: the listed apps AND the tunneling app itself connect
  ///   directly; everything else uses the tunnel.
  static const List<String> splitTunnelModes = <String>[
    'off',
    'proxy',
    'bypass',
  ];

  /// Default split tunneling mode: the feature is off.
  static const String defaultSplitTunnelMode = 'off';

  /// Empty default split tunnel package list.
  static const List<String> defaultSplitTunnelPackages = <String>[];

  /// Empty default user routing rule list.
  static const List<RoutingRule> defaultRoutingRules = <RoutingRule>[];

  final String clashApiUrl;
  final String clashSecret;

  /// URL the per-server ping checks request through each outbound. Empty
  /// means "use [defaultDelayTestUrl]" (see [effectiveDelayTestUrl]).
  final String delayTestUrl;

  /// [delayTestUrl] with empty/whitespace values normalized to
  /// [defaultDelayTestUrl].
  String get effectiveDelayTestUrl {
    final String value = delayTestUrl.trim();
    return value.isEmpty ? defaultDelayTestUrl : value;
  }

  final String logLevel;
  final bool enableSystemProxy;

  /// How traffic is captured, from [ConnectionMode] ids:
  /// - `tun` (default): every connection goes through a virtual tun
  ///   interface - the Android VpnService bridge, or the Linux sing-box
  ///   subprocess (root / CAP_NET_ADMIN required there);
  /// - `proxy`: only the local proxy inbounds run, no virtual interface.
  ///
  /// The value is persisted as chosen; platforms without a TUN path fall
  /// back to proxy mode at connect time (PlatformCapabilities.effectiveMode).
  final String connectionMode;

  /// [connectionMode] as a normalized enum value.
  ConnectionMode get mode => ConnectionMode.fromId(connectionMode);

  /// Local proxy inbounds your apps connect to; every enabled type runs
  /// simultaneously on its own port.
  final List<LocalInbound> localInbounds;

  /// User-configured DNS servers, injected into the effective config's
  /// `dns.servers` when the profile has no `dns` section of its own.
  final List<DnsServer> dnsServers;

  /// dns domain strategy from [dnsStrategies] ('' = sing-box default).
  final String dnsStrategy;

  /// Tun TCP/IP stack from [tunStacks] ('gvisor' default), injected into
  /// the tun inbound in TUN mode on Android and Linux (see
  /// ensureConnectionConfig in lib/backend/config_merge.dart). Proxy mode
  /// has no tun interface, so it ignores the setting.
  final String tunStack;

  /// Split tunneling mode from [splitTunnelModes] ('off' default), applied
  /// to the injected Android VPN tun inbound by ensureConnectionConfig:
  /// mode `proxy` writes `include_package` from [splitTunnelPackages] minus
  /// the tunneling app itself, mode `bypass` writes `exclude_package` with
  /// the app itself forced in, and even 'off' still writes a
  /// `exclude_package` holding just the app itself (the self-exclusion
  /// applies in every mode). Android only; other platforms and proxy mode
  /// ignore it.
  final String splitTunnelMode;

  /// Installed-package names the Android split tunneling applies to. An
  /// empty list (or [splitTunnelMode] == 'off') means the feature is off.
  /// The tunneling app itself is always EXCLUDED from the tunnel in every
  /// mode - see ensureAndroidVpnConfig.
  final List<String> splitTunnelPackages;

  /// User routing rules (Exclave-style), enabled entries prepended to the
  /// effective config's `route.rules` at connect time on BOTH platforms
  /// (see ensureUserRouteRules in lib/backend/config_merge.dart;
  /// `package_name` matchers only take effect on Android).
  final List<RoutingRule> routingRules;

  /// Sniffer on/off: when on, the connect-time config merge prepends a
  /// FIRST `route.rules` entry `{"action": "sniff"}` (see ensureSniffRule
  /// in lib/backend/config_merge.dart) - the sing-box 1.12+ route-rule
  /// action that replaced the legacy inbound `sniff` field removed in
  /// sing-box 1.13. The action is non-terminating, so the rule sits above
  /// the `hijack-dns` rule and every user routing rule without
  /// short-circuiting them.
  final bool sniffEnabled;

  /// DNS hijack on/off: when on, the connect-time config gains a FIRST
  /// `route.rules` entry `{"protocol": "dns", "action": "hijack-dns"}` so
  /// DNS queries sent to ANY server (not just the tunnel's) are
  /// intercepted and answered through the settings-driven DNS module
  /// ([dnsServers]; see ensureDnsHijack in lib/backend/config_merge.dart).
  final bool dnsHijack;

  /// Persisted WARP exit configuration: when `warp.enabled &&
  /// warp.configured`, the connect-time config merge re-routes every
  /// proxied connection through native WARP (client -> chosen proxy ->
  /// WARP -> internet) - see ensureWarpConfig in lib/backend/
  /// config_merge.dart and the per-transport field docs on
  /// [WarpSettings].
  final WarpSettings warp;

  /// Whether the shell checks the public Forgejo releases API for a newer
  /// stable Ghost release on startup (one automatic direct request, with a
  /// single tunnel-proxied retry after a direct failure). Manual checks from
  /// the Settings menu ignore this flag.
  final bool checkForUpdates;

  AppSettings copyWith({
    String? clashApiUrl,
    String? clashSecret,
    String? delayTestUrl,
    String? logLevel,
    bool? enableSystemProxy,
    String? connectionMode,
    List<LocalInbound>? localInbounds,
    List<DnsServer>? dnsServers,
    String? dnsStrategy,
    String? tunStack,
    String? splitTunnelMode,
    List<String>? splitTunnelPackages,
    List<RoutingRule>? routingRules,
    bool? sniffEnabled,
    bool? dnsHijack,
    WarpSettings? warp,
    bool? checkForUpdates,
  }) {
    return AppSettings(
      clashApiUrl: clashApiUrl ?? this.clashApiUrl,
      clashSecret: clashSecret ?? this.clashSecret,
      delayTestUrl: delayTestUrl ?? this.delayTestUrl,
      logLevel: logLevel ?? this.logLevel,
      enableSystemProxy: enableSystemProxy ?? this.enableSystemProxy,
      connectionMode: connectionMode ?? this.connectionMode,
      localInbounds: localInbounds ?? this.localInbounds,
      dnsServers: dnsServers ?? this.dnsServers,
      dnsStrategy: dnsStrategy ?? this.dnsStrategy,
      tunStack: tunStack ?? this.tunStack,
      splitTunnelMode: splitTunnelMode ?? this.splitTunnelMode,
      splitTunnelPackages: splitTunnelPackages ?? this.splitTunnelPackages,
      routingRules: routingRules ?? this.routingRules,
      sniffEnabled: sniffEnabled ?? this.sniffEnabled,
      dnsHijack: dnsHijack ?? this.dnsHijack,
      warp: warp ?? this.warp,
      checkForUpdates: checkForUpdates ?? this.checkForUpdates,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'clashApiUrl': clashApiUrl,
      'clashSecret': clashSecret,
      'delayTestUrl': delayTestUrl,
      'logLevel': logLevel,
      'enableSystemProxy': enableSystemProxy,
      'connectionMode': connectionMode,
      'localInbounds': <Object?>[
        for (final LocalInbound inbound in localInbounds) inbound.toJson(),
      ],
      'dnsServers': <Object?>[
        for (final DnsServer dns in dnsServers) dns.toJson(),
      ],
      'dnsStrategy': dnsStrategy,
      'tunStack': tunStack,
      'splitTunnelMode': splitTunnelMode,
      'splitTunnelPackages': <Object?>[...splitTunnelPackages],
      'routingRules': <Object?>[
        for (final RoutingRule rule in routingRules) rule.toJson(),
      ],
      'sniffEnabled': sniffEnabled,
      'dnsHijack': dnsHijack,
      'warp': warp.toJson(),
      'checkForUpdates': checkForUpdates,
    };
  }

  static AppSettings fromJson(Map<String, Object?> json) {
    return AppSettings(
      clashApiUrl: (json['clashApiUrl'] as String?) ?? defaultClashApiUrl,
      clashSecret: (json['clashSecret'] as String?) ?? '',
      delayTestUrl: json['delayTestUrl'] is String
          ? json['delayTestUrl']! as String
          : defaultDelayTestUrl,
      logLevel: (json['logLevel'] as String?) ?? defaultLogLevel,
      enableSystemProxy: json['enableSystemProxy'] is bool
          ? json['enableSystemProxy']! as bool
          : false,
      // Unknown/missing values normalize to tun (ConnectionMode.fromId):
      // an older settings blob predates the field, and tun is the default.
      connectionMode: ConnectionMode.fromId(json['connectionMode']).id,
      localInbounds: _localInboundsFromJson(json['localInbounds']),
      dnsServers: _dnsServersFromJson(json['dnsServers']),
      dnsStrategy: _dnsStrategyFromJson(json['dnsStrategy']),
      tunStack: _tunStackFromJson(json['tunStack']),
      splitTunnelMode: _splitTunnelModeFromJson(json['splitTunnelMode']),
      splitTunnelPackages: _splitTunnelPackagesFromJson(
        json['splitTunnelPackages'],
      ),
      routingRules: _routingRulesFromJson(json['routingRules']),
      sniffEnabled: json['sniffEnabled'] is bool
          ? json['sniffEnabled']! as bool
          : true,
      dnsHijack: json['dnsHijack'] is bool ? json['dnsHijack']! as bool : false,
      warp: WarpSettings.fromJson(json['warp']),
      // An older payload without the key predates the feature: treat it as
      // enabled, matching the constructor default.
      checkForUpdates: json['checkForUpdates'] is bool
          ? json['checkForUpdates']! as bool
          : true,
    );
  }

  /// Parses [raw] into a normalized inbound list. Anything that is not a
  /// list of objects (including the pre-list scalar keys of older versions,
  /// which are ignored) or that yields no valid entries falls back to
  /// [defaultLocalInbounds]. Types are deduped, keeping the first.
  static List<LocalInbound> _localInboundsFromJson(Object? raw) {
    if (raw is! List) {
      return defaultLocalInbounds;
    }
    final List<LocalInbound> parsed = <LocalInbound>[];
    final Set<String> seenTypes = <String>{};
    for (final Object? entry in raw) {
      if (entry is! Map) {
        continue;
      }
      final LocalInbound inbound = LocalInbound.fromJson(
        Map<String, Object?>.from(entry),
      );
      if (!seenTypes.add(inbound.type)) {
        continue; // Duplicate type: keep the first.
      }
      parsed.add(inbound);
    }
    if (parsed.isEmpty) {
      return defaultLocalInbounds;
    }
    return parsed;
  }

  /// Parses [raw] into a normalized dns server list. Anything that is not
  /// a list of objects (including a scalar from older versions) yields no
  /// entries; entries of unknown type are normalized to `udp` by
  /// [DnsServer.fromJson] and a remote entry carrying no address is
  /// dropped (an empty server is only valid for `local` - it would fail
  /// sing-box's config check). When nothing valid remains, the built-in
  /// defaults are returned: an empty dns server list is invalid for the
  /// GUI, the settings page always keeps at least one row available.
  static List<DnsServer> _dnsServersFromJson(Object? raw) {
    if (raw is! List) {
      return defaultDnsServers;
    }
    final List<DnsServer> parsed = <DnsServer>[];
    for (final Object? entry in raw) {
      if (entry is! Map) {
        continue;
      }
      final DnsServer dns = DnsServer.fromJson(
        Map<String, Object?>.from(entry),
      );
      // A remote transport without an address fails sing-box's check
      // ("initialize DNS server: invalid server address: :53").
      if (!dns.isLocal && dns.server.isEmpty) {
        continue;
      }
      parsed.add(dns);
    }
    if (parsed.isEmpty) {
      return defaultDnsServers;
    }
    return parsed;
  }

  /// Normalizes [raw] into a dns domain strategy from [dnsStrategies];
  /// anything else (including a missing key) falls back to
  /// [defaultDnsStrategy].
  static String _dnsStrategyFromJson(Object? raw) {
    return raw is String && dnsStrategies.contains(raw)
        ? raw
        : defaultDnsStrategy;
  }

  /// Normalizes [raw] into a tun stack from [tunStacks]; anything else
  /// (including a missing key) falls back to [defaultTunStack].
  static String _tunStackFromJson(Object? raw) {
    return raw is String && tunStacks.contains(raw) ? raw : defaultTunStack;
  }

  /// Normalizes [raw] into a split tunneling mode from [splitTunnelModes];
  /// anything else (including a missing key) falls back to
  /// [defaultSplitTunnelMode].
  static String _splitTunnelModeFromJson(Object? raw) {
    return raw is String && splitTunnelModes.contains(raw)
        ? raw
        : defaultSplitTunnelMode;
  }

  /// Parses [raw] into a normalized split tunnel package list: only
  /// `com.example.name`-shaped entries ([_packageNamePattern]) are kept,
  /// trimmed, whitespace-free and deduped preserving order.
  ///
  /// An EMPTY list is a valid persisted value (the split tunnel picker with
  /// nothing picked, or the feature off) and is returned as-is: unlike the
  /// older list settings above there is NO non-empty fallback, only the
  /// (equally empty) [defaultSplitTunnelPackages] for a non-list raw value.
  static List<String> _splitTunnelPackagesFromJson(Object? raw) {
    if (raw is! List) {
      return defaultSplitTunnelPackages;
    }
    final List<String> parsed = <String>[];
    final Set<String> seen = <String>{};
    for (final Object? entry in raw) {
      if (entry is! String) {
        continue;
      }
      final String candidate = entry.trim();
      if (!_packageNamePattern.hasMatch(candidate) || !seen.add(candidate)) {
        continue;
      }
      parsed.add(candidate);
    }
    return parsed;
  }

  /// Shape of a valid Android package name for the split tunnel picker
  /// list: a letter-leading identifier containing at least one dot with
  /// alphanumeric/underscore segments (e.g. `pw.rustyraven.ghost`).
  static final RegExp _packageNamePattern = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$',
  );

  /// Parses [raw] into a normalized routing rule list via
  /// [RoutingRule.fromJson], skipping entries that are not rule-shaped.
  ///
  /// An EMPTY list is a valid persisted value (no rules configured) and is
  /// returned as-is: there is NO non-empty fallback, only the (equally
  /// empty) [defaultRoutingRules] for a non-list raw value.
  static List<RoutingRule> _routingRulesFromJson(Object? raw) {
    if (raw is! List) {
      return defaultRoutingRules;
    }
    return <RoutingRule>[
      for (final Object? entry in raw)
        if (RoutingRule.fromJson(entry) case final RoutingRule rule) rule,
    ];
  }
}

/// Loads and stores [AppSettings] in [SharedPreferences] as a single JSON
/// blob under [storageKey].
class AppSettingsStore {
  AppSettingsStore({required this.preferences});

  static const String storageKey = 'ghost_proxy.settings';

  final SharedPreferences preferences;

  AppSettings load() {
    final raw = preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const AppSettings();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return AppSettings.fromJson(decoded.cast<String, Object?>());
      }
    } on FormatException {
      // Fall through to defaults for corrupt data.
    }
    return const AppSettings();
  }

  Future<void> save(AppSettings settings) async {
    await preferences.setString(storageKey, jsonEncode(settings.toJson()));
  }
}
