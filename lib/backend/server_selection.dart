// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

/// Per-profile server selection helpers: a stored [Profile.selectedServer]
/// tag is resolved against a profile's raw config (which concrete servers a
/// user can pick) and applied to the config at connect time (which selector
/// default or `route.final` the engine sees), on the Android VPN path and
/// the desktop write path alike.
///
/// The design honors the app's two config shapes:
/// - Standard GENERATED profiles carry a `proxy` selector listing every
///   concrete proxy, so the selection is emitted as that selector's
///   `default`; `route.final` (="proxy") is untouched.
/// - Custom/full configs may have no usable selector, or a selector named
///   by `route.final`; a selection is then emitted by repointing
///   `route.final` at the concrete server, creating `route` when absent.
///
/// All three helpers are pure functions from config strings: unparseable
/// input and user-data shapes they cannot touch are returned verbatim
/// (or resolve to null in [selectorTagForSelected]'s case), and a call
/// whose target already carries the selection is a byte-identical
/// no-op.

/// Outbound/endpoint entry types that are NOT selectable servers:
/// `selector`/`urltest` are groups, `direct`/`block`/`dns`/`reject` are
/// pseudo outbound types. Everything else - proxy protocols, `warp`/`masque`
/// entries, and the sing-box-extended limiter layers - is a selectable leaf:
/// limiter wrappers are offered as servers and selected by pointing
/// `route.final` at them.
const Set<String> _nonSelectableTypes = <String>{
  'selector',
  'urltest',
  'direct',
  'block',
  'dns',
  'reject',
};

/// sing-box-extended limiter outbound types: routing wrappers whose own
/// `route.final` names the next hop. They ARE offered as servers (selecting
/// one repoints `route.final` at it); when a real proxy is selected instead,
/// the selection is applied INSIDE the chain so the limiter stays in front
/// (see [ensureSelectedServer]).
const Set<String> _wrapperTypes = <String>{
  'bandwidth-limiter',
  'connection-limiter',
  'traffic-limiter',
  'rate-limiter',
};

/// Suffix marking a server tag the picker must hide: entries whose tag ends
/// with this suffix are never offered as servers and never selected by tag
/// (an outbound with such a tag stays fully functional in the config).
const String hiddenServerTagSuffix = '-hidden';

/// Whether [tag] carries the hidden-server suffix ([hiddenServerTagSuffix]).
bool isHiddenServerTag(String tag) =>
    tag.trim().endsWith(hiddenServerTagSuffix);

/// One selectable server entry of a profile config: the [tag] of a concrete
/// outbound/endpoint (never a selector/urltest or pseudo type) and that
/// entry's sing-box [type].
class ProfileServer {
  const ProfileServer({required this.tag, required this.type});

  /// The entry's outbound/endpoint tag.
  final String tag;

  /// The entry's sing-box type string (`vless`, `trojan`, `wireguard`, ...).
  final String type;
}

/// The exact marker separating a server tag's display name from its
/// Base64-encoded description payload: `<name>?serverDescription=<Base64>`.
const String _serverDescriptionMarker = '?serverDescription=';

/// The DISPLAY title of a server [tag]: the substring before the FIRST
/// exact [_serverDescriptionMarker] (e.g. `Название` for
/// `Название?serverDescription=<Base64 описание>`), or [tag] verbatim when
/// the tag carries no marker.
///
/// Display-only: selection, config emission, delay keys and persistence
/// must always deal with the RAW tag.
String serverDisplayTag(String tag) {
  final int marker = tag.indexOf(_serverDescriptionMarker);
  if (marker < 0) {
    return tag;
  }
  return tag.substring(0, marker);
}

