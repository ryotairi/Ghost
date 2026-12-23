// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../backend/clash_api_client.dart';
import '../backend/profile_store.dart';
import '../backend/server_selection.dart';
import '../backend/server_sorting.dart';
import '../controllers/profiles_controller.dart';
import '../theme.dart';
import '../utils/l10n.dart';

/// Async hook that replaces the default [ProfilesController.selectServer]
/// persistence when supplied: it is fired with the tapped row's owning
/// [Profile] and [ProfileServer]. When supplied, the view performs no store
/// writes of its own - the callback (e.g. a Dashboard embedding that must
/// route the pick through connected-time handling) owns persistence and any
/// post-tap actions.
typedef ServerSelectionCallback = Future<void> Function(
  Profile profile,
  ProfileServer server,
);

/// Async hook for one row's per-server delay test (Dashboard's connected
/// engine): fired with the tapped row's owning [Profile] and [ProfileServer].
/// The caller (see _ServerTile) supplies it only for the ACTIVE profile's
/// rows, so rows of every other profile keep no delay UI at all.
typedef ServerDelayTestCallback = Future<void> Function(
  Profile profile,
  ProfileServer server,
);

/// Starts delay checks for every server in one subscription profile.
typedef SubscriptionDelayTestCallback = Future<void> Function(
  Profile profile,
  List<ProfileServer> servers,
);

/// Updates ONE subscription profile (Dashboard's per-subscription sync
/// button): fired with the header's owning [Profile]. The Dashboard
/// embedding supplies the shared direct/whitelist choice flow; with no
/// callback (standalone usage) subscription headers show no update
/// button.
typedef SubscriptionUpdateCallback = Future<void> Function(Profile profile);

/// Small rounded badge showing a delay measurement result.
class DelayBadge extends StatelessWidget {
  const DelayBadge({super.key, this.result, this.testing = false});

  /// Latest measurement for the node, or null when not tested yet.
  final DelayResult? result;

