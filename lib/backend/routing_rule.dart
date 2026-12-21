// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

/// One user routing rule (Exclave-style): a persisted match+action pair
/// prepended to the effective sing-box config's `route.rules` at connect
/// time.
///
/// Both config-write paths apply these rules (see [RoutingRule] usage in
/// `ensureUserRouteRules`, lib/backend/config_merge.dart): the Android VPN
/// path and the desktop write path alike, with the outbound tags resolved
/// against the profile being merged into - and a 'proxy' rule targeting
/// another saved profile (via [profileId]) resolved against the selector
/// tag under which that profile's outbounds were injected at connect time
/// (see injectRouteProfileOutbounds in lib/backend/config_merge.dart).
/// `package_name` matchers are
/// emitted on both platforms but only take effect on Android, where the
/// platform layer attaches the connection owner's package names
/// (LibboxCore.kt findConnectionOwner -> ConnectionOwner
/// setAndroidPackageNames).
///
/// Persistence is JSON via [toJson]/[fromJson] inside the single settings
/// blob (AppSettingsStore in lib/backend/app_settings.dart); emission is the
/// sing-box-shaped map from [toSingboxRule].
class RoutingRule {
  const RoutingRule({
    this.enabled = true,
    this.name = '',
    this.action = defaultAction,
    this.domains = const <String>[],
    this.ipCidrs = const <String>[],
    this.ports = '',
    this.network = '',
    this.protocol = '',
    this.packages = const <String>[],
    this.profileId = '',
    this.warpMode = defaultWarpMode,
  });

  /// Rule actions accepted for [action], in dropdown display order. Unknown
  /// values loaded from storage fall back to [defaultAction].
  static const List<String> actions = <String>['proxy', 'direct', 'block'];

  /// Per-rule WARP policies accepted for [warpMode], in dropdown display
  /// order. Unknown values loaded from storage fall back to
  /// [defaultWarpMode].
  static const List<String> warpModes = <String>['default', 'off', 'on'];

  /// Default per-rule WARP policy: behave exactly as before the per-rule
  /// WARP setting existed (wrap through the WARP exit when the global WARP
  /// setting is enabled and configured).
  static const String defaultWarpMode = 'default';

  /// Default action for a new rule.
  static const String defaultAction = 'proxy';

  /// Networks accepted for [network]; the empty string is "any" (omitted).
  static const Set<String> networks = <String>{'', 'tcp', 'udp'};

  /// Protocols accepted for [protocol]; the empty string is "any"
  /// (omitted). These are exactly the protocols sing-box's rule schema
  /// knows for plain DNS / sniffed traffic.
  static const Set<String> protocols = <String>{
    '',
    'http',
    'tls',
    'quic',
    'dns',
  };

  /// Whether this rule is emitted at connect time. Disabled rules stay
  /// persisted (a picker keeps showing them) but are skipped by the merge.
  final bool enabled;

  /// Free-form display name; never emitted into the sing-box config.
  final String name;

  /// What matching connections do: one of [actions]. 'block' becomes
  /// `action: "reject"`, 'direct'/'proxy' become `outbound: <resolved tag>`;
  /// anything outside [actions] routes through the proxy tag, like
  /// 'proxy'.
  final String action;

  /// Domain matchers with sing-box list-entry semantics: a `full:` prefix
  /// maps the entry to exact `domain`, a `keyword:` prefix to
  /// `domain_keyword`, and a plain entry to `domain_suffix`.
  final List<String> domains;

  /// CIDR matchers, emitted as `ip_cidr` entries verbatim (no validation
  /// beyond emptiness; sing-box's config check is the authority).
  final List<String> ipCidrs;

  /// Free-text port matchers like `80,443,8000-9000` (empty = unset),
  /// parsed into `port` int entries and `port_range` "low-high" entries by
  /// [toSingboxRule] (comma/space separated).
  final String ports;

  /// Network matcher: '' (any) | 'tcp' | 'udp'. Emitted verbatim when set.
  final String network;