/// The decoded description carried by a server [tag] after its FIRST
/// [_serverDescriptionMarker], or null when there is no marker, the payload
/// is blank (after trimming and cutting at the first `&`), or the payload
/// does not strictly decode: standard Base64 and Base64URL (`-`/`_`) are
/// both accepted, existing `=` padding is stripped and re-added per the
/// post-strip remainder, a length of 1 modulo 4 cannot round-trip and is
/// rejected, and the decoded bytes must be well-formed UTF-8. Any
/// [FormatException] along that pipeline yields null - the helper never
/// throws and never returns undecodable text. Display-only companion of
/// [serverDisplayTag].
String? serverDescriptionOf(String tag) {
  final int marker = tag.indexOf(_serverDescriptionMarker);
  if (marker < 0) {
    return null;
  }
  final String rest = tag.substring(marker + _serverDescriptionMarker.length);
  String payload = rest.trim();
  final int ampersand = payload.indexOf('&');
  if (ampersand >= 0) {
    payload = payload.substring(0, ampersand);
  }
  if (payload.isEmpty) {
    return null;
  }
  // Base64URL characters fold onto the standard alphabet; existing padding
  // is stripped so it can be re-added canonically below.
  payload = payload.replaceAll('-', '+').replaceAll('_', '/');
  int end = payload.length;
  while (end > 0 && payload.codeUnitAt(end - 1) == 0x3D) {
    end--;
  }
  payload = payload.substring(0, end);
  final int remainder = payload.length % 4;
  if (remainder == 1) {
    return null;
  }
  if (remainder > 0) {
    payload = payload.padRight(payload.length + 4 - remainder, '=');
  }
  try {
    // utf8.decode is strict by default (allowMalformed: false): malformed
    // byte sequences throw the FormatException caught below.
    return utf8.decode(base64Decode(payload));
  } on FormatException {
    return null;
  }
}

/// Parses [rawConfig] into the servers a user can pick for the profile.
///
/// Rules:
/// - Only a JSON object config is parsed; anything else (malformed JSON, a
///   JSON list/string/number, `null`) yields an empty list.
/// - The candidate entries are the config's `outbounds` AND `endpoints`
///   lists (sing-box typed endpoints are addressable exactly like
///   outbounds), in their original order, deduped by tag (first occurrence
///   wins). Envelope/pseudo types ([_nonSelectableTypes]) are excluded, so
///   a config's own selectors/groups and its direct/block/dns/reject
///   targets are never offered. `masque`, `warp` and the sing-box-extended
///   limiter layers are selectable leaves here.
/// - Tags ending with [hiddenServerTagSuffix] (`-hidden`) are never offered,
///   whatever their type: the picker hides them while the outbound stays
///   functional inside the config.
/// - The offered list prefers the members of the `outbounds` selector
///   tagged `proxy` when that selector is the config's effective entry point
///   (`route.final` absent/`proxy`, or a limiter chain ending at `proxy`);
///   otherwise it falls back to the selector that `route.final` names. Only
///   members resolving to a concrete indexed entry are returned, in selector
///   member order (a repeated member appears once, first-seen position).
///   Limiter wrappers are then appended in config order when the selector
///   does not already list them, so they can be picked as servers too.
/// - A config with neither an effective `proxy` selector nor a
///   `route.final`-named selector (custom full configs) returns all concrete
///   entries so `route.final` can be pointed at any of them.
/// - A selector carrying no resolvable member at all offers nothing. This
///   function never throws.
List<ProfileServer> serversFromConfig(String rawConfig) {
  final Map<String, Object?>? config = _decodeConfigObject(rawConfig);
  if (config == null) {
    return const <ProfileServer>[];
  }
  final Map<String, String> leaves = _leafIndex(config);
  if (leaves.isEmpty) {
    return const <ProfileServer>[];
  }

  // The offered grouping: the generated profile's `proxy` selector only when
  // it is the effective entry point, else the selector `route.final` names,
  // else no grouping (offer every concrete leaf).
  Object? selector;
  final Object? route = config['route'];
  final Object? finalRaw = route is Map ? route['final'] : null;
  if (_proxySelectorIsEntryPoint(config)) {
    selector = _selectorEntry(config['outbounds'], 'proxy');
  } else if (finalRaw is String) {
    selector = _selectorEntry(config['outbounds'], finalRaw);
  }
  if (selector is! Map) {
    // No usable selector: offer the full concrete entry list so a custom
    // full config can choose any of them for route.final.
    return <ProfileServer>[
      for (final MapEntry<String, String> leaf in leaves.entries)
        ProfileServer(tag: leaf.key, type: leaf.value),
    ];
  }
  final Object? members = selector['outbounds'];
  if (members is! List) {
    return const <ProfileServer>[];
  }
  final List<ProfileServer> servers = <ProfileServer>[];
  final Set<String> seen = <String>{};
  for (final Object? member in members) {
    if (member is! String || !seen.add(member) || !leaves.containsKey(member)) {
      continue;
    }
    servers.add(ProfileServer(tag: member, type: leaves[member]!));
  }
  // Limiter wrappers sit above the selector rather than inside it; offer
  // them after its members so they can be picked as the server too.
  for (final MapEntry<String, String> leaf in leaves.entries) {
    if (_wrapperTypes.contains(leaf.value) && seen.add(leaf.key)) {
      servers.add(ProfileServer(tag: leaf.key, type: leaf.value));
    }
  }
  return servers;
}