  /// Whether a measurement is currently in flight.
  final bool testing;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    if (testing) {
      return SizedBox(
        width: 44,
        height: 20,
        child: Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          ),
        ),
      );
    }
    final DelayResult? result = this.result;
    if (result == null) {
      // Not measured yet.
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Text(
          '-',
          style: TextStyle(
            color: colorScheme.outline,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    final Color color;
    final String label;
    if (!result.success) {
      color = colorScheme.error;
      label = context.l10n.groupsTimeout;
    } else if (result.delayMs != null && result.delayMs! <= 200) {
      color = GhostStatusColors.of(context).success;
      label = '${result.delayMs} ms';
    } else if (result.delayMs != null && result.delayMs! <= 500) {
      color = GhostStatusColors.of(context).warning;
      label = '${result.delayMs} ms';
    } else {
      color = colorScheme.error;
      label = '${result.delayMs ?? 0} ms';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// One saved profile together with the concrete servers its config offers
/// ([serversFromConfigCached]). Profiles whose config yields nothing are
/// never wrapped in an entry.
class _ProfileServers {
  const _ProfileServers(this.profile, this.servers);

  final Profile profile;
  final List<ProfileServer> servers;
}

/// The entry's effective pick: the stored selection when it still resolves
/// to an offered server, otherwise the first offered server.
String _effectiveTagOf(_ProfileServers entry) {
  return entry.servers.any(
        (ProfileServer server) => server.tag == entry.profile.selectedServer,
      )
      ? entry.profile.selectedServer
      : entry.servers.first.tag;
}

/// Offline server picker: shown on the Groups page while the tunnel is down
/// (the engine's Clash API does not exist yet, so the previously rendered
/// "connect to inspect" empty state is replaced by a usable picker) and
/// embeddable in the Dashboard (`embedded: true`).
///
/// Groups are no longer gated on a running Clash API: the view watches
/// [ProfilesController] directly and lists servers from ALL saved profiles -
/// never just the active one - grouped as:
/// - Every subscription profile (non-empty `remoteUrl`) renders as its own
///   named [ExpansionTile] card (subscriptions are never merged). Every card
///   starts COLLAPSED - including the active subscription's - and carries a
///   stable [ValueKey] derived from the profile id, so expansion state
///   survives provider rebuilds without being transferred between
///   subscriptions.
/// - ALL ordinary profiles (no remote URL) are collected into ONE extra
///   localized 'Ungrouped' card placed after the subscription cards; it
///   starts collapsed too and carries its own stable key.
///
/// The card owning the ACTIVE profile is visibly highlighted in both card
/// types (primary-tinted surface, primary border, filled leading badge,
/// primary title), so the group that owns the selection stands out at a
/// glance even though every card stays collapsed.
///
/// Tapping a row invokes [onServerSelected] with the owning profile and
/// server when supplied; otherwise the pick persists through
/// [ProfilesController.selectServer] (which also makes that profile the
/// active one), so the next connect launches the chosen server.
///
/// Two performance guards keep large subscriptions from stalling the page:
/// - Grouping never re-parses configs per rebuild: the offered servers
///   come from [serversFromConfigCached], so a Dashboard that rebuilds
///   several times a second while connected does not re-decode every
///   saved profile's JSON each time.
/// - An expanded group renders its rows lazily when it is larger than the
///   inline threshold (see [_GroupRows]); a big subscription builds only
///   the visible row window instead of laying out all of its nodes inside
///   the page's scroll view.
///
/// Delay-test controls are optional and supplied by the Dashboard embedding:
/// when [onServerDelayTest] is non-null, the rows of the ACTIVE profile
/// (and only those) get a [DelayBadge] plus a network_check button driving
/// the running engine's Clash API, with results and in-flight markers passed
/// back through [delayResults]/[testingDelays]. The default standalone
/// (GroupsPage offline picker) and disconnected usage supplies none of them:
/// measuring delays needs the live engine, so such rows show no delay UI
/// and behave exactly as before.
class ServerSelectionView extends StatelessWidget {
  const ServerSelectionView({
    super.key,
    this.onServerSelected,
    this.delayResults = const <String, DelayResult>{},
    this.testingDelays = const <String>{},
    this.onServerDelayTest,
    this.onSubscriptionDelayTest,
    this.onSubscriptionUpdate,
  });

  /// Optional async selection handler replacing the default
  /// [ProfilesController.selectServer] persistence; see
  /// [ServerSelectionCallback].
  final ServerSelectionCallback? onServerSelected;

  /// Latest per-tag delay measurements to render in the active profile's
  /// rows ([DelayBadge]); empty means every badge shows its untested '-'
  /// state.
  final Map<String, DelayResult> delayResults;

  /// Tags with a measurement currently in flight: their badge spins and
  /// their button is disabled.
  final Set<String> testingDelays;

  /// Optional per-row delay-test handler (see [ServerDelayTestCallback])
  /// invoked with the tapped row's profile/server; null (the default
  /// standalone/offline usage) keeps every row free of delay UI.
  final ServerDelayTestCallback? onServerDelayTest;
  final SubscriptionDelayTestCallback? onSubscriptionDelayTest;

  /// Optional per-subscription update handler (see
  /// [SubscriptionUpdateCallback]); non-null adds an Icons.sync action on
  /// every subscription group header (active or not); null (the default
  /// standalone usage) shows no update button anywhere.
  final SubscriptionUpdateCallback? onSubscriptionUpdate;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: <Widget>[
        ServerSelectionSliver(
          onServerSelected: onServerSelected,
          delayResults: delayResults,
          testingDelays: testingDelays,
          onServerDelayTest: onServerDelayTest,
          onSubscriptionDelayTest: onSubscriptionDelayTest,
          onSubscriptionUpdate: onSubscriptionUpdate,
        ),
      ],
    );
  }
}

/// Sliver form of the server picker. Group headers and every expanded server
/// row are siblings in ONE lazy [SliverList], so a large subscription shares
/// the page's scroll position instead of opening a scrollable 400 px window
/// inside it. Dashboard embeds this sliver directly in its CustomScrollView;
/// [ServerSelectionView] uses the same sliver for the standalone Groups page.
class ServerSelectionSliver extends StatefulWidget {
  const ServerSelectionSliver({
    super.key,
    this.embedded = false,
    this.onServerSelected,
    this.delayResults = const <String, DelayResult>{},
    this.testingDelays = const <String>{},
    this.onServerDelayTest,
    this.onSubscriptionDelayTest,
    this.onSubscriptionUpdate,
  });

  final bool embedded;
  final ServerSelectionCallback? onServerSelected;
  final Map<String, DelayResult> delayResults;
  final Set<String> testingDelays;
  final ServerDelayTestCallback? onServerDelayTest;
  final SubscriptionDelayTestCallback? onSubscriptionDelayTest;
  final SubscriptionUpdateCallback? onSubscriptionUpdate;

  @override
  State<ServerSelectionSliver> createState() => _ServerSelectionSliverState();
}

class _ServerSelectionSliverState extends State<ServerSelectionSliver> {
  static const String _ungroupedKey = 'ungrouped';
  final Set<String> _expanded = <String>{};

  /// View-only sort mode per subscription profile id; absent means
  /// [ServerSortMode.origin]. Not persisted - a fresh sliver starts in
  /// provider order.
  final Map<String, ServerSortMode> _sortModes = <String, ServerSortMode>{};

  void _toggle(String key) {
    setState(() {
      if (!_expanded.add(key)) {
        _expanded.remove(key);
      }
    });
  }

  void _setSortMode(String profileId, ServerSortMode mode) {
    setState(() {
      _sortModes[profileId] = mode;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ProfilesController controller = context.watch<ProfilesController>();
    final String? activeProfileId = controller.activeProfileId;
    final List<_ProfileServers> subscriptions = <_ProfileServers>[];
    final List<_ProfileServers> ordinary = <_ProfileServers>[];
    for (final Profile profile in controller.profiles) {
      final List<ProfileServer> servers = serversFromConfigCached(
        profile.rawConfig,
      );
      if (servers.isEmpty) continue;
      ((profile.remoteUrl ?? '').isNotEmpty ? subscriptions : ordinary).add(
        _ProfileServers(profile, servers),
      );
    }

    if (subscriptions.isEmpty && ordinary.isEmpty) {
      return const SliverToBoxAdapter(child: _EmptyServersView());
    }

    final EdgeInsets itemMargin = widget.embedded
        ? const EdgeInsets.symmetric(vertical: 4)
        : const EdgeInsets.fromLTRB(12, 4, 12, 4);
    final List<WidgetBuilder> items = <WidgetBuilder>[];

    for (final _ProfileServers entry in subscriptions) {
      final String expansionKey = 'subscription-${entry.profile.id}';
      final bool expanded = _expanded.contains(expansionKey);
      final bool active = entry.profile.id == activeProfileId;
      final ServerSortMode sortMode =
          _sortModes[entry.profile.id] ?? ServerSortMode.origin;
      items.add(
        (BuildContext context) => _FlatGroupHeader(
          cardKey: ValueKey<String>(
            'server-selection-subscription-${entry.profile.id}',
          ),
          title: entry.profile.name,
          // Display-only: the collapsed label never leaks the
          // `?serverDescription=` marker or its Base64 payload.
          subtitle: context.l10n.serverSelectionGroupSubtitle(
            serverDisplayTag(_effectiveTagOf(entry)),
            entry.servers.length,
          ),
          icon: Icons.rss_feed,
          active: active,
          expanded: expanded,
          margin: itemMargin,
          updateKey: ValueKey<String>(
            'subscription-update-${entry.profile.id}',
          ),
          // The per-subscription update button appears on EVERY
          // subscription header (active or not) when a callback exists;
          // its IconButton owns its own tap, so the header does not
          // expand.
          onUpdate: widget.onSubscriptionUpdate == null
              ? null
              : () => widget.onSubscriptionUpdate!(entry.profile),
          sortKey: ValueKey<String>('subscription-sort-${entry.profile.id}'),
          // The per-subscription sort menu is view-only and appears on
          // every subscription header, whether or not update/delay
          // callbacks exist.
          sortMode: sortMode,
          onSortChanged: (ServerSortMode mode) =>
              _setSortMode(entry.profile.id, mode),
          testAllKey: ValueKey<String>(
            'subscription-delay-all-${entry.profile.id}',
          ),
          onTestAll: active && widget.onSubscriptionDelayTest != null
              ? () => widget.onSubscriptionDelayTest!(
                  entry.profile,
                  entry.servers,
                )
              : null,
          testingAll:
              active &&
              entry.servers.any(
                (ProfileServer server) =>
                    widget.testingDelays.contains(server.tag),
              ),
          onTap: () => _toggle(expansionKey),
        ),
      );
      if (expanded) {
        // Rows iterate a freshly sorted COPY; [entry.servers] itself stays in
        // provider order for the effective pick, the count and the test-all
        // callback, so sorting never changes the selection or connection
        // config.
        for (final ProfileServer server in sortProfileServers(
          entry.servers,
          sortMode,
          widget.delayResults,
        )) {
          items.add(
            (BuildContext context) => _FlatServerRow(
              margin: itemMargin,
              child: _ServerTile(
                profile: entry.profile,
                server: server,
                selected: active && server.tag == _effectiveTagOf(entry),
                subtitle: server.type,
                onServerSelected: widget.onServerSelected,
                onServerDelayTest: active ? widget.onServerDelayTest : null,
                delayResults: widget.delayResults,
                testingDelays: widget.testingDelays,
              ),
            ),
          );
        }
      }
    }

    if (ordinary.isNotEmpty) {
      _ProfileServers? activeOrdinary;
      final List<(_ProfileServers, ProfileServer)> rows =
          <(_ProfileServers, ProfileServer)>[];
      for (final _ProfileServers entry in ordinary) {
        if (entry.profile.id == activeProfileId) activeOrdinary = entry;
        for (final ProfileServer server in entry.servers) {
          rows.add((entry, server));
        }
      }
      final bool expanded = _expanded.contains(_ungroupedKey);
      items.add(
        (BuildContext context) => _FlatGroupHeader(
          cardKey: const ValueKey<String>('server-selection-ungrouped'),
          title: context.l10n.serverSelectionUngrouped,
          // Display-only: the collapsed label never leaks the
          // `?serverDescription=` marker or its Base64 payload.
          subtitle: context.l10n.serverSelectionGroupSubtitle(
            activeOrdinary == null
                ? context.l10n.groupsNothingSelected
                : serverDisplayTag(_effectiveTagOf(activeOrdinary)),
            rows.length,
          ),
          icon: Icons.folder_open_outlined,
          active: activeOrdinary != null,
          expanded: expanded,
          margin: itemMargin,
          updateKey: null,
          // Ordinary (non-subscription) profiles get no update button.
          onUpdate: null,
          sortKey: null,
          // ...and no per-subscription sort menu either.
          sortMode: null,
          onSortChanged: null,
          testAllKey: null,
          onTestAll: null,
          testingAll: false,
          onTap: () => _toggle(_ungroupedKey),
        ),
      );
      if (expanded) {
        for (final (_ProfileServers entry, ProfileServer server) in rows) {
          final bool active = entry.profile.id == activeProfileId;
          items.add(
            (BuildContext context) => _FlatServerRow(
              margin: itemMargin,
              child: _ServerTile(
                profile: entry.profile,
                server: server,
                selected: active && server.tag == _effectiveTagOf(entry),
                subtitle: '${server.type} - ${entry.profile.name}',
                onServerSelected: widget.onServerSelected,
                onServerDelayTest: active ? widget.onServerDelayTest : null,
                delayResults: widget.delayResults,
                testingDelays: widget.testingDelays,
              ),
            ),
          );
        }
      }
    }

    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) => items[index](context),
    );
  }
}

class _FlatGroupHeader extends StatelessWidget {
  const _FlatGroupHeader({
    required this.cardKey,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.active,
    required this.expanded,
    required this.margin,
    required this.updateKey,
    required this.onUpdate,
    required this.sortKey,
    required this.sortMode,
    required this.onSortChanged,
    required this.testAllKey,
    required this.onTestAll,
    required this.testingAll,
    required this.onTap,
  });

  final Key cardKey;
  final String title;
  final String subtitle;
  final IconData icon;
  final bool active;
  final bool expanded;
  final EdgeInsets margin;

  /// Key of the per-subscription update [IconButton]
  /// (`subscription-update-<profileId>`); null on headers without an
  /// update action (e.g. the Ungrouped card).
  final Key? updateKey;

  /// The update action of a subscription header; null removes the button
  /// (the header stays update-less, exactly like before the feature).
  final VoidCallback? onUpdate;

  /// Key of the per-subscription sort [PopupMenuButton]
  /// (`subscription-sort-<profileId>`); null on headers without sorting
  /// (the Ungrouped card).
  final Key? sortKey;

  /// Current view-only ordering of this subscription's rows; null removes
  /// the sort menu (the Ungrouped card has no per-subscription ordering).
  final ServerSortMode? sortMode;

  /// Applies a newly picked ordering to this subscription's rows.
  final ValueChanged<ServerSortMode>? onSortChanged;

  final Key? testAllKey;
  final VoidCallback? onTestAll;
  final bool testingAll;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      key: cardKey,
      margin: margin,
      elevation: 0,
      color: active
          ? colors.primaryContainer.withValues(alpha: 0.35)
          : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: GhostShape.mediumRadius,
        side: active
            ? BorderSide(
                color: colors.primary.withValues(alpha: 0.6),
                width: 1.5,
              )
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        leading: _groupLeadingBadge(colors, icon, active: active),
        title: Text(
          title,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: active ? colors.primary : null,
          ),
        ),
        subtitle: Text(
          subtitle,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // The per-subscription update action (before the test-all and
            // chevron controls); the IconButton handles its own tap, so
            // tapping it never expands the header.
            if (onUpdate != null)
              IconButton(
                key: updateKey,
                tooltip: context.l10n.profilesUpdateSubscription,
                icon: const Icon(Icons.sync),
                onPressed: onUpdate,
              ),
            if (sortMode != null && onSortChanged != null)
              PopupMenuButton<ServerSortMode>(
                key: sortKey,
                tooltip: context.l10n.serverSortTooltip,
                icon: const Icon(Icons.sort),
                initialValue: sortMode,
                onSelected: onSortChanged,
                itemBuilder: (BuildContext menuContext) =>
                    <PopupMenuEntry<ServerSortMode>>[
                      CheckedPopupMenuItem<ServerSortMode>(
                        value: ServerSortMode.origin,
                        checked: sortMode == ServerSortMode.origin,
                        child: Text(menuContext.l10n.serverSortOrigin),
                      ),
                      CheckedPopupMenuItem<ServerSortMode>(
                        value: ServerSortMode.ping,
                        checked: sortMode == ServerSortMode.ping,
                        child: Text(menuContext.l10n.serverSortPing),
                      ),
                      CheckedPopupMenuItem<ServerSortMode>(
                        value: ServerSortMode.name,
                        checked: sortMode == ServerSortMode.name,
                        child: Text(menuContext.l10n.serverSortName),
                      ),
                    ],
              ),
            if (onTestAll != null)
              IconButton(
                key: testAllKey,
                tooltip: context.l10n.groupsTestAllTooltip,
                icon: const Icon(Icons.speed_outlined),
                onPressed: testingAll ? null : onTestAll,
              ),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: const Duration(milliseconds: 180),
              child: const Icon(Icons.expand_more),
            ),
          ],
        ),
        onTap: onTap,
      ),
    );
  }
}