  /// Protocol matcher: '' (any) | 'http' | 'tls' | 'quic' | 'dns'. Emitted
  /// verbatim when set.
  final String protocol;

  /// Android package-name matchers, emitted as `package_name` entries
  /// (off Android no connection owner carries package names, so these
  /// matchers simply never match there).
  final List<String> packages;

  /// Proxy profile this rule routes through when [action] is 'proxy': the
  /// id of a saved Profile whose outbounds are injected into the merged
  /// config behind a retagged `ghost-prof-...` selector tag at connect
  /// time (see injectRouteProfileOutbounds in lib/backend/config_merge.dart).
  ///
  /// The empty string means the ACTIVE profile: the rule resolves through
  /// the ordinary proxy tag of the config being written and nothing is
  /// injected. Any other value is resolved at connect time - an id that no
  /// longer points at a saved profile, points at the active profile, or
  /// whose injection was skipped falls back to that proxy tag too. Only
  /// meaningful for the 'proxy' action ('direct'/'block' ignore it).
  final String profileId;

  /// Per-rule WARP policy, one of [warpModes]: 'default' and 'on' wrap
  /// this rule's outbound through the native WARP exit exactly like any
  /// other target (see ensureWarpConfig in lib/backend/config_merge.dart)
  /// when the GLOBAL WARP setting is enabled AND configured, while 'off'
  /// opts this rule out - it keeps pointing at its original outbound so
  /// that connection does NOT get the WARP hop. When the global WARP
  /// setting is off or unconfigured all three values do nothing (nothing
  /// wraps, the config is handed back verbatim). Never emitted into the
  /// sing-box config and irrelevant to [toSingboxRule]; it only shapes the
  /// WARP merge step. 'direct'/'block' rules always store
  /// [defaultWarpMode].
  final String warpMode;

  /// Parses [ports] text into sing-box `port` int values and `port_range`
  /// "low-high" values: entries are comma/space separated; a plain int in
  /// 1..65535 becomes a `port` value, an "a-b" range with both bounds in
  /// 1..65535 becomes a `port_range` value, and anything else (garbage,
  /// out-of-range, broken bounds) is skipped. Values are deduped
  /// preserving order.
  static (List<int>, List<String>) _parsePorts(String ports) {
    final List<int> values = <int>[];
    final List<String> ranges = <String>[];
    bool isValidPort(int port) => port >= 1 && port <= 65535;
    for (final String part in ports.split(RegExp(r'[,\s]+'))) {
      final String entry = part.trim();
      if (entry.isEmpty) {
        continue;
      }
      final int dash = entry.indexOf('-');
      if (dash > 0 && dash < entry.length - 1) {
        final int? lower = int.tryParse(entry.substring(0, dash));
        final int? upper = int.tryParse(entry.substring(dash + 1));
        final String range = lower == null || upper == null
            ? ''
            : '$lower-$upper';
        if (lower != null &&
            upper != null &&
            isValidPort(lower) &&
            isValidPort(upper) &&
            !ranges.contains(range)) {
          ranges.add(range);
        }
        continue;
      }
      final int? port = int.tryParse(entry);
      if (port != null && isValidPort(port) && !values.contains(port)) {
        values.add(port);
      }
    }
    return (values, ranges);
  }

  /// Trims the string entries of [raw], skips blank and non-string
  /// entries, and dedups preserving order.
  static List<String> _cleanStringList(Object? raw) {
    if (raw is! List) {
      return const <String>[];
    }
    final List<String> parsed = <String>[];
    final Set<String> seen = <String>{};
    for (final Object? entry in raw) {
      if (entry is! String) {
        continue;
      }
      final String cleaned = entry.trim();
      if (cleaned.isEmpty || !seen.add(cleaned)) {
        continue;
      }
      parsed.add(cleaned);
    }
    return parsed;
  }

  /// Dedups preserving order (values are already clean).
  static List<String> _dedup(List<String> values) {
    final List<String> parsed = <String>[];
    final Set<String> seen = <String>{};
    for (final String value in values) {
      if (seen.add(value)) {
        parsed.add(value);
      }
    }
    return parsed;
  }