/// Returns the tag the Clash API latency probe must target for [tag].
///
/// Limiter wrapper outbounds ([_wrapperTypes]) cannot be URL-tested
/// directly: their dial path reads inbound flow metadata (the `user` /
/// `source_ip` / `hwid` flow keys and connection strategies), which a
/// `/proxies/<tag>/delay` probe does not carry - the engine can crash on the
/// missing metadata. The probe is therefore redirected to the first
/// non-wrapper hop of the wrapper's `route.final` chain: a concrete proxy,
/// a `selector`/`urltest` group, or `direct`.
///
/// Non-wrapper tags (and tags of an unparsable/non-object config) are
/// returned verbatim. Null means the chain cannot be resolved to a testable
/// outbound: a missing hop, a cycle, or a `block`/`dns`/`reject` pseudo
/// target.
String? delayProbeTagForServer(String rawConfig, String tag) {
  final Map<String, Map<String, Object?>>? entries = _outboundEntryIndex(
    rawConfig,
  );
  if (entries == null) {
    return tag;
  }
  return _delayProbeTag(entries, tag);
}

/// Batched [delayProbeTagForServer]: decodes [rawConfig] once for [tags].
Map<String, String?> delayProbeTagsForServers(
  String rawConfig,
  Iterable<String> tags,
) {
  final Map<String, Map<String, Object?>>? entries = _outboundEntryIndex(
    rawConfig,
  );
  return <String, String?>{
    for (final String tag in tags)
      tag: entries == null ? tag : _delayProbeTag(entries, tag),
  };
}

/// Outbound types a delay probe must not dial.
const Set<String> _untestableProbeTypes = <String>{'block', 'dns', 'reject'};

/// Follows the wrapper `route.final` chain of [tag] in [entries] until a
/// non-wrapper hop; see [delayProbeTagForServer].
String? _delayProbeTag(Map<String, Map<String, Object?>> entries, String tag) {
  final Map<String, Object?>? start = entries[tag];
  if (start == null) {
    return tag;
  }
  if (!_wrapperTypes.contains('${start['type']}'.toLowerCase())) {
    return tag;
  }
  String? cursor = tag;
  final Set<String> visited = <String>{};
  while (cursor != null) {
    if (!visited.add(cursor)) {
      return null; // Cycle: nothing safely testable.
    }
    final Map<String, Object?>? entry = entries[cursor];
    if (entry == null) {
      return null;
    }
    final String type = '${entry['type']}'.toLowerCase();
    if (!_wrapperTypes.contains(type)) {
      return _untestableProbeTypes.contains(type) ? null : cursor;
    }
    final Object? route = entry['route'];
    final Object? next = route is Map ? route['final'] : null;
    cursor = next is String ? next : null;
  }
  return null;
}

