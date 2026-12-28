// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

library;

/// Merges the sing-box `experimental` settings required by the GUI into a
/// profile's raw config string.
///
/// Profiles saved by older app versions (or hand-written JSON) may lack
/// `experimental.clash_api`; without it sing-box never opens the external
/// controller on `127.0.0.1:[defaultClashApiPort]` and the GUI's ready-poll
/// times out. This helper injects the missing section at config-write time so
/// every profile works regardless of how it was saved.
///
/// Rules:
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim.
/// - An existing `experimental.clash_api` is respected as-is; custom ports and
///   modes are never overwritten.
/// - Otherwise `clash_api` (and `cache_file` when absent) is merged into the
///   `experimental` section while preserving its other existing keys.
import 'dart:convert';

import 'app_settings.dart';
import 'profile_store.dart';
import 'routing_rule.dart';
import 'server_selection.dart';
import 'subscription_parser.dart';

/// The tunneling app's own Android package id (`applicationId` in
/// android/app/build.gradle.kts), always EXCLUDED from the tunnel by
/// [_ensureSplitTunnel]: written into the injected tun entry's
/// `exclude_package`, or deliberately omitted from `include_package`
/// (an app missing from the include list is Android-disallowed, so the
/// omission excludes it here).
const String appPackageName = 'pw.rustyraven.ghost';