  /// Structural list equality for [==].
  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  /// Emits this rule as a sing-box 1.14 `route.rules` entry: plain rules
  /// (the default route action) carry their matchers plus the resolved
  /// `outbound` tag, block rules carry `action: "reject"` plus their
  /// matchers and NO `outbound` key (`reject` rules route nowhere).
  ///
  /// Only non-empty matcher fields are emitted; when NO matcher field is
  /// set the rule is treated as match-all and emitted with no matcher keys
  /// at all (so it matches every connection the engine evaluates).
  ///
  /// Matcher emission:
  /// - [domains]: `full:` entries -> `domain` (exact), `keyword:` entries
  ///   -> `domain_keyword`, everything else -> `domain_suffix`.
  /// - [ipCidrs] -> `ip_cidr`.
  /// - [ports] -> `port` (ints) and `port_range` ("low-high") via
  ///   [_parsePorts].
  /// - [network] / [protocol] pass through verbatim when non-empty.
  /// - [packages] -> `package_name`.
  ///
  /// [proxyOutbound] / [directOutbound] are the outbound tags resolved
  /// against the profile being merged into (see ensureUserRouteRules in
  /// lib/backend/config_merge.dart); [proxyOutboundsByProfile] maps a
  /// [profileId] to the tag under which that profile's outbounds were
  /// injected (injectRouteProfileOutbounds) - a 'proxy'-routed rule with a
  /// [profileId] targets that mapped tag when present and falls back to
  /// [proxyOutbound] otherwise (unknown/deleted ids, skipped injections).
  Map<String, Object?> toSingboxRule({
    required String proxyOutbound,
    required String directOutbound,
    Map<String, String> proxyOutboundsByProfile = const <String, String>{},
  }) {
    final Map<String, Object?> rule = <String, Object?>{};

    final List<String> exactDomains = <String>[];
    final List<String> keywordDomains = <String>[];
    final List<String> suffixDomains = <String>[];
    for (final String entry in _cleanStringList(domains)) {
      if (entry.startsWith('full:')) {
        final String exact = entry.substring('full:'.length).trim();
        if (exact.isNotEmpty) {
          exactDomains.add(exact);
        }
      } else if (entry.startsWith('keyword:')) {
        final String keyword = entry.substring('keyword:'.length).trim();
        if (keyword.isNotEmpty) {
          keywordDomains.add(keyword);
        }
      } else {
        suffixDomains.add(entry);
      }
    }
    // Prefix-stripped values of different entry kinds can repeat; dedup
    // each emitted domain list again.
    final List<String> exact = _dedup(exactDomains);
    if (exact.isNotEmpty) {
      rule['domain'] = exact;
    }
    final List<String> keywords = _dedup(keywordDomains);
    if (keywords.isNotEmpty) {
      rule['domain_keyword'] = keywords;
    }
    final List<String> suffixes = _dedup(suffixDomains);
    if (suffixes.isNotEmpty) {
      rule['domain_suffix'] = suffixes;
    }

    final List<String> cidrs = _cleanStringList(ipCidrs);
    if (cidrs.isNotEmpty) {
      rule['ip_cidr'] = cidrs;
    }

    final (List<int>, List<String>) ports = _parsePorts(this.ports);
    if (ports.$1.isNotEmpty) {
      rule['port'] = ports.$1;
    }
    if (ports.$2.isNotEmpty) {
      rule['port_range'] = ports.$2;
    }

    if (network.isNotEmpty) {
      rule['network'] = network;
    }
    if (protocol.isNotEmpty) {
      rule['protocol'] = protocol;
    }

    final List<String> packageNames = _cleanStringList(packages);
    if (packageNames.isNotEmpty) {
      rule['package_name'] = packageNames;
    }

    // Anything outside actions routes through the proxy tag, like 'proxy';
    // only 'block' rejects (and then no outbound key at all). A
    // 'proxy'-routed rule with a [profileId] targets the per-profile tag
    // injected for that profile when one was mapped, else the default
    // proxy tag (unknown/unresolved profile ids).
    final String outbound = action == 'direct'
        ? directOutbound
        : (profileId.isNotEmpty
              ? (proxyOutboundsByProfile[profileId] ?? proxyOutbound)
              : proxyOutbound);
    if (rule.isEmpty) {
      // No matcher field is set: match-all rule, no matcher keys at all.
      return action == 'block'
          ? <String, Object?>{'action': 'reject'}
          : <String, Object?>{'outbound': outbound};
    }
    if (action == 'block') {
      rule['action'] = 'reject';
      return rule;
    }
    rule['outbound'] = outbound;
    return rule;
  }