/// Indexes the `outbounds` and `endpoints` entries of [rawConfig] by tag
/// (first occurrence wins); null when [rawConfig] is not a JSON object.
Map<String, Map<String, Object?>>? _outboundEntryIndex(String rawConfig) {
  final Map<String, Object?>? config = _decodeConfigObject(rawConfig);
  if (config == null) {
    return null;
  }
  final Map<String, Map<String, Object?>> entries =
      <String, Map<String, Object?>>{};
  for (final Object? raw in <Object?>[
    config['outbounds'],
    config['endpoints'],
  ]) {
    if (raw is! List) {
      continue;
    }
    for (final Object? entry in raw) {
      if (entry is! Map || entry['tag'] is! String) {
        continue;
      }
      entries.putIfAbsent(
        entry['tag']! as String,
        () => Map<String, Object?>.from(entry),
      );
    }
  }
  return entries;
}

/// Memoized [serversFromConfig] results: raw config string -> offered
/// servers. Module level, so every caller in the app shares one cache.
final Map<String, List<ProfileServer>> _serversCache =
    <String, List<ProfileServer>>{};

/// Entry cap for [_serversCache]: an insertion that would push the cache
/// past this size clears it wholesale first. Saved-profile configs are
/// large strings, so the cap stays small and the wholesale drop (no
/// per-entry eviction bookkeeping) is rare: the live working set - the
/// saved profiles' configs - is dwarfed by the cap.
const int _serversCacheMaxEntries = 64;

/// [serversFromConfig] with a process-wide memo: calling it again with an
/// identical [rawConfig] string returns the IDENTICAL [List] instance
/// without re-parsing.
///
/// Subscriptions are hundreds of kilobytes of JSON, and the server picker
/// regroups its cards on every provider-driven rebuild (the embedding
/// Dashboard rebuilds several times a second while connected) - re-decoding
/// every saved profile's config on each rebuild dominated the picker's
/// cost. Rules beyond what [serversFromConfig] itself guarantees:
/// - A repeat call never re-parses: the cached list instance is handed
///   back, `identical(...)` to the first result of that config.
/// - Treat a returned list as read-only: mutating it would poison the
///   cache for that exact config.
/// - The cache holds at most [_serversCacheMaxEntries] entries; the next
///   insertion past that size clears it first.
/// - [serversFromConfig] itself stays unmemoized for callers that process
///   transient (non-profile) configs.
List<ProfileServer> serversFromConfigCached(String rawConfig) {
  final List<ProfileServer>? cached = _serversCache[rawConfig];
  if (cached != null) {
    return cached;
  }
  final List<ProfileServer> servers = serversFromConfig(rawConfig);
  if (_serversCache.length >= _serversCacheMaxEntries) {
    _serversCache.clear();
  }
  _serversCache[rawConfig] = servers;
  return servers;
}

/// The concrete server the profile actually runs when its config is merged,
/// for display purposes: the persisted [selectedServer] when it still
/// resolves to an offered server, otherwise the config's route entry (a
/// concrete/wrapper `route.final` that is offered, or the effective
/// selector's own `default` - what [ensureSelectedServer] leaves untouched),
/// otherwise the first offered server. Returns null when the config offers no
/// concrete servers.
///
/// Display-only, like [serverDisplayTag]: callers that need the raw tag for
/// selection/persistence must keep using [Profile.selectedServer] directly.
String? effectiveServerTag(String rawConfig, String selectedServer) {
  final List<ProfileServer> servers = serversFromConfigCached(rawConfig);
  if (servers.isEmpty) {
    return null;
  }
  final String selected = selectedServer.trim();
  bool isOffered(String tag) =>
      servers.any((ProfileServer server) => server.tag == tag);
  if (selected.isNotEmpty && isOffered(selected)) {
    return selected;
  }
  final Map<String, Object?>? config = _decodeConfigObject(rawConfig);
  if (config != null) {
    // The same selector serversFromConfig offers: the generated `proxy`
    // selector only when it is the entry point, else the selector
    // `route.final` names. A concrete/wrapper final is itself the active
    // entry, so prefer it over a selector that is not on the traffic path.
    Object? selector;
    final Object? route = config['route'];
    final Object? finalRaw = route is Map ? route['final'] : null;
    if (_proxySelectorIsEntryPoint(config)) {
      selector = _selectorEntry(config['outbounds'], 'proxy');
    } else if (finalRaw is String) {
      if (isOffered(finalRaw)) {
        return finalRaw;
      }
      selector = _selectorEntry(config['outbounds'], finalRaw);
    }
    final Object? defaultTag = selector is Map ? selector['default'] : null;
    if (defaultTag is String && isOffered(defaultTag)) {
      return defaultTag;
    }
  }
  return servers.first.tag;
}