class _FlatServerRow extends StatelessWidget {
  const _FlatServerRow({required this.margin, required this.child});
  final EdgeInsets margin;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      // Server rows and subscription headers use exactly the same outer
      // spacing, so an expanded group keeps one consistent vertical rhythm.
      margin: margin,
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: GhostShape.mediumRadius,
      ),
      // Let the selected tile paint through the complete card while keeping
      // that paint clipped to the shared rounded outline.
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// Small rounded, tinted badge for a group card's leading icon: a subtle
/// primary wash that reads in both themes over the low card surface. With
/// [active] the badge fills solid with the primary color (on-primary icon)
/// instead, so the card owning the active profile reads at a glance.
Widget _groupLeadingBadge(
  ColorScheme colorScheme,
  IconData icon, {
  bool active = false,
}) {
  return Container(
    width: 40,
    height: 40,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: active
          ? colorScheme.primary
          : colorScheme.primary.withValues(alpha: 0.10),
      borderRadius: GhostShape.mediumRadius,
    ),
    child: Icon(
      icon,
      size: 20,
      color: active ? colorScheme.onPrimary : colorScheme.primary,
    ),
  );
}

/// One selectable server row: check/circle leading icon (a server counts as
/// selected only when its profile is ACTIVE and the tag matches its
/// profile's effective pick), the clean display tag ([serverDisplayTag],
/// marker and Base64 description payload stripped) as the title, and an
/// onTap that either invokes the supplied [onServerSelected] handler (which
/// then owns persistence) or, by default, persists the pick through
/// [ProfilesController.selectServer] - which also makes the row's profile
/// active for the next launch. Unawaited in both cases: persistence
/// completes via the controllers' notifications.
///
/// The subtitle row places the decoded description
/// ([serverDescriptionOf]) left and the protocol/pick label right; with no
/// description the label is still flush right. Both halves render
/// DISPLAY-ONLY strings: everything functional keys on the raw [ProfileServer.tag].
class _ServerTile extends StatelessWidget {
  const _ServerTile({
    required this.profile,
    required this.server,
    required this.selected,
    required this.subtitle,
    required this.onServerSelected,
    required this.onServerDelayTest,
    required this.delayResults,
    required this.testingDelays,
  });