  /// Copies this rule with the given fields replaced; every unspecified
  /// field keeps its current value.
  RoutingRule copyWith({
    bool? enabled,
    String? name,
    String? action,
    List<String>? domains,
    List<String>? ipCidrs,
    String? ports,
    String? network,
    String? protocol,
    List<String>? packages,
    String? profileId,
    String? warpMode,
  }) {
    return RoutingRule(
      enabled: enabled ?? this.enabled,
      name: name ?? this.name,
      action: action ?? this.action,
      domains: domains ?? this.domains,
      ipCidrs: ipCidrs ?? this.ipCidrs,
      ports: ports ?? this.ports,
      network: network ?? this.network,
      protocol: protocol ?? this.protocol,
      packages: packages ?? this.packages,
      profileId: profileId ?? this.profileId,
      warpMode: warpMode ?? this.warpMode,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RoutingRule &&
        other.enabled == enabled &&
        other.name == name &&
        other.action == action &&
        _listEquals(other.domains, domains) &&
        _listEquals(other.ipCidrs, ipCidrs) &&
        other.ports == ports &&
        other.network == network &&
        other.protocol == protocol &&
        _listEquals(other.packages, packages) &&
        other.profileId == profileId &&
        other.warpMode == warpMode;
  }

  @override
  int get hashCode {
    return Object.hash(
      enabled,
      name,
      action,
      ports,
      network,
      protocol,
      profileId,
      warpMode,
      Object.hashAll(domains),
      Object.hashAll(ipCidrs),
      Object.hashAll(packages),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'enabled': enabled,
      'name': name,
      'action': action,
      'domains': <Object?>[...domains],
      'ipCidrs': <Object?>[...ipCidrs],
      'ports': ports,
      'network': network,
      'protocol': protocol,
      'packages': <Object?>[...packages],
      'profileId': profileId,
      'warpMode': warpMode,
    };
  }

  /// Normalizing factory: null-tolerant on the whole entry (a non-map raw
  /// value yields null, which the settings list loader skips) and
  /// per-field on its content - an unknown action becomes 'proxy', a
  /// [network]/[protocol] value outside [networks]/[protocols] becomes '',
  /// a missing `enabled` stays enabled, a missing/non-string/unknown
  /// `warpMode` becomes [defaultWarpMode], string lists are trimmed, blank
  /// and non-string entries dropped, order-preserving deduped
  /// ([_cleanStringList]), and scalar/garbage values fall back to the
  /// [RoutingRule] defaults.
  static RoutingRule? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final Object? action = raw['action'];
    final Object? network = raw['network'];
    final Object? protocol = raw['protocol'];
    final Object? warpMode = raw['warpMode'];
    return RoutingRule(
      enabled: raw['enabled'] is bool ? raw['enabled']! as bool : true,
      name: raw['name'] is String ? raw['name']! as String : '',
      action: action is String && actions.contains(action)
          ? action
          : defaultAction,
      domains: _cleanStringList(raw['domains']),
      ipCidrs: _cleanStringList(raw['ipCidrs']),
      ports: raw['ports'] is String ? raw['ports']! as String : '',
      network: network is String && networks.contains(network) ? network : '',
      protocol: protocol is String && protocols.contains(protocol)
          ? protocol
          : '',
      packages: _cleanStringList(raw['packages']),
      profileId: raw['profileId'] is String ? raw['profileId']! as String : '',
      warpMode: warpMode is String && warpModes.contains(warpMode)
          ? warpMode
          : defaultWarpMode,
    );
  }
}