/// Returns [config] with the profile's persisted [selectedServer] applied,
/// or [config] verbatim when the selection cannot (or need not) be applied.
///
/// Emission, in the order the shapes are honored:
/// - When the config enters through the `outbounds` selector tagged `proxy`
///   (`route.final` is absent/`proxy`, or names a limiter chain whose
///   innermost hop is `proxy`) and that selector lists the tag, its
///   `default` is set to the tag: the generated profile's selected
///   server becomes the engine's default member.
/// - Otherwise, when `route.final` is a string naming an `outbounds`
///   selector that lists the tag, THAT selector's `default` is set to the
///   tag (route.final itself is untouched).
/// - Otherwise, when the tag is a concrete `outbounds`/`endpoints` entry
///   (`route` is created when absent):
///   - selecting a limiter wrapper (`bandwidth-limiter`,
///     `connection-limiter`, `traffic-limiter`, `rate-limiter`) sets
///     `route.final` to that wrapper tag - its own chain still ends at the
///     next hop / `proxy` selector;
///   - selecting a concrete proxy while `route.final` names a limiter
///     wrapper repoints the innermost wrapper's own `route.final` instead,
///     so the selection is applied beneath the limiter layer rather than
///     bypassing it;
///   - any other config gets `route.final` = the tag.
///
/// Rules:
/// - An empty/blank selection, malformed/non-object JSON, a stale tag (the
///   server is gone from the config, or the tag now names an envelope/
///   pseudo type, or the tag ends with [hiddenServerTagSuffix]), and shapes
///   this merge cannot touch safely - a present-
///   but-non-list `outbounds`/`endpoints` value or a present-but-non-object
///   `route` value - return the input VERBATIM (user data is never
///   overwritten, and a stale selection never repoints routing).
/// - Every other key and every selector member is preserved; the decoded
///   structures are copied (shallow, as the siblings do) before the write.
/// - When the target already carries the selection (the selector's
///   `default`, or `route.final`) the input is returned verbatim.
/// - An actual change is re-encoded with `JsonEncoder.withIndent('  ')`
///   like every other merge helper.
String ensureSelectedServer(String config, {required String selectedServer}) {
  final String tag = selectedServer.trim();
  if (tag.isEmpty) {
    return config;
  }
  final Map<String, Object?>? decoded = _decodeConfigObject(config);
  if (decoded == null) {
    return config;
  }
  final Map<String, Object?> root = decoded;

  // Shapes this merge cannot extend safely are never overwritten (mirrors
  // ensureWarpConfig's guards): the input is handed back verbatim.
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

  // Staleness guard: the selection must resolve to a concrete selectable
  // entry of THIS config - a vanished tag (or one that now names an
  // envelope/pseudo type) never repoints the routing.
  final Map<String, String> leaves = _leafIndex(root);
  if (!leaves.containsKey(tag)) {
    return config;
  }
  final List<Object?> outbounds = rawOutbounds is List
      ? List<Object?>.from(rawOutbounds)
      : const <Object?>[];

  // Target 1: the generated profile's `proxy` selector, but only when that
  // selector is actually the config's entry point. With a preserved
  // `route.final` naming a concrete proxy (or a limiter chain ending at one),
  // the selector default is not consulted, so writing it would silently not
  // change traffic; those shapes fall through to the retarget below.
  final Object? finalRaw = rawRoute is Map ? rawRoute['final'] : null;
  final (int, Map<String, Object?>)? proxyTarget = _indexedSelector(
    outbounds,
    'proxy',
  );
  if (_proxySelectorIsEntryPoint(root) &&
      proxyTarget != null &&
      _selectorContains(proxyTarget.$2, tag)) {
    if (proxyTarget.$2['default'] == tag) {
      return config; // Already carries the selection: byte-identical no-op.
    }
    outbounds[proxyTarget.$1] = (Map<String, Object?>.from(proxyTarget.$2)
      ..['default'] = tag);
    root['outbounds'] = outbounds;
    return const JsonEncoder.withIndent('  ').convert(root);
  }

  // Target 2: the selector `route.final` names.
  if (finalRaw is String) {
    final (int, Map<String, Object?>)? target = _indexedSelector(
      outbounds,
      finalRaw,
    );
    if (target != null && _selectorContains(target.$2, tag)) {
      if (target.$2['default'] == tag) {
        return config;
      }
      outbounds[target.$1] = (Map<String, Object?>.from(target.$2)
        ..['default'] = tag);
      root['outbounds'] = outbounds;
      return const JsonEncoder.withIndent('  ').convert(root);
    }
  }

  // Target 3: the tag is a concrete outbound/endpoint (or a limiter wrapper)
  // - point `route.final` at it (creating `route` when the config has none).
  //
  // Selecting a LIMITER WRAPPER makes it the top-level final; its own chain
  // still continues to the next hop / `proxy` selector. Selecting a concrete
  // proxy under a chain keeps `route.final` at the limiter and applies the
  // choice INSIDE: the innermost wrapper's own `route.final` is repointed at
  // the tag, so the limiter layer is never bypassed.
  final Map<String, Object?> route = rawRoute is Map
      ? Map<String, Object?>.from(rawRoute)
      : <String, Object?>{};
  if (_isWrapperTag(outbounds, tag)) {
    if (route['final'] == tag) {
      return config; // Already carries the selection: byte-identical no-op.
    }
    route['final'] = tag;
    root['route'] = route;
    return const JsonEncoder.withIndent('  ').convert(root);
  }
  if (finalRaw is String) {
    final (int, Map<String, Object?>)? innermost = _innermostWrapper(
      outbounds,
      finalRaw,
    );
    if (innermost != null) {
      final Map<String, Object?> wrapper = Map<String, Object?>.from(
        innermost.$2,
      );
      final Object? rawWrapperRoute = wrapper['route'];
      final Map<String, Object?> wrapperRoute = rawWrapperRoute is Map
          ? Map<String, Object?>.from(rawWrapperRoute)
          : <String, Object?>{};
      if (wrapperRoute['final'] == tag) {
        return config; // Already carries the selection: byte-identical no-op.
      }
      wrapperRoute['final'] = tag;
      wrapper['route'] = wrapperRoute;
      outbounds[innermost.$1] = wrapper;
      root['outbounds'] = outbounds;
      return const JsonEncoder.withIndent('  ').convert(root);
    }
  }

  if (route['final'] == tag) {
    return config; // Already carries the selection: byte-identical no-op.
  }
  route['final'] = tag;
  root['route'] = route;
  return const JsonEncoder.withIndent('  ').convert(root);
}

