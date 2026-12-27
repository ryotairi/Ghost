// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'profile_store.dart';
import 'subscription_parser.dart';

/// Constant English message explaining why a proxy-free raw config cannot be
/// used for a remote profile. Kept here (rather than only in the l10n layer)
/// because [RemoteRawConfigException] is thrown from the connection path,
/// which has no BuildContext.
const String remoteRawConfigUnsupportedMessage =
    'Remote subscriptions must contain a supported proxy. '
    'Raw sing-box configs can only be imported manually.';

/// Thrown when a remote profile's stored content is a proxy-free raw sing-box
/// config. A remote subscription must carry at least one supported proxy;
/// full privileged configs are only accepted through the manual paste path.
class RemoteRawConfigException implements Exception {
  const RemoteRawConfigException([
    this.message = remoteRawConfigUnsupportedMessage,
  ]);

  /// Human-readable reason, suitable for logs and error surfaces.
  final String message;

  @override
  String toString() => message;
}

/// Returns the config that may actually be handed to the connection layer for
/// [profile].
///
/// Manual/local profiles (no [Profile.remoteUrl]) keep their raw config
/// verbatim: pasting a full sing-box config is an intentional, trusted action
/// with every section preserved.
///
/// Remote profiles are different: their content is network-provided and must
/// not be able to carry privileged sections (experimental/debug/log outputs,
/// extra inbounds, services, file paths, ...). The stored text is re-parsed
/// through the same limited model used for subscription imports, and the
/// config is rebuilt from the supported proxies alone (plus imported limiter
/// layers, whose nested routes keep only their entry hop). Supported server
/// tags and their order are preserved. Top-level `route.rules` and the other
/// `route` keys (e.g. `rule_set` definitions those rules need) are carried
/// through, with rule `outbound` tags remapped to the rebuilt entries and
/// rules naming an entry the rebuild does not carry dropped. When the stored
/// text contains no supported
/// proxy (a raw proxy-free JSON config persisted by an older app version, or
/// a damaged subscription) a [RemoteRawConfigException] is thrown instead of
/// returning the raw JSON.
String trustedConfigForConnection(Profile profile) {
  if ((profile.remoteUrl ?? '').isEmpty) {
    return profile.rawConfig;
  }
  final ParseResult parsed = parseSubscriptionContent(profile.rawConfig);
  if (parsed.proxies.isEmpty) {
    throw const RemoteRawConfigException();
  }
  return buildSingboxConfig(
    parsed.proxies,
    wrappers: parsed.wrappers,
    wrapperEntryTag: parsed.wrapperEntryTag,
    routeFinal: parsed.routeFinal,
    routeRules: parsed.routeRules,
    routeExtra: parsed.routeExtra,
  );
}