/// Returns [rawConfig] with the GUI-required `experimental.clash_api` section
/// merged in, or unchanged when merging does not apply.
String mergeClashApiIntoConfig(String rawConfig) {
  final Object? decoded;
  try {
    decoded = jsonDecode(rawConfig);
  } on FormatException {
    return rawConfig;
  }
  if (decoded is! Map) {
    return rawConfig;
  }
  final Map<String, Object?> config = Map<String, Object?>.from(decoded);

  final Map<String, Object?> clashApi = <String, Object?>{
    'external_controller': '127.0.0.1:$defaultClashApiPort',
    'default_mode': 'rule',
  };
  const Map<String, Object?> cacheFile = <String, Object?>{'enabled': true};

  final Object? existing = config['experimental'];
  if (existing is Map) {
    final Map<String, Object?> experimental = Map<String, Object?>.from(
      existing,
    );
    // An existing clash_api section is kept exactly as written (custom port).
    if (experimental.containsKey('clash_api')) {
      return rawConfig;
    }
    experimental['clash_api'] = clashApi;
    if (!experimental.containsKey('cache_file')) {
      experimental['cache_file'] = cacheFile;
    }
    final Map<String, Object?> merged = Map<String, Object?>.from(config);
    merged['experimental'] = experimental;
    return const JsonEncoder.withIndent('  ').convert(merged);
  }

  config['experimental'] = <String, Object?>{
    'clash_api': clashApi,
    'cache_file': cacheFile,
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

/// Builds the tun inbound inserted at the START of `inbounds` by
/// [ensureTunInbound] in TUN mode (both [ensureTunInbound] and the
/// production entry points [ensureAndroidVpnConfig] / [ensureConnectionConfig]
/// build their entry from this).
///
/// [stack] is passed through verbatim into the `stack` key - the settings
/// layer (AppSettings.fromJson) already normalizes unknown values to the
/// app default, so no second normalization happens here.
///
/// Option keys follow the sing-box 1.12+ `TunInboundOptions` schema
/// (sing-box-extended option/tun.go): `address` is a Listable list of
/// prefix strings, `mtu` a uint32, `stack` one of system/gvisor/mixed.
/// The default `gvisor` stack is the userspace TCP+UDP stack: with the
/// historical `mixed` stack the device log only ever showed
/// `inbound packet connection` (UDP/DNS) and no TCP stream ever registered.
Map<String, Object?> tunInbound({String stack = 'gvisor'}) {
  return <String, Object?>{
    'type': 'tun',
    'tag': 'tun-in',
    'address': <String>['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
    'mtu': 9000,
    'auto_route': true,
    'strict_route': true,
    'stack': stack,
  };
}

/// The historical constant form of the injected tun inbound, kept exported
/// for existing references: its value is now the gvisor variant, i.e. it
/// equals [tunInbound] called with its default stack
/// (`tunInbound()`, `stack: 'gvisor'`). Stack-parameterized entry shapes
/// come from [tunInbound]; the injection helpers build fresh entries from
/// it instead of copying this one.
final Map<String, Object?> tunInboundEntry = tunInbound();

/// Returns [config] with a tun inbound guaranteed to exist.
///
/// libbox only routes traffic through the platform VPN interface when the
/// service config CONTAINS a tun inbound: without one the box starts with
/// only proxy inbounds and never calls the platform `openTun`, so the VPN
/// interface is never established. Profiles built by
/// `buildSingboxConfig` (and hand-written ones) only carry mixed/http/socks
/// inbounds, so the Android start path injects exactly one tun inbound at
/// the START of the `inbounds` list before the config reaches the VPN
/// bridge.
///
/// Rules:
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim.
/// - An existing entry with `type == 'tun'` is respected as-is; the config
///   is returned unchanged in that case.
/// - Otherwise a fresh [tunInbound](stack: [stack]) entry
///   is inserted at
///   index 0 of `inbounds` (adding the top-level `inbounds` key when it is
///   absent). [stack] defaults to the app default
///   ([AppSettings.defaultTunStack], currently `gvisor`; the tun stacks
///   the settings layer can produce are exactly system/gvisor/mixed). A
///   profile-carried tun inbound is respected as-is.
///
/// Kept exported as the tun-only compatibility helper: the production
/// Android start path calls [ensureAndroidVpnConfig], which applies the
/// exact same tun handling plus a `route.auto_detect_interface: true`
/// guarantee.
String ensureTunInbound(
  String config, {
  String stack = AppSettings.defaultTunStack,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? existingInbounds = root['inbounds'];
  final List<Object?> entries = existingInbounds is List
      ? List<Object?>.from(existingInbounds)
      : <Object?>[];
  final bool hasTun = entries.any(
    (Object? entry) => entry is Map && entry['type'] == 'tun',
  );
  if (hasTun) {
    return config;
  }
  entries.insert(0, tunInbound(stack: stack));
  return _writeConfig(root, entries);
}

/// Returns [config] shaped for the active connection mode on the current
/// platform: the shared tun/proxy shaping used by BOTH connect paths.
///
/// [tun] selects whether a virtual interface is part of the tunnel:
/// - `true`: a tun inbound is guaranteed in `inbounds` (see
///   [ensureTunInbound], stack [tunStack]) and
///   `route.auto_detect_interface` is guaranteed to be on (see
///   [_ensureRouteAutoDetect]); when [android] is also true the injected
///   entry gains the split-tunnel package filters (see [_ensureSplitTunnel],
///   the app itself always excluded).
/// - `false`: no tun inbound is injected and no route flag is forced - the
///   box only runs the local proxy inbounds. Any tun inbound a hand-written
///   profile carried is REMOVED (proxy mode guarantees no virtual interface,
///   and on Android libbox would otherwise request the platform tun without
///   the VPN consent this mode never asks for).
///
/// Independent of [tun], every config gets the xhttp/splithttp padding
/// repair, the user routing rules, the dns-hijack and sniffer rules, and the
/// settings-driven `dns` section (see the individual helpers).
///
/// [android] must be true only for the VpnService path, where
/// `package_name` split-tunnel filters are meaningful; desktop/Linux callers
/// pass false even in tun mode (no package manager). It also selects the
/// routing-rule `android` flag forwarded to [ensureUserRouteRules].
String ensureConnectionConfig(
  String config, {
  required List<DnsServer> dnsServers,
  required String dnsStrategy,
  bool tun = true,
  bool android = false,
  String tunStack = AppSettings.defaultTunStack,
  String splitTunnelMode = AppSettings.defaultSplitTunnelMode,
  List<String> splitTunnelPackages = const <String>[],
  List<RoutingRule> routingRules = const <RoutingRule>[],
  Map<String, String> routeProfileTags = const <String, String>{},
  bool sniff = false,
  bool dnsHijack = false,
  String qwdttDeviceID = '',
}) {
  // The padding repair runs FIRST so even a broken transport inside an
  // otherwise-unparseable-later config gets fixed before any other step
  // rewrites it (see ensureXhttpPadding).
  final String withPadding = ensureXhttpPadding(config);
  String shaped = withPadding;
  if (tun) {
    final String withTun = ensureTunInbound(withPadding, stack: tunStack);
    // ensureTunInbound returns its input object VERBATIM (same instance)
    // when the profile already carried its own tun inbound; the package
    // filters may only be written when it actually injected the fresh entry.
    // Compare against withPadding (not the outer config): a padding repair
    // already proves the object was rebuilt, and comparing with the outer
    // config would then wrongly rewrite a profile-carried tun.
    shaped = android
        ? _ensureSplitTunnel(
            withTun,
            mode: splitTunnelMode,
            packages: splitTunnelPackages,
            tunInjected: !identical(withTun, withPadding),
          )
        : withTun;
    shaped = _ensureRouteAutoDetect(shaped);
  } else {
    // Proxy mode guarantees no virtual interface: a profile-carried tun
    // entry would otherwise still open one (and on Android would request
    // the platform tun without the VPN consent proxy mode skips).
    shaped = _removeTunInbounds(withPadding);
  }
  final String withRules = ensureUserRouteRules(
    shaped,
    routingRules,
    android: android,
    profileOutboundTags: routeProfileTags,
  );
  final String withHijack = ensureDnsHijack(withRules, dnsHijack: dnsHijack);
  final String withSniff = ensureSniffRule(withHijack, sniff: sniff);
  return ensureQwdttDeviceID(
    ensureDnsSection(
      withSniff,
      dnsServers: dnsServers,
      dnsStrategy: dnsStrategy,
    ),
    qwdttDeviceID,
  );
}

/// Returns [config] shaped for the Android VPN start path: an
/// xhttp/splithttp padding repair (see [ensureXhttpPadding]), a tun inbound
/// guaranteed in `inbounds` (see [ensureTunInbound]),
/// `route.auto_detect_interface` guaranteed to be on, and a `dns` section
/// built from [dnsServers]/[dnsStrategy] injected when the config has none
/// and REPLACING the profile's own `dns` section otherwise (see
/// [ensureDnsSection]: the user's DNS settings always win).
///
/// This is [ensureConnectionConfig] with `tun: true, android: true` kept as
/// the Android-shaped compatibility entry point.
///
/// The route flag is required for the tun to actually receive only the
/// traffic it should: sing-box wires the platform socket-protect callback
/// (`networkManager.ProtectFunc()`, sing-box common/dialer/default.go) only
/// when `route.auto_detect_interface` is enabled. Without the flag, the VPN
/// service starts, but outbound dials route through the default table and
/// loop back into the tun; upstream sing-box-for-android therefore sets the
/// flag on every VPN profile.
///
/// The dns part is required because with no `dns` section sing-box creates
/// an implicit `local` fallback resolver (box.go
/// dnsTransportManager.Initialize); on Android that pure-Go transport has no
/// OS resolver source (/etc/resolv.conf is absent) and the platform
/// `LocalDNSTransport` hook intentionally returns null, so every lookup -
/// including the proxy servers' own hostnames - would fail. The injected
/// section ([buildDnsSection]) is built from the user's dns server
/// settings, so the default first NON-LOCAL server pins `final` instead of
/// the `local` transport; `local` stays in the list as an unused fallback
/// for desktop parity.
///
/// Rules:
/// - The padding part: [ensureXhttpPadding] runs FIRST, repairing
///   `x_padding_bytes` on every xhttp/splithttp transport (see its doc
///   comment for why: profiles imported before the generator wrote the
///   transport default fail sing-box's config parse otherwise, and a
///   profile can still carry the snapshot imported before subscription
///   refresh existed).
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim through every part.
/// - The tun part behaves exactly like [ensureTunInbound]: a fresh
///   [tunInbound](stack: [tunStack]) entry is injected at
///   the START of
///   `inbounds` unless a `type == 'tun'` entry already exists (a custom tun
///   entry is preserved as-is - user-provided tun inbounds, including their
///   own `stack`, are never rewritten). [tunStack] is passed through
///   verbatim: the settings layer already normalizes unknown values, so no
///   second fallback is applied here. It defaults to
///   [AppSettings.defaultTunStack] so an omitted argument behaves exactly
///   like the app default settings (`gvisor`).
/// - The split-tunnel part (Android per-app tunneling): the injected tun
///   entry ALWAYS gains a self-exclusion filter - the tunneling app
///   ([appPackageName]) itself never uses the tunnel, in every mode. The
///   user's [splitTunnelMode]/[splitTunnelPackages] only shape the rest of
///   the filter: mode `proxy` writes `include_package` = the picked apps
///   sans self (or `exclude_package` = self alone when nothing else is
///   picked), mode `bypass` writes `exclude_package` = the picked apps plus
///   self, and 'off' or an unknown mode writes `exclude_package` = self
///   alone. When the profile carried its own tun inbound (`identical` input
///   pass-through of [ensureTunInbound]), the config round-trips unchanged
///   through this step - profile-carried tun inbounds are never rewritten.
///   Split tunneling therefore only applies to the app's own injected
///   tunnel entry, never to hand-written tun setups.
/// - The route part: when `route` exists as an object,
///   `auto_detect_interface` is written as `true` ONLY when the key is
///   missing - an explicit value (including `false`) is respected - and
///   every other route key is preserved. When `route` is missing, it is
///   created as `{"auto_detect_interface": true}`. A `route` value that is
///   not a JSON object is left untouched (user data is never overwritten).
/// - The user routing rules part: every enabled [routingRules] entry is
///   emitted ([RoutingRule.toSingboxRule]) and PREPENDED to `route.rules`
///   with outbound tags resolved against this config (see
///   [ensureUserRouteRules]; `package_name` matchers only take effect on
///   Android). With no enabled rules the config round-trips unchanged
///   through this step.
/// - The dns-hijack part: when [dnsHijack] is on, [ensureDnsHijack]
///   prepends a FIRST `route.rules` entry `{"protocol": "dns", "action":
///   "hijack-dns"}` AFTER the user-rules step - i.e. it ends up ABOVE the
///   user's routing rules, beating every other rule; when off (the
///   default), the config is passed to the sniff step unchanged.
/// - The sniff part: when [sniff] is on, [ensureSniffRule] prepends a
///   FIRST `route.rules` entry `{"action": "sniff"}` AFTER the dns-hijack
///   step - it lands at index 0, above the hijack rule: `sniff` action
///   rules are NON-terminating, so the hijack below and every routing
///   rule still run (this route-rule action is the sing-box 1.12+
///   replacement for the legacy inbound `sniff` field that was removed in
///   sing-box 1.13); when off, the config is passed to the dns step
///   unchanged.
/// - The dns part: the settings-driven section
///   ([buildDnsSection]([dnsServers], [dnsStrategy])) is ALWAYS written and
///   REPLACES any profile-carried `dns` section in full (servers, rules and
///   strategy alike - see [ensureDnsSection]). No `dns` rules are ever
///   added - the fixed `final` server handles every lookup.
/// - With all settings at their defaults (split tunneling off, no routing
///   rules) and an already-parsed config satisfying the tun/route
///   conditions, the only rewrite left is the dns replacement; the JSON is
///   always re-encoded with `JsonEncoder.withIndent('  ')` (the dns step
///   writes unconditionally) and everything not affected by the rules above
///   survives unchanged.
String ensureAndroidVpnConfig(
  String config, {
  required List<DnsServer> dnsServers,
  required String dnsStrategy,
  String tunStack = AppSettings.defaultTunStack,
  String splitTunnelMode = AppSettings.defaultSplitTunnelMode,
  List<String> splitTunnelPackages = const <String>[],
  List<RoutingRule> routingRules = const <RoutingRule>[],
  Map<String, String> routeProfileTags = const <String, String>{},
  bool sniff = false,
  bool dnsHijack = false,
  String qwdttDeviceID = '',
}) {
  return ensureConnectionConfig(
    config,
    dnsServers: dnsServers,
    dnsStrategy: dnsStrategy,
    tun: true,
    android: true,
    tunStack: tunStack,
    splitTunnelMode: splitTunnelMode,
    splitTunnelPackages: splitTunnelPackages,
    routingRules: routingRules,
    routeProfileTags: routeProfileTags,
    sniff: sniff,
    dnsHijack: dnsHijack,
    qwdttDeviceID: qwdttDeviceID,
  );
}

/// Returns [config] with every `type == 'tun'` inbound removed, or verbatim
/// when there is none (or the shape cannot be edited safely).
///
/// Used by [ensureConnectionConfig] in proxy mode: the mode promises no
/// virtual interface, so a profile-carried tun entry must not survive into
/// the effective config (on Android libbox would request `openTun` without
/// the VPN consent this mode skips). Every other inbound entry - including
/// the local proxy inbounds - is preserved in order.
///
/// Rules:
/// - Input that does not parse as a JSON object, or whose `inbounds` value
///   is not a list: returned verbatim (user data is never overwritten).
/// - With no tun entry nothing changes (the input instance is returned).
String _removeTunInbounds(String config) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);
  final Object? existingInbounds = root['inbounds'];
  if (existingInbounds is! List) {
    return config;
  }
  final List<Object?> entries = <Object?>[
    for (final Object? entry in existingInbounds)
      if (entry is! Map || entry['type'] != 'tun') entry,
  ];
  if (entries.length == existingInbounds.length) {
    return config;
  }
  return _writeConfig(root, entries);
}

/// Returns [config] with the Android split-tunnel package filters written
/// into the tun entry injected by [ensureTunInbound] - mode 'proxy' ->
/// `include_package` of the picked apps, mode 'bypass' -> `exclude_package`
/// of the picked apps, any other mode -> no user filter - plus a
/// self-exclusion for [appPackageName] in EVERY case, or unchanged.
///
/// The app's own package is always kept OUTSIDE the tunnel, in every mode.
/// That is safe here because the default tun stack is gvisor: the userspace
/// netstack terminates TCP in-process, so the tunneling app owns no kernel
/// listener that could get routed out of tun0 once this uid is disallowed
/// (unlike the historical system/mixed stacks, whose kernel listener is
/// bound to the tun interface and owned by the tunneling app's uid - there
/// self had to stay included, which is exactly what changed).
///
/// Rules:
/// - Called AFTER [ensureTunInbound], so the injected entry (exactly one,
///   at index 0) is re-found by its `type == 'tun'` shape. It is only
///   mutated when [tunInjected] is true (see the [identical] check in
///   [ensureAndroidVpnConfig]): when the profile carried its own tun
///   inbound, [ensureTunInbound] handed the config back verbatim and this
///   step hands it back verbatim too (user tun setups are never rewritten).
/// - Exactly ONE of `include_package`/`exclude_package` is ever written -
///   never both: the Android VpnService.Builder throws IllegalStateException
///   when allowed and disallowed applications are mixed on one builder.
/// - Mode `proxy` (only these apps go through the tunnel): the app's own
///   package is removed from [packages] first; when other apps remain,
///   `include_package` = those, deduped (self is excluded by omission - an
///   app missing from the include list is Android-disallowed); when
///   nothing else remains, an include list would be EMPTY, which would
///   mean no per-app filter at all and wrongly let self through, so
///   `exclude_package` = the one-entry list holding [appPackageName] is
///   written instead.
/// - Mode `bypass` (everything but these apps goes through the tunnel):
///   `exclude_package` = [packages] with [appPackageName] forced in (and
///   deduped preserving first-occurrence order): the tunneling app's own
///   traffic always bypasses the tunnel too.
/// - Any other [mode] value ('off' or unknown): `exclude_package` = the
///   one-entry list holding [appPackageName] - the self-exclusion applies
///   even with the feature off, and an empty [packages] list in `proxy`
///   mode behaves the same way.
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim (a verbatim pass-through from
///   [ensureTunInbound], whose input was verbatim too).
String _ensureSplitTunnel(
  String config, {
  required String mode,
  required List<String> packages,
  required bool tunInjected,
}) {
  if (!tunInjected) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? existingInbounds = root['inbounds'];
  if (existingInbounds is! List) {
    return config;
  }
  final List<Object?> entries = List<Object?>.from(existingInbounds);
  final int tunIndex = entries.indexWhere(
    (Object? entry) => entry is Map && entry['type'] == 'tun',
  );
  // Defensive: ensureTunInbound guarantees exactly one when [tunInjected].
  if (tunIndex < 0) {
    return config;
  }
  final Map<String, Object?> entry = Map<String, Object?>.from(
    entries[tunIndex]! as Map,
  );

  // Trim and skip blanks; the settings layer already validates/deduped the
  // package list, this repeat is for direct callers of the merge helpers.
  final List<String> cleaned = <String>[
    for (final String pkg in packages)
      if (pkg.trim().isNotEmpty) pkg.trim(),
  ];
  // The tunneling app itself must ALWAYS stay outside the tunnel - in every
  // mode, regardless of what the user picked (see the doc comment above).
  final Set<String> seen = <String>{};
  if (mode == 'proxy') {
    cleaned.removeWhere((String pkg) => pkg == appPackageName);
    // An empty include list would mean no per-app filter at all (which
    // would let self back into the tunnel), so with nothing else picked
    // the self-exclusion is written as an exclude list instead.
    if (cleaned.isNotEmpty) {
      entry['include_package'] = <Object?>[
        for (final String pkg in cleaned)
          if (seen.add(pkg)) pkg,
      ];
    } else {
      entry['exclude_package'] = <Object?>[appPackageName];
    }
  } else if (mode == 'bypass') {
    // Everything but the picked apps uses the tunnel, and the tunneling
    // app itself always bypasses it too.
    cleaned.add(appPackageName);
    entry['exclude_package'] = <Object?>[
      for (final String pkg in cleaned)
        if (seen.add(pkg)) pkg,
    ];
  } else {
    // 'off' (the default) and any unknown mode: no user filter, but the
    // self-exclusion still applies.
    entry['exclude_package'] = <Object?>[appPackageName];
  }
  entries[tunIndex] = entry;
  return _writeConfig(root, entries);
}

/// Returns [config] with every enabled [rules] entry emitted
/// ([RoutingRule.toSingboxRule]) and PREPENDED to `route.rules`.
///
/// Exported because BOTH config-write paths need it: the Android path uses
/// it via [ensureAndroidVpnConfig] and the desktop write path
/// (ConnectionController._writeActiveConfig) calls it directly - user
/// routing rules are applied on both platforms. The [android] flag is a
/// forward-compatibility parameter only: v1 ignores its value and applies
/// the same rule handling everywhere (`package_name` matchers are emitted
/// on both platforms and simply never match off Android).
///
/// Rules:
/// - Disabled [rules] entries are skipped; with no enabled entries (and
///   therefore with an empty or all-disabled list) the config is returned
///   verbatim.
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim.
/// - Outbound resolution against the decoded config: a `proxy`-routed rule
///   targets the `outbounds` entry tagged `proxy` when one exists, else
///   `route.final` when THAT is a string, else 'proxy'; when `route.final`
///   names a limiter wrapper (`bandwidth-limiter`/`connection-limiter`/
///   `traffic-limiter`/`rate-limiter`) that wrapper is the target instead, so
///   rule-routed traffic passes through the limiter like the default route;
///   a `direct`-routed
///   rule targets the `direct`-tagged entry when one exists, else a fresh
///   `{"type": "direct", "tag": "ghost-direct"}` entry is APPENDED to
///   `outbounds` and used (so direct rules never dangle). `route.final` is
///   never invented here. A `proxy`-routed rule that names another profile
///   (RoutingRule.profileId) targets the tag mapped for that profile id in
///   [profileOutboundTags] (injectRouteProfileOutbounds) when one exists,
///   else the same `proxy`-routed tag.
/// - Emitted maps are prepended to `route.rules`: the key is created
///   (together with `route` itself) when missing, an existing list is
///   preserved verbatim behind the injected rules, and every other `route`
///   key is preserved exactly.
/// - A `route` value that is not a JSON object, or a `route.rules` value
///   that is not a JSON list, is user data: left untouched, the config is
///   returned verbatim (user data is never overwritten). A non-list
///   `outbounds` value is treated the same
///   way (a fresh direct outbound could not be appended to it). These
///   configs would fail sing-box's check regardless; they are simply not
///   made worse here.
String ensureUserRouteRules(
  String config,
  List<RoutingRule> rules, {
  bool android = true,
  Map<String, String> profileOutboundTags = const <String, String>{},
}) {
  final List<RoutingRule> enabled = <RoutingRule>[
    for (final RoutingRule rule in rules)
      if (rule.enabled) rule,
  ];
  if (enabled.isEmpty) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? rawRoute = root['route'];
  if (rawRoute != null && rawRoute is! Map) {
    return config; // Non-object route: user data, never overwritten.
  }
  final Object? rawOutbounds = root['outbounds'];
  if (rawOutbounds != null && rawOutbounds is! List) {
    return config; // A fresh direct outbound could not be appended safely.
  }
  final List<Object?> outbounds = rawOutbounds is List
      ? List<Object?>.from(rawOutbounds)
      : <Object?>[];
  bool hasOutboundTag(String tag) =>
      outbounds.any((Object? entry) => entry is Map && entry['tag'] == tag);

  final String proxyTag = _routeProxyTag(outbounds, rawRoute);
  final String directTag;
  if (hasOutboundTag('direct')) {
    directTag = 'direct';
  } else {
    directTag = 'ghost-direct';
    outbounds.add(<String, Object?>{'type': 'direct', 'tag': 'ghost-direct'});
    root['outbounds'] = outbounds;
  }

  final List<Object?> emitted = <Object?>[
    for (final RoutingRule rule in enabled)
      rule.toSingboxRule(
        proxyOutbound: proxyTag,
        directOutbound: directTag,
        proxyOutboundsByProfile: profileOutboundTags,
      ),
  ];

  final Map<String, Object?> route = rawRoute is Map
      ? Map<String, Object?>.from(rawRoute)
      : <String, Object?>{};
  final Object? rawRules = route['rules'];
  if (rawRules != null && rawRules is! List) {
    return config; // Non-list rules: user data, never overwritten.
  }
  route['rules'] = <Object?>[
    ...emitted,
    ...(rawRules is List ? rawRules : const <Object?>[]),
  ];
  root['route'] = route;
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// The outbound tag a `proxy`-routed user rule targets in [outbounds]:
/// the limiter wrapper that `route.final` names (so rule-routed traffic
/// stays beneath the limiter), else the `proxy` selector, else the string
/// `route.final` itself, else 'proxy'.
String _routeProxyTag(List<Object?> outbounds, Object? rawRoute) {
  final Object? rawFinal = rawRoute is Map ? rawRoute['final'] : null;
  if (rawFinal is String) {
    for (final Object? entry in outbounds) {
      if (entry is Map &&
          entry['tag'] == rawFinal &&
          entry['type'] is String &&
          _limiterTypes.contains(entry['type'])) {
        return rawFinal;
      }
    }
  }
  bool hasTag(String tag) =>
      outbounds.any((Object? entry) => entry is Map && entry['tag'] == tag);
  if (hasTag('proxy')) {
    return 'proxy';
  }
  return rawFinal is String ? rawFinal : 'proxy';
}

/// Returns [config] with a FIRST `route.rules` entry
/// `{"protocol": "dns", "action": "hijack-dns"}` guaranteed when
/// [dnsHijack] is on, or [config] verbatim when off. Placed at index 0
/// so it wins over every other rule (including the user's routing rules
/// prepended by [ensureUserRouteRules]): the hijack is unconditional -
/// DNS queries to ANY destination are answered by the DNS module using
/// the settings-driven servers ([ensureDnsSection]).
///
/// Rules:
/// - [dnsHijack] false, non-JSON, or non-object input: verbatim.
/// - An identical `{protocol: dns, action: hijack-dns}` rule already
///   present anywhere in `route.rules`: verbatim (idempotent).
/// - Non-object `route` or non-list `route.rules`: user data, verbatim.
/// - Missing `route`/`route.rules`: created.
String ensureDnsHijack(String config, {required bool dnsHijack}) {
  if (!dnsHijack) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? rawRoute = root['route'];
  if (rawRoute != null && rawRoute is! Map) {
    return config; // Non-object route: user data, never overwritten.
  }
  final Map<String, Object?> route = rawRoute is Map
      ? Map<String, Object?>.from(rawRoute)
      : <String, Object?>{};
  final Object? rawRules = route['rules'];
  if (rawRules != null && rawRules is! List) {
    return config; // Non-list rules: user data, never overwritten.
  }
  final List<Object?> rules = rawRules is List
      ? List<Object?>.from(rawRules)
      : <Object?>[];
  final bool hasHijack = rules.any(
    (Object? rule) =>
        rule is Map &&
        rule['protocol'] == 'dns' &&
        rule['action'] == 'hijack-dns',
  );
  if (hasHijack) {
    return config;
  }
  route['rules'] = <Object?>[
    <String, Object?>{'protocol': 'dns', 'action': 'hijack-dns'},
    ...rules,
  ];
  root['route'] = route;
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Returns [config] with a FIRST `route.rules` entry `{"action": "sniff"}`
/// guaranteed when [sniff] is on, or [config] verbatim when off (sniff as
/// a route rule action is the sing-box 1.12+ replacement for the removed
/// legacy inbound `sniff` field: that field was deprecated in sing-box
/// 1.11.0 and REMOVED in 1.13.0, where even an inbound `sniff: false`
/// fails decode-config - the rule action keeps the feature working on
/// every supported version). Placed at index 0, above the `hijack-dns`
/// rule injected by [ensureDnsHijack]: `sniff` action rules are
/// NON-terminating, so the hijack below and every routing rule still run.
///
/// Rules:
/// - [sniff] false, non-JSON, or non-object input: verbatim.
/// - An `{action: sniff}` rule already present anywhere in `route.rules`:
///   verbatim (idempotent).
/// - Non-object `route` or non-list `route.rules`: user data, verbatim.
/// - Missing `route`/`route.rules`: created.
/// - Changed output is re-encoded with `JsonEncoder.withIndent('  ')`.
String ensureSniffRule(String config, {required bool sniff}) {
  if (!sniff) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? rawRoute = root['route'];
  if (rawRoute != null && rawRoute is! Map) {
    return config; // Non-object route: user data, never overwritten.
  }
  final Map<String, Object?> route = rawRoute is Map
      ? Map<String, Object?>.from(rawRoute)
      : <String, Object?>{};
  final Object? rawRules = route['rules'];
  if (rawRules != null && rawRules is! List) {
    return config; // Non-list rules: user data, never overwritten.
  }
  final List<Object?> rules = rawRules is List
      ? List<Object?>.from(rawRules)
      : <Object?>[];
  // The "sniff" ACTION literal below is double-quoted on purpose: the
  // single-quoted spelling of the same word (the legacy inbound FIELD key,
  // removed in sing-box 1.13) then never appears anywhere in this file,
  // so a grep for it finds ZERO matches - a cheap standing guard that the
  // field is never emitted again.
  final bool hasSniff = rules.any(
    (Object? rule) => rule is Map && rule['action'] == "sniff",
  );
  if (hasSniff) {
    return config;
  }
  route['rules'] = <Object?>[
    <String, Object?>{'action': "sniff"},
    ...rules,
  ];
  root['route'] = route;
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Returns [config] with a stable qWDTT `device_id` written into every
/// `type: "qwdtt"` outbound/endpoint that does not already carry one.
///
/// qWDTT servers bind a connection password to the first device id they see,
/// so a random per-process id (sing-box's fallback when `device_id` is
/// absent) makes every app restart or probe look like a second device. The
/// caller passes the app's install-wide identity so the server keeps seeing
/// the same device. An explicit non-blank `device_id` in the profile is
/// never overwritten. Input that does not parse as a JSON object (or a
/// blank [deviceID]) is returned verbatim.
String ensureQwdttDeviceID(String config, String deviceID) {
  final String id = deviceID.trim();
  if (id.isEmpty) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);
  bool changed = false;
  for (final String key in <String>['outbounds', 'endpoints']) {
    final Object? value = root[key];
    if (value is! List) {
      continue;
    }
    final List<Object?> entries = List<Object?>.from(value);
    for (int index = 0; index < entries.length; index++) {
      final Object? entry = entries[index];
      if (entry is! Map || entry['type'] != 'qwdtt') {
        continue;
      }
      final Object? existing = entry['device_id'];
      if (existing is String && existing.trim().isNotEmpty) {
        continue;
      }
      final Map<String, Object?> updated = Map<String, Object?>.from(entry);
      updated['device_id'] = id;
      entries[index] = updated;
      changed = true;
    }
    if (changed) {
      root[key] = entries;
    }
  }
  if (!changed) {
    return config;
  }
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Repairs `x_padding_bytes` on every outbound's V2Ray transport of type
/// `xhttp`/`splithttp` whose value is missing or zero, writing the String
/// `'100-1000'` (a deterministic range default) in place; the config is
/// returned verbatim when nothing needs repairing.
///
/// Why connect time: the sing-box-extended fork rejects a zero/absent
/// `x_padding_bytes` on the xhttp/splithttp transports at config parse time
/// ("x_padding_bytes cannot be disabled", option/v2ray_transport.go).
/// Profiles can still carry the rawConfig snapshot imported before
/// subscription refresh existed or before the generator wrote the transport
/// default - such configs still hold broken transports that no later
/// profile read can fix; the repair therefore has to happen on the config
/// string right before it is written for the engine. This repair is
/// the deliberate exception to the never-verbatim-mutate rule, and it is
/// scoped as narrowly as possible: existing NON-zero values are kept
/// verbatim, and non-xhttp transports are never touched.
///
/// Rules:
/// - Input that does not parse as a JSON object (or fails to parse at all),
///   a missing `outbounds` key, or an `outbounds` value that is not a list:
///   returned verbatim.
/// - A `x_padding_bytes` value is INVALID (and replaced with `'100-1000'`)
///   exactly when it is: null/absent, a String that is empty or all
///   whitespace, a String of exactly `'0'` or `'0-0'`, a num <= 0, an empty
///   Map, or a Map whose `'from'` and `'to'` are both absent or <= 0.
///   Anything else - a positive num, a range String like `'100-1000'`, a
///   `{"from": ..., "to": ...}` map with at least one positive bound, or
///   any other shape - is kept verbatim (user data is never rewritten).
/// - Only entries that are Maps with a `transport` Map whose `type` is
///   exactly 'xhttp' or 'splithttp' are considered; every other outbound
///   passes through untouched. The entry and its transport are shallow-
///   copied before the rewrite so the decoded structures are never
///   mutated in place.
/// - The JSON is re-encoded with `JsonEncoder.withIndent('  ')` ONLY when
///   at least one repair happened; a no-op call is byte-identical input.
String ensureXhttpPadding(String config) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? rawOutbounds = root['outbounds'];
  if (rawOutbounds is! List) {
    // Missing or non-list `outbounds` (null is not a List either): user
    // data, never overwritten - and nothing to repair without a list.
    return config;
  }
  final List<Object?> outbounds = List<Object?>.from(rawOutbounds);
  bool repaired = false;
  for (int i = 0; i < outbounds.length; i++) {
    final Object? entry = outbounds[i];
    if (entry is! Map) {
      continue;
    }
    final Object? transport = entry['transport'];
    if (transport is! Map) {
      continue;
    }
    final Object? type = transport['type'];
    if (type != 'xhttp' && type != 'splithttp') {
      continue;
    }
    if (!_isInvalidXhttpPadding(transport['x_padding_bytes'])) {
      continue;
    }
    final Map<String, Object?> updatedTransport = Map<String, Object?>.from(
      transport,
    )..['x_padding_bytes'] = '100-1000';
    outbounds[i] = Map<String, Object?>.from(entry)
      ..['transport'] = updatedTransport;
    repaired = true;
  }
  if (!repaired) {
    return config;
  }
  root['outbounds'] = outbounds;
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Whether [value] is a `x_padding_bytes` value sing-box-extended refuses
/// at config parse time (see [ensureXhttpPadding] for the exact rule set).
bool _isInvalidXhttpPadding(Object? value) {
  if (value == null) {
    return true;
  }
  if (value is String) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return true; // Empty/whitespace String.
    }
    return value == '0' || value == '0-0'; // The all-zero spellings.
  }
  if (value is num) {
    return value <= 0;
  }
  if (value is Map) {
    if (value.isEmpty) {
      return true;
    }
    return !_hasPositivePaddingBound(value['from']) &&
        !_hasPositivePaddingBound(value['to']);
  }
  return false;
}

/// Whether a `from`/`to` bound inside a `x_padding_bytes` map counts as a
/// positive value: present and a num > 0. Non-num non-null parts (a bare
/// String bound, a nested list, ...) are treated as positive - the builder
/// keeps any shape it does not understand verbatim.
bool _hasPositivePaddingBound(Object? bound) {
  return bound is num && bound > 0;
}

/// Injects the outbounds of OTHER profiles referenced by user routing
/// rules into [config], retagging them so they never collide with the
/// target config's own outbound tags (nor with another injected profile's).
///
/// A routing rule with action 'proxy' can name a saved [Profile] via
/// RoutingRule.profileId; at connect time that profile's `outbounds`
/// entries are copied into the ACTIVE profile's config behind
/// `ghost-prof-...` tags, and [ensureUserRouteRules] points the rule's
/// `outbound` at them through the returned profileId -> tag map. Exported
/// for BOTH config-write paths (ConnectionController._buildActiveConfig /
/// ._writeActiveConfig), which call it BEFORE [ensureUserRouteRules] so
/// the emitted rules can resolve the per-profile tags.
///
/// Rules:
/// - Referenced ids: every enabled [rules] entry whose profileId is
///   non-empty, differs from [activeProfileId], and whose action is not
///   'direct'/'block' (proxy-routed rules only - unknown actions count as
///   proxy-routed, matching RoutingRule.toSingboxRule's fallthrough). The
///   ids are deduped preserving order. A reference to the active profile
///   needs no injection (its outbounds are already in the target config).
///   With no referenced ids the config is returned VERBATIM with an empty
///   map - the off-by-default byte-identity guarantee.
/// - Garbage input never gets worse: target [config] that does not parse
///   as a JSON object, or whose existing `outbounds` value is not a list,
///   is user data - returned verbatim with an empty map; its referencing
///   rules then fall back to the default proxy tag upstream.
/// - For each referenced id (deduped) the profile with that id is looked
///   up in [profiles]; a missing profile is skipped. Its
///   [Profile.rawConfig] is decoded after applying that profile's persisted
///   per-server selection FIRST (ensureSelectedServer with
///   [Profile.selectedServer], lib/backend/server_selection.dart): an
///   injected `proxy` selector (or a `route.final`-named one) carries the
///   selected default forward, and the existing retag rewrite below then
///   repoints that `default` string at the ghost-prof tag like any other
///   selector member. A profile whose prepared [Profile.rawConfig] does not
///   parse as a JSON object carrying an
///   `outbounds` list with at least one usable entry (a map with a string
///   `tag` - only such entries can be retagged and referenced); anything
///   else skips the profile.
/// - Retagging: the profile id is sanitized first - every run of
///   characters outside `A-Za-z0-9_-` becomes a single '_' (`<san>` below)
///   - and every usable source outbound tagged t is re-tagged
///   `ghost-prof-<san>-` + sanitize(t). Entries are deep-copied before the
///   rewrite (`Map<String, Object?>.from` plus `List<Object?>.from` for
///   nested lists, recursively), so the injection never mutates the parsed
///   source profile. Inside selector/urltest copies, string entries of
///   their `outbounds` list and their `default` string are rewritten to
///   the retag when they name a known source tag; anything else passes
///   through verbatim.
/// - The rule TARGET tag per profile, first match wins: (1) the retag of
///   the source's `route.final` when it names a limiter wrapper
///   (`bandwidth-limiter`/`connection-limiter`/`traffic-limiter`/
///   `rate-limiter`) - the copied chain keeps the limiter in front of the
///   chosen proxy; (2) the retag of the source's `route.final` when that is
///   a string naming a source outbound tag (including `proxy`); (3)
///   otherwise the retag of a source outbound originally tagged 'proxy';
///   (4) otherwise a fresh selector outbound with
///   `type: selector`, `tag: ghost-prof-<san>`, `outbounds` = the retags
///   of all non-envelope entries in original order and `default` = the
///   first of them; non-envelope meaning a type outside
///   selector/urltest/direct/block/dns and the limiter layers. The selector
///   form requires at least one non-envelope entry, else the profile is
///   skipped.
/// - Collision policy: when the target tag or ANY retagged tag already
///   exists among the target config's outbound tags (including tags
///   injected for earlier profiles of this call), the WHOLE profile is
///   skipped - no map entry, so its rules fall back to the default proxy
///   tag upstream instead of silently hijacking an existing outbound.
/// - Appending: the profile's retagged outbounds (plus the fresh selector
///   when the third target-tag form applies) are APPENDED to the target
///   config's `outbounds` (the key is created when absent) and the
///   profileId -> target tag pair is recorded. When nothing was injected
///   the input is handed back verbatim (no re-encode); otherwise the JSON
///   is re-encoded with `JsonEncoder.withIndent('  ')` like every other
///   merge helper. The target config's `route.final` is never touched.
(String, Map<String, String>) injectRouteProfileOutbounds(
  String config, {
  required List<Profile> profiles,
  required String? activeProfileId,
  required List<RoutingRule> rules,
}) {
  final List<String> referencedIds = <String>[];
  final Set<String> seenIds = <String>{};
  for (final RoutingRule rule in rules) {
    if (!rule.enabled ||
        rule.profileId.isEmpty ||
        rule.profileId == activeProfileId ||
        rule.action == 'direct' ||
        rule.action == 'block') {
      continue;
    }
    if (seenIds.add(rule.profileId)) {
      referencedIds.add(rule.profileId);
    }
  }
  if (referencedIds.isEmpty) {
    return (config, const <String, String>{});
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return (config, const <String, String>{});
  }
  if (decoded is! Map) {
    return (config, const <String, String>{});
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? rawOutbounds = root['outbounds'];
  if (rawOutbounds != null && rawOutbounds is! List) {
    return (config, const <String, String>{}); // User data, never replaced.
  }
  final List<Object?> targetOutbounds = rawOutbounds is List
      ? List<Object?>.from(rawOutbounds)
      : <Object?>[];
  final Set<String> takenTags = <String>{
    for (final Object? entry in targetOutbounds)
      if (entry is Map && entry['tag'] is String) entry['tag'] as String,
  };

  final Map<String, String> tagsByProfileId = <String, String>{};
  for (final String profileId in referencedIds) {
    Profile? source;
    for (final Profile candidate in profiles) {
      if (candidate.id == profileId) {
        source = candidate;
        break;
      }
    }
    if (source == null) {
      continue;
    }

    final Object? sourceDecoded;
    try {
      sourceDecoded = jsonDecode(
        ensureSelectedServer(
          source.rawConfig,
          selectedServer: source.selectedServer,
        ),
      );
    } on FormatException {
      continue;
    }
    if (sourceDecoded is! Map) {
      continue;
    }
    final Object? rawSourceOutbounds = sourceDecoded['outbounds'];
    if (rawSourceOutbounds is! List) {
      continue;
    }
    final List<Map<String, Object?>> sourceOutbounds = <Map<String, Object?>>[
      for (final Object? entry in rawSourceOutbounds)
        if (entry is Map && entry['tag'] is String)
          Map<String, Object?>.from(entry),
    ];
    if (sourceOutbounds.isEmpty) {
      continue;
    }

    final String sanitizedId = _sanitizeTagPart(profileId);
    final Map<String, String> retags = <String, String>{
      for (final Map<String, Object?> entry in sourceOutbounds)
        entry['tag']! as String:
            'ghost-prof-$sanitizedId-${_sanitizeTagPart(entry['tag']! as String)}',
    };
    final List<Map<String, Object?>> retagged = <Map<String, Object?>>[
      for (final Map<String, Object?> entry in sourceOutbounds)
        _retaggedOutboundCopy(entry, retags),
    ];

    // The target tag drives which tag the referencing rules get pointed
    // at; the selector form also needs the fresh entry appended.
    String targetTag;
    Map<String, Object?>? selector;
    final Object? rawSourceRoute = sourceDecoded['route'];
    final Object? sourceFinal = rawSourceRoute is Map
        ? rawSourceRoute['final']
        : null;
    final String? finalSourceTag =
        sourceFinal is String && retags.containsKey(sourceFinal)
        ? sourceFinal
        : null;
    // A source whose route enters through a limiter wrapper must be reached
    // at that wrapper, not at the `proxy` selector behind it: pointing the
    // rule at the retagged `proxy` would bypass the copied limiter layer.
    String? wrapperEntrySourceTag;
    if (finalSourceTag != null) {
      for (final Map<String, Object?> entry in sourceOutbounds) {
        if (entry['tag'] == finalSourceTag &&
            _limiterTypes.contains(entry['type'])) {
          wrapperEntrySourceTag = finalSourceTag;
          break;
        }
      }
    }
    if (wrapperEntrySourceTag != null) {
      targetTag = retags[wrapperEntrySourceTag]!;
    } else if (finalSourceTag != null) {
      // Honor the profile's explicit entry point (a concrete proxy or a
      // selector) before falling back to the generated `proxy` selector.
      targetTag = retags[finalSourceTag]!;
    } else if (retags.containsKey('proxy')) {
      targetTag = retags['proxy']!;
    } else {
      final List<String> nonEnvelopeTags = <String>[
        for (final Map<String, Object?> entry in sourceOutbounds)
          if (!_envelopeTypes.contains(entry['type'])) entry['tag']! as String,
      ];
      if (nonEnvelopeTags.isEmpty) {
        continue;
      }
      targetTag = 'ghost-prof-$sanitizedId';
      selector = <String, Object?>{
        'type': 'selector',
        'tag': targetTag,
        'outbounds': <Object?>[
          for (final String tag in nonEnvelopeTags) retags[tag]!,
        ],
        'default': retags[nonEnvelopeTags.first]!,
      };
    }

    // Collision policy: the whole profile is skipped when its target tag
    // or any retagged tag would shadow a tag the target already has.
    final Set<String> incomingTags = <String>{targetTag, ...retags.values};
    if (incomingTags.any(takenTags.contains)) {
      continue;
    }

    targetOutbounds.addAll(<Object?>[...retagged, ?selector]);
    tagsByProfileId[profileId] = targetTag;
    takenTags.addAll(incomingTags);
  }

  if (tagsByProfileId.isEmpty) {
    // Nothing was injected: hand the input back verbatim (no re-encode).
    return (config, const <String, String>{});
  }
  root['outbounds'] = targetOutbounds;
  return (const JsonEncoder.withIndent('  ').convert(root), tagsByProfileId);
}

/// Outbound types that are routing envelopes rather than real leaves: a
/// fresh selector target tag (see [injectRouteProfileOutbounds]) skips
/// these and points at first-class outbound entries only. The
/// sing-box-extended limiter layers belong here too: they are routing
/// wrappers, not selectable proxy leaves.
const Set<String> _envelopeTypes = <String>{
  'selector',
  'urltest',
  'direct',
  'block',
  'dns',
  'bandwidth-limiter',
  'connection-limiter',
  'traffic-limiter',
  'rate-limiter',
};

/// sing-box-extended limiter layers whose string references (`route.final`,
/// `route.rules[].outbound`) must follow a tag retag when a profile's
/// outbounds are copied into another config.
const Set<String> _limiterTypes = <String>{
  'bandwidth-limiter',
  'connection-limiter',
  'traffic-limiter',
  'rate-limiter',
};

/// Replaces every run of characters outside `A-Za-z0-9_-` with a single
/// '_' : the tag-safe identifier sanitization used by
/// [injectRouteProfileOutbounds] when building `ghost-prof-...` tags.
String _sanitizeTagPart(String value) {
  return value.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
}

/// Deep-copies a JSON-shaped [value] (`Map<String, Object?>.from` for
/// objects, `List<Object?>.from` for lists, recursively) so retag rewrites
/// never mutate the parsed source config the copy came from.
Object? _deepCopyJson(Object? value) {
  if (value is Map) {
    final Map<String, Object?> copy = Map<String, Object?>.from(value);
    copy.updateAll((String _, Object? child) => _deepCopyJson(child));
    return copy;
  }
  if (value is List) {
    return List<Object?>.from(value.map<Object?>(_deepCopyJson));
  }
  return value;
}

/// Deep-copies [outbound] with [_deepCopyJson], rewrites its `tag` to the
/// retag mapped for its source tag, and rewrites the string entries of a
/// selector/urltest `outbounds` list plus its `default` string to the
/// retag when they name a known source tag (unknown entries pass through
/// verbatim). Limiter wrappers additionally have their `route.final` and
/// every string `route.rules[].outbound` rewritten through [retags], so a
/// copied limiter chain keeps pointing at the copied outbounds instead of
/// dangling at the source config's tags.
Map<String, Object?> _retaggedOutboundCopy(
  Map<String, Object?> outbound,
  Map<String, String> retags,
) {
  final Map<String, Object?> copy =
      _deepCopyJson(outbound) as Map<String, Object?>;
  final String sourceTag = outbound['tag']! as String;
  copy['tag'] = retags[sourceTag]!;
  final Object? type = copy['type'];
  if (type == 'selector' || type == 'urltest') {
    final Object? rawNested = copy['outbounds'];
    if (rawNested is List) {
      copy['outbounds'] = <Object?>[
        for (final Object? entry in rawNested)
          entry is String && retags.containsKey(entry) ? retags[entry] : entry,
      ];
    }
    final Object? rawDefault = copy['default'];
    if (rawDefault is String && retags.containsKey(rawDefault)) {
      copy['default'] = retags[rawDefault];
    }
  } else if (type is String && _limiterTypes.contains(type)) {
    final Object? rawRoute = copy['route'];
    if (rawRoute is Map) {
      final Map<String, Object?> route = Map<String, Object?>.from(rawRoute);
      final Object? rawFinal = route['final'];
      if (rawFinal is String && retags.containsKey(rawFinal)) {
        route['final'] = retags[rawFinal];
      }
      final Object? rawRules = route['rules'];
      if (rawRules is List) {
        route['rules'] = <Object?>[
          for (final Object? rule in rawRules)
            rule is Map ? _retagRuleOutbound(rule, retags) : rule,
        ];
      }
      copy['route'] = route;
    }
  }
  return copy;
}

/// Shallow copy of one `route.rules` entry with its string `outbound`
/// rewritten through [retags] when it names a known source tag.
Map<String, Object?> _retagRuleOutbound(
  Map<Object?, Object?> rule,
  Map<String, String> retags,
) {
  final Map<String, Object?> copy = Map<String, Object?>.from(rule);
  final Object? outbound = copy['outbound'];
  if (outbound is String && retags.containsKey(outbound)) {
    copy['outbound'] = retags[outbound];
  }
  return copy;
}

/// Guarantees `route.auto_detect_interface == true` in [config] under the
/// rule set documented on [ensureAndroidVpnConfig] (explicit values are
/// respected, a missing `route` is created, non-object `route` values are
/// left untouched, non-JSON/non-object input is returned verbatim).
String _ensureRouteAutoDetect(String config) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final Object? existingRoute = root['route'];
  if (existingRoute is Map) {
    // An explicit value (true, false or anything else) is respected as-is.
    if (existingRoute.containsKey('auto_detect_interface')) {
      return config;
    }
    final Map<String, Object?> route = Map<String, Object?>.from(existingRoute);
    route['auto_detect_interface'] = true;
    final Map<String, Object?> merged = Map<String, Object?>.from(root);
    merged['route'] = route;
    return const JsonEncoder.withIndent('  ').convert(merged);
  }
  if (root.containsKey('route')) {
    // `route` present but not an object: kept untouched.
    return config;
  }
  final Map<String, Object?> merged = Map<String, Object?>.from(root);
  merged['route'] = <String, Object?>{'auto_detect_interface': true};
  return const JsonEncoder.withIndent('  ').convert(merged);
}

/// Returns [config] with a top-level `dns` section built from
/// [dnsServers]/[dnsStrategy] ALWAYS written: the user's DNS settings
/// REPLACE any profile-carried `dns` section IN FULL (the entire section -
/// servers, rules and strategy alike - is swapped for a fresh
/// [buildDnsSection]([dnsServers], [dnsStrategy]); replacing wholesale
/// instead of merging also avoids dangling server-tag references from
/// profile dns.rules; callers are unchanged) and a config without one gets
/// the same fresh section.
///
/// Exported because BOTH config-write paths need it: the Android path uses
/// it via [ensureAndroidVpnConfig], and the desktop write path
/// (ConnectionController._writeActiveConfig) calls it directly - the DNS
/// card exists to name the resolvers the box uses, so its settings win on
/// both platforms. The replacement is safe in both directions: the emitted
/// address-based servers are valid on desktop and Android alike.
///
/// Rules:
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim.
/// - The `dns` key is always assigned; the output is always re-encoded with
///   `JsonEncoder.withIndent('  ')`.
String ensureDnsSection(
  String config, {
  required List<DnsServer> dnsServers,
  required String dnsStrategy,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> merged = Map<String, Object?>.from(decoded);
  merged['dns'] = buildDnsSection(dnsServers, strategy: dnsStrategy);
  return const JsonEncoder.withIndent('  ').convert(merged);
}

/// Returns [config] with every enabled local inbound from [inbounds]
/// applied: for each enabled mixed/http/socks entry, the FIRST existing
/// inbound of that exact type is rewritten to the configured listen
/// address/port (plus optional `users` auth); when no inbound of that type
/// exists, a fresh one is inserted at the START of the `inbounds` list (in
/// enabled-list order).
///
/// Each type is independent, so several local inbounds can run
/// simultaneously on different ports (e.g. socks on 2080 and http on 2081).
///
/// Rules:
/// - Input that does not parse as a JSON object (or fails to parse at all)
///   is returned verbatim.
/// - A matching `type` is exact: `mixed` only matches mixed, `http` only
///   http, `socks` only socks.
/// - Existing entries of an enabled type are adjusted once, in place: only
///   `listen`, `listen_port` and `users` are written; all other fields
///   (including the tag and any profile-carried `sniff`) are preserved,
///   even on entries that lack the standard inbound fields. Entries of
///   other types (e.g. `tun`) are never touched.
/// - A non-empty username sets `users` to
///   `[{"username": ..., "password": ...}]` (sing-box schema for http,
///   socks and mixed inbounds); an empty username removes `users` from the
///   adjusted entry (and omits it on insertion).
/// - Disabled types are ignored entirely: no inbound of that type is
///   added, adjusted or removed. With every inbound disabled the config is
///   returned untouched (user inbounds are never deleted).
/// - Inserted entries get a `"<type>-in"` tag; when that tag is already
///   taken by another inbound the next free `"<type>-in-2"`, `"-in-3"`...
///   is used.
String normalizeInbounds(
  String config, {
  required List<LocalInbound> inbounds,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  final List<LocalInbound> enabled = inbounds
      .where((LocalInbound inbound) => inbound.enabled)
      .toList(growable: false);
  if (enabled.isEmpty) {
    return config;
  }

  final Object? existingInbounds = root['inbounds'];
  final List<Object?> entries = existingInbounds is List
      ? List<Object?>.from(existingInbounds)
      : <Object?>[];

  final Set<String> takenTags = <String>{
    for (final Object? entry in entries)
      if (entry is Map && entry['tag'] is String) entry['tag'] as String,
  };

  final List<Map<String, Object?>> inserted = <Map<String, Object?>>[];
  for (final LocalInbound inbound in enabled) {
    bool adjusted = false;
    for (int i = 0; i < entries.length; i++) {
      final Object? entry = entries[i];
      if (entry is! Map || entry['type'] != inbound.type) {
        continue;
      }
      entries[i] = _applyInbound(entry, inbound);
      adjusted = true;
      break;
    }
    if (!adjusted) {
      inserted.add(_newInboundEntry(inbound, takenTags));
    }
  }
  if (inserted.isNotEmpty) {
    // Insert the missing types at the START of the list, in enabled-list
    // order.
    entries.insertAll(0, inserted);
  }
  return _writeConfig(root, entries);
}

/// Copies [entry] with `listen`, `listen_port` and `users` applied from
/// [inbound]; every other field of the entry (including any
/// profile-carried `sniff`) is preserved.
Map<String, Object?> _applyInbound(Object? entry, LocalInbound inbound) {
  final Map<String, Object?> updated = Map<String, Object?>.from(entry! as Map)
    ..['listen'] = inbound.listen
    ..['listen_port'] = inbound.port;
  if (inbound.username.isEmpty) {
    updated.remove('users');
  } else {
    updated['users'] = <Map<String, Object?>>[
      <String, Object?>{
        'username': inbound.username,
        'password': inbound.password,
      },
    ];
  }
  return updated;
}

/// Builds a fresh inbound entry for [inbound], picking a tag that does not
/// clash with [takenTags] (`mixed-in`, then `mixed-in-2`, ...). The chosen
/// tag is added to [takenTags] so later insertions stay unique.
Map<String, Object?> _newInboundEntry(
  LocalInbound inbound,
  Set<String> takenTags,
) {
  String tag = '${inbound.type}-in';
  int counter = 2;
  while (takenTags.contains(tag)) {
    tag = '${inbound.type}-in-$counter';
    counter++;
  }
  takenTags.add(tag);
  final Map<String, Object?> entry = <String, Object?>{
    'type': inbound.type,
    'tag': tag,
    'listen': inbound.listen,
    'listen_port': inbound.port,
  };
  if (inbound.username.isNotEmpty) {
    entry['users'] = <Map<String, Object?>>[
      <String, Object?>{
        'username': inbound.username,
        'password': inbound.password,
      },
    ];
  }
  return entry;
}

String _writeConfig(Map<String, Object?> config, List<Object?> inbounds) {
  final Map<String, Object?> merged = Map<String, Object?>.from(config);
  merged['inbounds'] = inbounds;
  return const JsonEncoder.withIndent('  ').convert(merged);
}

/// Outbound/endpoint types that are never wrapped as upstream targets:
/// `direct`/`block` keep their own behavior (and rules targeting them stay
/// untouched), `dns` is a resolver pseudo-outbound, and `warp`/`masque`
/// are this merger's own wrapper types - skipping them makes re-running
/// the merger on its own output a byte-identical no-op.
///
/// `selector`/`urltest` targets are NOT skipped: a route (route.final or a
/// rule outbound) that directly targets an envelope - e.g. a `ghost-prof-`
/// selector injected for another profile - gets its own wrapper and thus
/// retains the chosen first-hop profile. The envelopes' own member lists
/// are never repointed (no wrapper is ever added INTO a selector/urltest).
const Set<String> _warpSkipTypes = <String>{
  'direct',
  'block',
  'dns',
  'warp',
  'masque',
};

/// Returns [config] with the persisted WARP exit applied: when
/// [warp] is enabled AND configured, every proxied outbound target of the
/// effective sing-box config is given a native WARP wrapper
/// (`client -> chosen proxy -> WARP -> internet`) and the routing tables
/// are repointed at the wrappers, otherwise [config] is returned verbatim.
///
/// Per-rule opt-out ([routingRules]): when the same [routingRules] list was
/// already emitted into `route.rules` by [ensureUserRouteRules], enabled
/// rules with RoutingRule.warpMode 'off' are skipped - their matchers and
/// original `outbound` stay exactly as emitted (no wrapper for them, and
/// no orphan wrapper for an outbound only they referenced). 'default' and
/// 'on' behave like any other outbound target (wrapped like today). With
/// the WARP setting off or unconfigured nothing wraps at all, so all three
/// values do nothing. When [routingRules] is omitted (default) the config
/// is wrapped exactly as before the per-rule setting existed.
///
/// Exported for BOTH config-write paths (ConnectionController
/// ._buildActiveConfig / ._writeActiveConfig), which call it as the FINAL
/// pure config transformation - after the Android
/// [ensureAndroidVpnConfig] / desktop [ensureDnsSection] shaping - so it
/// sees and rewrites the already emitted user route rules: a rule
/// targeting the default `proxy` outbound and a rule targeting an
/// injected `ghost-prof-...` selector each get their own wrapper and
/// retain their respective chosen first-hop profile (unless opted out
/// per-rule, see [routingRules]).
///
/// Per-transport emission (tags `ghost-warp-g<generation>-<mode>-<N>`,
/// one wrapper per upstream target, appended in routing-table order:
/// route.final/default first, then the rules in their existing order):
/// - `wireguard` mode appends to the top-level `endpoints` list:
///   `{type: 'warp', tag, detour: upstream,
///   persistent_keepalive_interval: 10, profile: {detour: upstream},
///   [address: <endpoint>], [port: <port>]}`. `listen_port` is NEVER
///   emitted and the endpoint is never recreated: this engine
///   auto-generates/registers fresh Cloudflare credentials when the
///   profile carries no id/token and caches them by tag
///   (`cache_file.store_warp_config`).
/// - `masque` mode appends to the top-level `outbounds` list:
///   `{type: 'masque', tag, detour: upstream, use_http2: (h3->false,
///   h2->true), profile: {detour: upstream}, [address: endpoint],
///   [port: port], [tls: {server_name: masqueSni}]}` - the h3 mode emits
///   `use_http2: false`, h2 emits true. Cached by tag via
///   `cache_file.store_masque_config`.
/// - Both the top-level `detour` AND `profile.detour` point at the same
///   upstream: the former tunnels WARP traffic through the chosen proxy,
///   the latter makes the FIRST-TIME Cloudflare API registration use that
///   proxy.
///
/// Rules:
/// - Off state ([WarpSettings.enabled] false or [WarpSettings.configured]
///   false), input that does not parse as a JSON object (or fails to parse
///   at all), and every invalid config shape listed below: [config] is
///   returned verbatim (user data is never overwritten).
/// - Per-rule opt-out ([routingRules]): the enabled entries of
///   [routingRules] are located as the contiguous `route.rules` block
///   [ensureUserRouteRules] emitted, positioned by matcher shape alone
///   (both sides drop their `outbound` key, which also finds the block
///   when the merger has ALREADY rewritten it - the idempotence
///   guarantee); sniff/dns-hijack entries and the profile's own rules sit
///   OUTSIDE the block and need no offset arithmetic. Enabled entries
///   whose RoutingRule.warpMode is exactly 'off' mark their block position
///   as excluded: such a rule never contributes an upstream target and
///   never gets its `outbound` rewritten (it keeps the original raw
///   outbound), while rules sharing the same target still wrap normally
///   and `route.final` is handled independently. An outbound referenced
///   ONLY by excluded rules therefore gains no wrapper at all. A block
///   that cannot be located (rules not emitted, malformed shapes) and an
///   omitted [routingRules] exclude nothing - the historical behavior.
/// - The tag -> type index is built from `outbounds` AND `endpoints`
///   (sing-box 1.11+ typed endpoints are addressable by route rules
///   exactly like outbounds); first occurrence wins on a duplicated tag.
/// - Upstream targets: `route.final` (when a string) and the string
///   `outbound` of every `route.rules` entry EXCEPT the excluded
///   per-rule-opt-out positions above, in that order, deduped.
///   When `route.final` is ABSENT but an outbound/endpoint tagged `proxy`
///   exists (of a wrappable type), `proxy` is included FIRST and
///   `route.final` is set to its wrapper below. Unknown tags (missing
///   from the index) and targets of type `direct`/`block`/`dns`/`warp`/
///   `masque` ([_warpSkipTypes]) are skipped: direct/block behavior and
///   existing WARP exits stay unchanged. Non-string/non-map rule entries
///   and rules without a string `outbound` (actions, ...) pass through
///   untouched, matchers and actions preserved.
/// - Wrapping: every unique upstream target creates exactly one wrapper;
///   `route.final` and every matching rule `outbound` value are rewritten
///   to their wrapper's tag (excluded opt-out rule positions keep their
///   original `outbound`). Selector/urltest TARGETS are wrapped when a
///   route directly targets them, but their member lists/default are
///   never touched - no wrapper is ever added to selector/urltest
///   membership. A rewritten rule entry is replaced as a shallow COPY so
///   the decoded config is never mutated in place.
/// - Tag determinism: the base tag `ghost-warp-g<generation>-<mode>-<N>`
///   (N = 0,1,... in wrap order) gains a numeric suffix only when it
///   collides with an existing inbound/outbound/endpoint tag
///   (`...-<N>-2` and so on). [WarpSettings.mode] is part of the tag, so
///   WireGuard and MASQUE wrappers never read each other's cache entries.
///   Re-running this merger on its own OUTPUT is byte-identical: the
///   rewritten targets now resolve to `warp`/`masque` typed entries and
///   are skipped as upstreams (and the no-longer-absent `route.final`
///   suppresses the implicit `proxy` inclusion), so no new wrappers are
///   added and the input is handed back verbatim. With [routingRules] the
///   per-rule opt-out block is still found the same way (matcher shapes
///   match with the `outbound` key dropped, wrapped or not), so excluded
///   positions stay excluded and nothing new wraps.
/// - Cache flag: `experimental.cache_file` is ensured as an object with
///   `enabled: true` plus `store_warp_config: true` (wireguard mode) or
///   `store_masque_config: true` (masque mode), preserving every other
///   `experimental`/`cache_file` key; only written when at least one
///   wrapper was emitted. Non-list `outbounds`/`endpoints`/`route.rules`
///   values, non-object `route`/`experimental`/`cache_file` values are
///   user data whose shape this merger cannot extend safely: the whole
///   merge aborts with the original input.
/// - Output is re-encoded with `JsonEncoder.withIndent('  ')` like every
///   other merge helper; a no-op call is byte-identical input.
String ensureWarpConfig(
  String config, {
  required WarpSettings warp,
  List<RoutingRule> routingRules = const <RoutingRule>[],
}) {
  if (!warp.enabled || !warp.configured) {
    return config;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(config);
  } on FormatException {
    return config;
  }
  if (decoded is! Map) {
    return config;
  }
  final Map<String, Object?> root = Map<String, Object?>.from(decoded);

  // User data guards: every mutated section must hold a shape this
  // merger can extend without losing anything.
  final Object? rawOutbounds = root['outbounds'];
  if (rawOutbounds != null && rawOutbounds is! List) {
    return config;
  }
  final Object? rawEndpoints = root['endpoints'];
  if (rawEndpoints != null && rawEndpoints is! List) {
    return config;
  }
  final Object? rawRoute = root['route'];
  if (rawRoute != null && rawRoute is! Map) {
    return config;
  }
  final Map<String, Object?> route = rawRoute is Map
      ? Map<String, Object?>.from(rawRoute)
      : <String, Object?>{};
  final Object? rawRules = route['rules'];
  if (rawRules != null && rawRules is! List) {
    return config;
  }
  final Object? rawExperimental = root['experimental'];
  if (rawExperimental != null && rawExperimental is! Map) {
    return config;
  }

  // Per-rule WARP opt-out: positions in `route.rules` whose emitted user
  // routing rule carries warpMode 'off' (see [_excludedRulePositions] and
  // the doc comment above).
  final Set<int> excludedRules = rawRules is List
      ? _excludedRulePositions(rawRules, routingRules)
      : const <int>{};

  final Map<String, Object?> experimental = rawExperimental is Map
      ? Map<String, Object?>.from(rawExperimental)
      : <String, Object?>{};
  final Object? rawCacheFile = experimental['cache_file'];
  if (rawCacheFile != null && rawCacheFile is! Map) {
    return config;
  }

  // Tag -> type index across outbounds AND endpoints (first wins).
  final Map<String, String> tagTypes = <String, String>{};
  for (final Object? raw in <Object?>[rawOutbounds, rawEndpoints]) {
    if (raw is! List) {
      continue;
    }
    for (final Object? entry in raw) {
      if (entry is Map && entry['tag'] is String && entry['type'] is String) {
        final String tag = entry['tag']! as String;
        final String type = entry['type']! as String;
        if (!tagTypes.containsKey(tag)) {
          tagTypes[tag] = type;
        }
      }
    }
  }

  // Collect unique upstream targets in routing-table order: the default
  // (route.final, or the implicit `proxy` outbound when final is absent)
  // first, then every rule's string outbound deduped preserving order.
  final List<String> targets = <String>[];
  final Set<String> seen = <String>{};
  bool add(Object? raw) {
    if (raw is! String) {
      return false;
    }
    final String? type = tagTypes[raw];
    // Unknown tags and the never-wrapped types are skipped.
    if (type == null || _warpSkipTypes.contains(type)) {
      return false;
    }
    if (!seen.add(raw)) {
      return false;
    }
    targets.add(raw);
    return true;
  }

  final Object? existingFinal = route['final'];
  final bool finalIsString = existingFinal is String;
  bool implicitProxyApplied = false;
  if (finalIsString) {
    add(existingFinal);
  } else if (!route.containsKey('final') &&
      tagTypes['proxy'] is String &&
      !_warpSkipTypes.contains(tagTypes['proxy'])) {
    // A final-less config with a wrappable `proxy` outbound routes
    // through `proxy` implicitly: include it first, set final to its
    // wrapper below.
    if (add('proxy')) {
      implicitProxyApplied = true;
    }
  }
  if (rawRules is List) {
    for (int i = 0; i < rawRules.length; i++) {
      final Object? entry = rawRules[i];
      if (entry is Map && !excludedRules.contains(i)) {
        add(entry['outbound']);
      }
    }
  }

  if (targets.isEmpty) {
    // Nothing to wrap: every route target was unknown or of a skipped
    // type (direct/block behavior and existing WARP exits stay unchanged).
    return config;
  }

  // One wrapper per unique target, in collection order.
  final List<Object?> newOutbounds = rawOutbounds is List
      ? List<Object?>.from(rawOutbounds)
      : <Object?>[];
  final List<Object?> newEndpoints = rawEndpoints is List
      ? List<Object?>.from(rawEndpoints)
      : <Object?>[];
  final int originalOutboundCount = newOutbounds.length;
  final int originalEndpointCount = newEndpoints.length;
  // Existing inbound/outbound/endpoint tags any generated tag must avoid.
  final Set<String> takenTags = <String>{};
  void collectTags(Object? raw) {
    if (raw is! List) {
      return;
    }
    for (final Object? entry in raw) {
      if (entry is Map && entry['tag'] is String) {
        takenTags.add(entry['tag']! as String);
      }
    }
  }

  collectTags(root['inbounds']);
  collectTags(newOutbounds);
  collectTags(newEndpoints);

  final String mode = WarpSettings.modes.contains(warp.mode)
      ? warp.mode
      : WarpSettings.defaultMode;
  final Object? address = warp.endpoint.trim().isEmpty
      ? null
      : warp.endpoint.trim();
  final Object? port = warp.port >= 1 && warp.port <= 65535 ? warp.port : null;
  final Map<String, String> tagsByTarget = <String, String>{};
  for (final String target in targets) {
    final String base =
        'ghost-warp-g${warp.generation}-$mode-${tagsByTarget.length}';
    String tag = base;
    int suffix = 2;
    while (takenTags.contains(tag)) {
      tag = '$base-$suffix';
      suffix++;
    }
    takenTags.add(tag);
    tagsByTarget[target] = tag;

    if (mode == 'masque') {
      final Map<String, Object?> outbound = <String, Object?>{
        'type': 'masque',
        'tag': tag,
        'detour': target,
        'use_http2': warp.useHttp2,
        'profile': <String, Object?>{'detour': target},
        'address': ?address,
        'port': ?port,
      };
      final String sni = warp.masqueSni.trim();
      if (sni.isNotEmpty) {
        outbound['tls'] = <String, Object?>{'server_name': sni};
      }
      newOutbounds.add(outbound);
    } else {
      newEndpoints.add(<String, Object?>{
        'type': 'warp',
        'tag': tag,
        'detour': target,
        'persistent_keepalive_interval': 10,
        'profile': <String, Object?>{'detour': target},
        'address': ?address,
        'port': ?port,
      });
    }
  }

  // Rewrite route.final and every matching rule outbound (positions kept).
  if (implicitProxyApplied) {
    route['final'] = tagsByTarget['proxy'];
  } else if (finalIsString && tagsByTarget.containsKey(existingFinal)) {
    route['final'] = tagsByTarget[existingFinal];
  }
  if (rawRules is List) {
    final List<Object?> rules = List<Object?>.from(rawRules);
    for (int i = 0; i < rules.length; i++) {
      final Object? entry = rules[i];
      if (entry is! Map) {
        continue;
      }
      // warpMode 'off' rules keep their ORIGINAL outbound: never
      // rewritten, never an orphan wrapper target (below in the rewrite
      // and above in the target collection).
      if (excludedRules.contains(i)) {
        continue;
      }
      final Object? outbound = entry['outbound'];
      if (outbound is String && tagsByTarget.containsKey(outbound)) {
        rules[i] = (Map<String, Object?>.from(entry)
          ..['outbound'] = tagsByTarget[outbound]);
      }
    }
    route['rules'] = rules;
  }
  root['route'] = route;

  // Only reassign a list key when a wrapper was appended to it (or it
  // already carried one): a masque-mode merge must not create a brand-new
  // empty `endpoints` key (and vice versa).
  if (newOutbounds.length != originalOutboundCount ||
      root.containsKey('outbounds')) {
    root['outbounds'] = newOutbounds;
  }
  if (newEndpoints.length != originalEndpointCount ||
      root.containsKey('endpoints')) {
    root['endpoints'] = newEndpoints;
  }

  // Cache flag: engine-side credential persistence for the generated tags.
  final Map<String, Object?> cacheFile = rawCacheFile is Map
      ? Map<String, Object?>.from(rawCacheFile)
      : <String, Object?>{};
  cacheFile['enabled'] = true;
  cacheFile[mode == 'masque' ? 'store_masque_config' : 'store_warp_config'] =
      true;
  experimental['cache_file'] = cacheFile;
  root['experimental'] = experimental;

  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Locates the contiguous `route.rules` block that [ensureUserRouteRules]
/// emitted for the enabled entries of [routingRules] and returns the
/// positions (indexes into [rules]) whose enabled rule carries warpMode
/// exactly 'off' - the per-rule WARP opt-out positions consumed by
/// [ensureWarpConfig].
///
/// The block is found by matcher shape alone: for every enabled rule the
/// matcher map its [RoutingRule.toSingboxRule] produces is compared
/// against the actual entry AFTER dropping the `outbound` key from both
/// sides (the tags the emitted rules carry - `proxy`, `ghost-prof-...` or
/// an already-written WARP wrapper tag - are unknown here and must not
/// matter). Every entry of the expected span must match in order, and the
/// FIRST complete contiguous match from index 0 wins; entries above the
/// block (sniffer/hijack rules) and the profile's own rules below it need
/// no offset arithmetic. When the span cannot be located (the rules were
/// not emitted, malformed shapes, [routingRules] empty) NOTHING is
/// excluded and the caller wraps exactly as before the per-rule setting.
///
/// Disabled [routingRules] entries are skipped (they were never emitted).
/// Neither input map is mutated: both sides are shallow-copied before the
/// `outbound` key is removed, and JSON-encoded forms are compared so
/// decoded and builder-built maps compare shape-equal regardless of their
/// concrete list types.
Set<int> _excludedRulePositions(
  List<Object?> rules,
  List<RoutingRule> routingRules,
) {
  final List<RoutingRule> enabled = <RoutingRule>[
    for (final RoutingRule rule in routingRules)
      if (rule.enabled) rule,
  ];
  if (enabled.isEmpty) {
    return const <int>{};
  }
  // Matcher shapes of the expected block, outbound-tag-independent: the
  // placeholder tag values handed to toSingboxRule are dropped again with
  // the `outbound` key itself.
  final List<String> expected = <String>[
    for (final RoutingRule rule in enabled)
      jsonEncode(
        Map<String, Object?>.from(
          rule.toSingboxRule(proxyOutbound: '', directOutbound: ''),
        )..remove('outbound'),
      ),
  ];
  final int span = enabled.length;
  for (int start = 0; start + span <= rules.length; start++) {
    bool matched = true;
    for (int offset = 0; offset < span; offset++) {
      final Object? entry = rules[start + offset];
      if (entry is! Map ||
          jsonEncode(Map<String, Object?>.from(entry)..remove('outbound')) !=
              expected[offset]) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return <int>{
        for (int offset = 0; offset < span; offset++)
          if (enabled[offset].warpMode == 'off') start + offset,
      };
    }
  }
  return const <int>{}; // Block not found: nothing is excluded.
}