/// Whether [outbounds] carries a limiter wrapper entry tagged [tag].
bool _isWrapperTag(List<Object?> outbounds, String tag) {
  for (final Object? entry in outbounds) {
    if (entry is Map &&
        entry['tag'] == tag &&
        entry['type'] is String &&
        _wrapperTypes.contains(entry['type'])) {
      return true;
    }
  }
  return false;
}

/// Follows the limiter wrapper chain that starts at [startTag] through the
/// string `route.final` of each entry in [outbounds]; returns the index and a
/// shallow copy of the INNERMOST wrapper, or null when [startTag] does not
/// name a wrapper outbound. Cycles stop the walk; never throws.
(int, Map<String, Object?>)? _innermostWrapper(
  List<Object?> outbounds,
  String startTag,
) {
  final Set<String> seen = <String>{};
  int? innermostIndex;
  Map<String, Object?>? innermost;
  String? cursor = startTag;
  while (cursor != null && seen.add(cursor)) {
    int? index;
    Map<String, Object?>? wrapper;
    for (int i = 0; i < outbounds.length; i++) {
      final Object? raw = outbounds[i];
      if (raw is Map &&
          raw['tag'] == cursor &&
          raw['type'] is String &&
          _wrapperTypes.contains(raw['type'])) {
        index = i;
        wrapper = Map<String, Object?>.from(raw);
        break;
      }
    }
    if (wrapper == null) {
      break;
    }
    innermostIndex = index;
    innermost = wrapper;
    final Object? route = wrapper['route'];
    final Object? next = route is Map ? route['final'] : null;
    cursor = next is String ? next : null;
  }
  if (innermostIndex == null || innermost == null) {
    return null;
  }
  return (innermostIndex, innermost);
}