  final Profile profile;
  final ProfileServer server;
  final bool selected;
  final String subtitle;

  /// The handler supplied to the root view, or null to restore the default
  /// [ProfilesController.selectServer] action.
  final ServerSelectionCallback? onServerSelected;

  /// Per-row delay-test handler (see [ServerDelayTestCallback]); non-null
  /// ONLY when this row's profile is the active one AND the root view
  /// received a callback - null keeps the row without any trailing delay
  /// UI, exactly like before the feature.
  final ServerDelayTestCallback? onServerDelayTest;

  /// Latest measurement for this row's tag, rendered by [DelayBadge].
  final Map<String, DelayResult> delayResults;

  /// Whether this row's tag is currently being measured: the button is
  /// disabled while in flight.
  final Set<String> testingDelays;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ServerDelayTestCallback? delayTest = onServerDelayTest;
    // Display-only split of the raw tag: a clean title plus an optional
    // decoded description. Selection, delay callbacks and every key below
    // keep working on the RAW tag.
    final String? description = serverDescriptionOf(server.tag);
    // The selected background still covers the whole server element; the
    // 16dp content inset matches the subscription headers and Dashboard's
    // other cards. The parent card owns margin, radius and clipping.
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      shape: const RoundedRectangleBorder(
        borderRadius: GhostShape.mediumRadius,
      ),
      selected: selected,
      selectedTileColor: colorScheme.primaryContainer.withValues(alpha: 0.45),
      leading: Icon(
        selected ? Icons.check_circle : Icons.circle_outlined,
        color: selected ? colorScheme.primary : colorScheme.outline,
        size: 22,
      ),
      title: Text(
        serverDisplayTag(server.tag),
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      subtitle: Row(
        children: <Widget>[
          if (description == null)
            // No description: an expanded empty gap keeps the protocol
            // subtitle flush right even on its own.
            const Spacer()
          else ...<Widget>[
            Expanded(
              child: Text(
                description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      // Trailing delay controls only when this row is allowed to test:
      // the badge plus the network_check button, mirroring the Groups
      // page's per-member row.
      trailing: delayTest == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                DelayBadge(
                  result: delayResults[server.tag],
                  testing: testingDelays.contains(server.tag),
                ),
                IconButton(
                  key: ValueKey<String>(
                    'server-delay-${profile.id}-${server.tag}',
                  ),
                  tooltip: context.l10n.groupsTestDelayTooltip,
                  icon: const Icon(Icons.network_check, size: 20),
                  color: colorScheme.onSurfaceVariant,
                  // Disabled while this row's own test is in flight.
                  onPressed: testingDelays.contains(server.tag)
                      ? null
                      : () => unawaited(delayTest(profile, server)),
                ),
              ],
            ),
      onTap: () {
        // With a supplied callback, that callback owns persistence (and any
        // connected-time handling); otherwise the default store write
        // through the controller applies.
        final ServerSelectionCallback? handler = onServerSelected;
        if (handler != null) {
          unawaited(handler(profile, server));
        } else {
          unawaited(
            context.read<ProfilesController>().selectServer(
              profile.id,
              server.tag,
            ),
          );
        }
      },
    );
  }
}

/// Empty state: no saved profile offers a selectable server. Renders
/// correctly both standalone (fills the page body) and embedded
/// (shrink-wrapped inside a parent scroll view).
class _EmptyServersView extends StatelessWidget {
  const _EmptyServersView();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      // Modest breathing room so the state never looks glued to the edges,
      // either standalone (fills the page body) or embedded (shrink-wrapped
      // inside a parent scroll view).
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // The icon sits in a small low-emphasis circular container so it
            // reads as an intentional placeholder, not floating text.
            Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.dns_outlined,
                size: 30,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Text(context.l10n.serverSelectionEmpty),
            const SizedBox(height: 4),
            Text(
              context.l10n.serverSelectionEmptyHint,
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
