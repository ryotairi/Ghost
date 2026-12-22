// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'clash_api_client.dart';
import 'server_selection.dart';

/// How one subscription's server rows are ordered in the Dashboard/offline
/// server picker. Purely view-only: the stored provider/config order (the
/// order of [ProfileServer]s offered by the profile's config) remains the
/// source of truth for selection, connection emission and every helper keyed
/// on a server tag.
enum ServerSortMode {
  /// Provider/config order, untouched.
  origin,

  /// Measured servers first (fastest first), failed/untested after them in
  /// provider order.
  ping,

  /// Case-insensitive visible display-name order, provider order as the
  /// tie-breaker.
  name,
}

/// Returns a NEW list with the [servers] of one subscription ordered for the
/// given [mode], never mutating [servers] (the picker's source is the shared
/// [serversFromConfigCached] list, which must stay in provider order).
///
/// - [ServerSortMode.origin]: the input order, copied verbatim.
/// - [ServerSortMode.name]: ascending by the trimmed, lower-cased
///   [serverDisplayTag] so `?serverDescription=` payloads never influence
///   the visible-name order; equal names keep their original provider
///   position.
/// - [ServerSortMode.ping]: a server counts as measured when its
///   [delays] entry has `success == true && delayMs != null`. Measured
///   servers come first, ascending by `delayMs` with the original position as
///   the tie-breaker; failed and untested servers follow in provider order.
///   When NO supplied server has a successful numeric measurement (empty map,
///   all failures, or only non-numeric results) the full provider order is
///   preserved.
///
/// Every ordering is decided on decorated original indices instead of relying
/// on the sort implementation's stability.
List<ProfileServer> sortProfileServers(
  List<ProfileServer> servers,
  ServerSortMode mode,
  Map<String, DelayResult> delays,
) {
  switch (mode) {
    case ServerSortMode.origin:
      return List<ProfileServer>.of(servers);
    case ServerSortMode.name:
      final List<int> order =
          List<int>.generate(servers.length, (int index) => index)
            ..sort((int a, int b) {
              final int byName = _displayName(servers[a])
                  .compareTo(_displayName(servers[b]));
              return byName != 0 ? byName : a.compareTo(b);
            });
      return <ProfileServer>[for (final int index in order) servers[index]];
    case ServerSortMode.ping:
      final List<int> measured = <int>[];
      final List<int> unmeasured = <int>[];
      for (int index = 0; index < servers.length; index++) {
        final DelayResult? result = delays[servers[index].tag];
        if (result != null && result.success && result.delayMs != null) {
          measured.add(index);
        } else {
          unmeasured.add(index);
        }
      }
      if (measured.isEmpty) {
        // No successful numeric result at all: keep the provider order
        // (failed and untested rows included).
        return List<ProfileServer>.of(servers);
      }
      measured.sort((int a, int b) {
        final int byDelay = delays[servers[a].tag]!.delayMs!.compareTo(
          delays[servers[b].tag]!.delayMs!,
        );
        return byDelay != 0 ? byDelay : a.compareTo(b);
      });
      return <ProfileServer>[
        for (final int index in <int>[...measured, ...unmeasured])
          servers[index],
      ];
  }
}

/// The visible, comparison-ready name of [server]: the display tag (marker
/// and Base64 description stripped), trimmed and lower-cased.
String _displayName(ProfileServer server) {
  return serverDisplayTag(server.tag).trim().toLowerCase();
}