/// Whether changing the `default` of the `proxy` selector actually changes
/// this config's traffic. True when `route.final` is absent/`proxy`, or when
/// it names a limiter chain whose innermost hop is `proxy`. False for a
/// preserved `route.final` pointing at a concrete proxy, `direct`, or a
/// limiter chain ending at a concrete proxy: those selections must rewrite
/// the config's own `route.final`/innermost wrapper hop instead.
bool _proxySelectorIsEntryPoint(Map<String, Object?> config) {
  final Object? route = config['route'];
  final Object? finalRaw = route is Map ? route['final'] : null;
  if (finalRaw == null || finalRaw == 'proxy') {
    return true;
  }
  if (finalRaw is! String) {
    return false;
  }
  final Object? rawOutbounds = config['outbounds'];
  if (rawOutbounds is! List) {
    return false;
  }
  final (int, Map<String, Object?>)? innermost = _innermostWrapper(
    List<Object?>.from(rawOutbounds),
    finalRaw,
  );
  if (innermost == null) {
    return false;
  }
  final Object? wrapperRoute = innermost.$2['route'];
  final Object? wrapperFinal = wrapperRoute is Map
      ? wrapperRoute['final']
      : null;
  return wrapperFinal == 'proxy';
}

/// Resolves which selector tag a startup `PUT /proxies/:selector` call must
/// target so the running engine's selector - and the selection sing-box's
/// `cache_file` persists ACROSS restarts - agrees with the profile's
/// persisted [selectedServer].
///
/// The mirror of [ensureSelectedServer]'s targets, read-only: the empty or
/// blank selection, a malformed/non-object config, a stale tag (the server
/// is gone, the tag now names an envelope/pseudo type, or it ends with
/// [hiddenServerTagSuffix]), and the shapes
/// that need no API call return null; a selection inside the `outbounds`
/// selector tagged `proxy` when that selector is the config's effective entry
/// point (the generated profile shape, including a limiter chain ending at
/// `proxy`) returns `proxy`; otherwise a selection inside the selector
/// `route.final` names returns that selector's tag; a custom config whose
/// `route.final` points at the concrete leaf directly (or at a limiter wrapper
/// with a concrete innermost hop, whether the wrapper itself or the leaf
/// beneath it is selected) carries the selection in the config itself, so no
/// API call is needed either. Never throws.
String? selectorTagForSelected(String rawConfig, String selectedServer) {
  final String tag = selectedServer.trim();
  if (tag.isEmpty) {
    return null;
  }
  final Map<String, Object?>? config = _decodeConfigObject(rawConfig);
  if (config == null) {
    return null;
  }
  // Staleness guard, identical to ensureSelectedServer: only a selection
  // that resolves to a concrete selectable entry of THIS config applies.
  final Map<String, String> leaves = _leafIndex(config);
  if (!leaves.containsKey(tag)) {
    return null;
  }

  // Target 1: the generated profile's `proxy` selector, only when it is the
  // effective entry point (see ensureSelectedServer for the preserved-final
  // shapes that must take the config-carried route instead).
  final Object? proxySelector = _selectorEntry(config['outbounds'], 'proxy');
  if (_proxySelectorIsEntryPoint(config) &&
      proxySelector is Map<String, Object?> &&
      _selectorContains(proxySelector, tag)) {
    return 'proxy';
  }

  // Target 2: the selector `route.final` names.
  final Object? route = config['route'];
  final Object? finalRaw = route is Map ? route['final'] : null;
  if (finalRaw is String) {
    final Object? selector = _selectorEntry(config['outbounds'], finalRaw);
    if (selector is Map<String, Object?> && _selectorContains(selector, tag)) {
      return finalRaw;
    }
  }

  // Custom route.final-to-leaf shape (or an unresolvable one): the config
  // already carries the selection, no API call needed.
  return null;
}

/// Decodes [raw] as a JSON object, or returns null when it fails to parse
/// or is not an object (list/string/number/bool/null).
Map<String, Object?>? _decodeConfigObject(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) {
    return null;
  }
  return Map<String, Object?>.from(decoded);
}

/// Indexes the concrete (selectable) entries of [config]: entry tag -> type,
/// across `outbounds` and then `endpoints` in order, deduped by tag (the
/// first occurrence wins). Entries that are not maps or lack a string
/// `tag`/`type` are skipped, as are the envelope/pseudo types
/// ([_nonSelectableTypes]) and tags ending with [hiddenServerTagSuffix]
/// (`-hidden` entries are configured but never offered/selectable by tag).
Map<String, String> _leafIndex(Map<String, Object?> config) {
  final Map<String, String> index = <String, String>{};
  for (final Object? raw in <Object?>[
    config['outbounds'],
    config['endpoints'],
  ]) {
    if (raw is! List) {
      continue;
    }
    for (final Object? entry in raw) {
      if (entry is! Map ||
          entry['tag'] is! String ||
          entry['type'] is! String) {
        continue;
      }
      final String tag = entry['tag']! as String;
      final String type = entry['type']! as String;
      if (_nonSelectableTypes.contains(type) || isHiddenServerTag(tag)) {
        continue;
      }
      index.putIfAbsent(tag, () => type);
    }
  }
  return index;
}

/// The FIRST `selector`-typed entry tagged [tag] in [outbounds], as a
/// (index, shallow copy) pair, or null when [outbounds] is not a list or
/// carries no such entry.
(int, Map<String, Object?>)? _indexedSelector(
  List<Object?> outbounds,
  String tag,
) {
  for (int i = 0; i < outbounds.length; i++) {
    final Object? entry = outbounds[i];
    if (entry is Map && entry['type'] == 'selector' && entry['tag'] == tag) {
      return (i, Map<String, Object?>.from(entry));
    }
  }
  return null;
}

/// The FIRST `selector`-typed entry tagged [tag] in [outbounds], copied, or
/// null - the read-only variant used by [serversFromConfig].
Object? _selectorEntry(Object? outbounds, String tag) {
  if (outbounds is! List) {
    return null;
  }
  for (final Object? entry in outbounds) {
    if (entry is Map && entry['type'] == 'selector' && entry['tag'] == tag) {
      return Map<String, Object?>.from(entry);
    }
  }
  return null;
}

/// Whether [selector]'s `outbounds` member list directly contains [tag].
bool _selectorContains(Map<String, Object?> selector, String tag) {
  final Object? members = selector['outbounds'];
  return members is List && members.contains(tag);
}
