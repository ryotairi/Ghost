// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import '../backend/clash_api_client.dart';
import '../backend/connection_probe.dart';
import '../backend/platform_capabilities.dart';
import '../backend/app_settings.dart';
import '../backend/profile_store.dart';
import '../backend/server_selection.dart';
import '../backend/subscription_info.dart';
import '../backend/url_opener.dart';
import '../controllers/connection_controller.dart';
import '../controllers/profiles_controller.dart';
import '../controllers/settings_controller.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/l10n.dart';
import 'profiles_page.dart';
import 'desktop_content.dart';
import 'server_selection_view.dart';
import 'shell_navigation.dart';

/// Dashboard: optional subscription details and expandable statistics sit
/// above the profiles section and its offline picker ([ServerSelectionView],
/// embedded). [ConnectionPanel] owns only the VPN action and connection state.
/// While the tunnel is live, the ACTIVE profile's picker rows
/// additionally carry per-server delay controls (GroupsPage-style badge +
/// network_check button, results dropped whenever the active profile or the
/// [ClashApiClient] instance changes). Profile/server management (add,
/// update-all, full profile list) and the live groups/delay pages are
/// reached through pushed routes.
///
/// Selection behavior is centralized in [_DashboardPageState._selectServer]:
/// while the tunnel is live and the tapped profile is already the active
/// one, the pick is applied to the RUNNING engine first (Clash API selector
/// write, or a persist + restart for custom `route.final`-to-leaf configs);
/// otherwise the pick simply persists through
/// [ProfilesController.selectServer] (the prestart choice, and the tunnel
/// restarts through the existing active-id listener when it changes the
/// active profile).
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    this.urlOpener = defaultUrlOpener,
    this.connectionProbe = probeCurrentConnection,
    this.showConnectionPanel = true,
  });

  /// Opens the active subscription's portal/support links through the
  /// platform ([defaultUrlOpener]); injectable in tests.
  final UrlOpener urlOpener;

  /// Public egress lookup; injectable so widget tests never use the network.
  final ConnectionProbe connectionProbe;

  /// Whether this page owns its floating VPN panel. The app shell disables
  /// this copy and installs one shared panel above every destination instead.
  final bool showConnectionPanel;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  bool _showStats = false;

  /// Chip-selected server group; null means "follow the active profile, then
  /// the first group". A profile id or [serverSelectionUngroupedId].
  String? _selectedGroupId;

  /// Probe URL for the per-server delay tests (configurable in Settings,
  /// defaults to [AppSettings.defaultDelayTestUrl]).
  static const int _subscriptionTestConcurrency = 6;

  /// Result reported when a limiter wrapper's chain has no testable hop
  /// (see [delayProbeTagForServer]): the badge only renders the failure
  /// state, so the message is diagnostic.
  static const DelayResult _untestableDelay = DelayResult(
    success: false,
    message: 'This layer has no testable outbound behind it.',
  );

  /// Latest per-tag delay measurements for the ACTIVE profile's picker rows.
  final Map<String, DelayResult> _delays = <String, DelayResult>{};

  /// Tags with a measurement currently in flight.
  final Set<String> _testing = <String>{};

  /// Profile id the cached delay results were measured under: part one of
  /// the cache key watched in [build].
  String? _lastProfileId;

  /// Client instance the cached delay results came through: part two of the
  /// cache key (a new tunnel always means a new engine).
  ClashApiClient? _lastClient;

  /// Dashboard-side server selection (mirrored from the Groups page's
  /// connected-time handling). See the [DashboardPage] doc comment.
  Future<void> _selectServer(Profile profile, ProfileServer server) async {
    // Captured before the awaits below so no context lookup happens
    // across an async gap.
    final ProfilesController profiles = context.read<ProfilesController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
    final ClashApiClient? client = connection.client;
    final String tag = server.tag.trim();
    if (client != null && profiles.activeProfileId == profile.id) {
      // Live tunnel serving THIS profile's config: apply the pick to the
      // running engine before (or instead of) persisting it.
      final String? selector = selectorTagForSelected(profile.rawConfig, tag);
      if (selector != null) {
        try {
          await client.selectProxy(selector, tag);
        } catch (error) {
          // A failed API selection is never persisted; the engine keeps its
          // previous member.
          if (!mounted) {
            return;
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.groupsSelectionFailed('$error')),
            ),
          );
          return;
        }
        if (!mounted) {
          return;
        }
        // Success: persist the pick. Same profile id, so
        // [ProfilesController.selectServer] only stores it (no restart) -
        // this keeps the live selection and sing-box's cache_file in sync
        // with the app's saved state.
        await profiles.selectServer(profile.id, tag);
        return;
      }
      // Custom route.final-to-leaf shape: the selection lives in the config
      // itself (no API call can apply it), so persist FIRST and then
      // bounce the existing tunnel so the changed route.final applies.
      await profiles.selectServer(profile.id, tag);
      if (!mounted) {
        return;
      }
      await connection.stop();
      if (!mounted) {
        return;
      }
      await connection.start();
      return;
    }
    // Disconnected (the pick is the next-start choice), or a different
    // profile during a connection (selectServer makes it active and the
    // ConnectionController's active-id listener restarts the tunnel).
    await profiles.selectServer(profile.id, tag);
  }

  /// One picker row's per-server delay test (mirrored from the Groups
  /// page's per-member measurement, without the test-all machinery): calls
  /// [ClashApiClient.getProxyDelay] for the tapped row's tag while the
  /// tunnel is live and the row's profile is STILL the active one, then
  /// parks the result for [ServerSelectionView]'s badge. Limiter wrapper
  /// rows are probed through their first testable hop
  /// ([delayProbeTagForServer]) because a direct delay test would crash the
  /// engine; the result is still stored under the row's own tag.
  ///
  /// Every post-await state write re-validates mounted, the captured client
  /// and the active profile id, so a completion that races a tunnel restart
  /// or a profile switch can never populate the new profile's/engine's
  /// cache (that one is dropped and rebuilt through the [build] keys).
  Future<void> _testServerDelay(Profile profile, ProfileServer server) async {
    final ProfilesController profiles = context.read<ProfilesController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
    final String delayTestUrl = context
        .read<SettingsController>()
        .settings
        .effectiveDelayTestUrl;
    final ClashApiClient? client = connection.client;
    final String tag = server.tag;
    if (client == null || profiles.activeProfileId != profile.id) {
      return;
    }
    if (_testing.contains(tag)) {
      return;
    }
    setState(() {
      _testing.add(tag);
    });
    // A limiter wrapper cannot be delay-tested directly (the engine can
    // crash on the missing inbound flow metadata); probe the first real hop
    // of its chain and park the result under the wrapper's own tag. The
    // persisted server selection is applied first so a custom config's
    // chain resolves exactly like the running engine.
    final String resolvedConfig = ensureSelectedServer(
      profile.rawConfig,
      selectedServer: profile.selectedServer,
    );
    final String? probeTag = delayProbeTagForServer(resolvedConfig, tag);
    try {
      final DelayResult result = probeTag == null
          ? _untestableDelay
          : await client.getProxyDelay(probeTag, url: delayTestUrl);
      if (!_validCompletion(connection, client, profiles, profile.id)) {
        return;
      }
      setState(() {
        _delays[tag] = result;
        _testing.remove(tag);
      });
    } on Exception catch (error) {
      if (!_validCompletion(connection, client, profiles, profile.id)) {
        return;
      }
      // Same shape as the Groups page's per-member failure handling.
      setState(() {
        _delays[tag] = DelayResult(success: false, message: '$error');
        _testing.remove(tag);
      });
    }
  }

  /// Tests every server of the active subscription with a bounded worker
  /// pool. Each probe updates [_delays] and removes its own spinner as soon
  /// as it completes; there is deliberately no Future.wait-level batch state
  /// write, so visible rows stream results instead of waiting for the slowest
  /// server in the subscription.
  Future<void> _testSubscriptionDelays(
    Profile profile,
    List<ProfileServer> servers,
  ) async {
    final ProfilesController profiles = context.read<ProfilesController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
    final String delayTestUrl = context
        .read<SettingsController>()
        .settings
        .effectiveDelayTestUrl;
    final ClashApiClient? client = connection.client;
    if (client == null || profiles.activeProfileId != profile.id) return;
    final List<ProfileServer> queue = servers
        .where((ProfileServer server) => !_testing.contains(server.tag))
        .toList(growable: false);
    if (queue.isEmpty) return;
    setState(() {
      _testing.addAll(queue.map((ProfileServer server) => server.tag));
    });
    // Resolve wrapper tags once for the whole batch: the actual probe goes
    // to the first testable hop, the result is stored under the row's tag.
    // The persisted selection is applied first so the chain matches the
    // running engine.
    final Map<String, String?> probeTags = delayProbeTagsForServers(
      ensureSelectedServer(
        profile.rawConfig,
        selectedServer: profile.selectedServer,
      ),
      queue.map((ProfileServer server) => server.tag),
    );
    final int workers = queue.length < _subscriptionTestConcurrency
        ? queue.length
        : _subscriptionTestConcurrency;
    await Future.wait(<Future<void>>[
      for (int offset = 0; offset < workers; offset++)
        _measureSubscriptionQueue(
          queue,
          offset,
          profile,
          client,
          connection,
          profiles,
          delayTestUrl,
          probeTags,
        ),
    ]);
  }

  /// Tests a subscription while DISCONNECTED through a temporary probe
  /// engine. The controller owns the engine lifecycle; this page only
  /// streams tags through [_testing]/[_delays] and clears its own spinners
  /// when the session ends (completed, failed or canceled by a connect).
  Future<void> _testSubscriptionOffline(
    Profile profile,
    List<ProfileServer> servers,
  ) async {
    final ConnectionController connection = context
        .read<ConnectionController>();
    final String delayTestUrl = context
        .read<SettingsController>()
        .settings
        .effectiveDelayTestUrl;
    final Set<String> tags = <String>{
      for (final ProfileServer server in servers) server.tag,
    };
    if (tags.isEmpty || connection.isProbing) {
      return;
    }
    setState(() {
      for (final String tag in tags) {
        _delays.remove(tag);
      }
      _testing.addAll(tags);
    });
    try {
      await connection.probeSubscriptionServers(
        profile,
        servers,
        delayTestUrl: delayTestUrl,
        onResult: (String tag, DelayResult result) {
          if (!mounted) {
            return;
          }
          setState(() => _delays[tag] = result);
        },
      );
    } on Exception catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.groupsOfflineTestFailed('$error'))),
      );
    } finally {
      if (mounted) {
        setState(() => _testing.removeAll(tags));
      }
    }
  }

  Future<void> _measureSubscriptionQueue(
    List<ProfileServer> queue,
    int offset,
    Profile profile,
    ClashApiClient client,
    ConnectionController connection,
    ProfilesController profiles,
    String delayTestUrl,
    Map<String, String?> probeTags,
  ) async {
    for (
      int index = offset;
      index < queue.length;
      index += _subscriptionTestConcurrency
    ) {
      final String tag = queue[index].tag;
      final String? probeTag = probeTags[tag];
      try {
        final DelayResult result = probeTag == null
            ? _untestableDelay
            : await client.getProxyDelay(probeTag, url: delayTestUrl);
        if (!_validCompletion(connection, client, profiles, profile.id)) return;
        setState(() {
          _delays[tag] = result;
          _testing.remove(tag);
        });
      } on Exception catch (error) {
        if (!_validCompletion(connection, client, profiles, profile.id)) return;
        setState(() {
          _delays[tag] = DelayResult(success: false, message: '$error');
          _testing.remove(tag);
        });
      }
    }
  }

  /// Post-await guard for [_testServerDelay]: the state write is allowed
  /// only while the widget is still mounted, the SAME engine client is
  /// running (identical instances - a restarted tunnel always rebuilds the
  /// client), and the active profile is unchanged (this test's measurements
  /// belong to that profile's tags only).
  bool _validCompletion(
    ConnectionController connection,
    ClashApiClient capturedClient,
    ProfilesController profiles,
    String profileId,
  ) {
    return mounted &&
        identical(connection.client, capturedClient) &&
        profiles.activeProfileId == profileId;
  }

  void _pushProfiles() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const ProfilesPage(),
      ),
    );
  }

  /// The per-subscription sync button's handler (every subscription group
  /// header): opens the shared direct/whitelist choice flow for the
  /// tapped subscription profile ([updateSubscription]).
  Future<void> _updateSubscriptionProfile(Profile profile) {
    return updateSubscription(context, profile);
  }

  void _toggleStats() {
    setState(() => _showStats = !_showStats);
  }

  /// Keeps a valid chip selection: the explicitly picked group, else the
  /// active profile's group, else the first available group.
  String? _resolveSelectedGroupId(
    List<ServerGroup> groups,
    String? activeProfileId,
  ) {
    final String? selected = _selectedGroupId;
    if (selected != null &&
        groups.any((ServerGroup group) => group.id == selected)) {
      return selected;
    }
    if (activeProfileId != null &&
        groups.any((ServerGroup group) => group.id == activeProfileId)) {
      return activeProfileId;
    }
    return groups.isEmpty ? null : groups.first.id;
  }

  @override
  Widget build(BuildContext context) {
    final ProfilesController profilesController = context
        .watch<ProfilesController>();
    final ConnectionController controller = context
        .watch<ConnectionController>();
    final String? activeProfileId = profilesController.activeProfileId;
    final List<ServerGroup> groups = serverGroupsFromProfiles(
      profilesController.profiles,
    );
    final String? selectedGroupId = _resolveSelectedGroupId(
      groups,
      activeProfileId,
    );
    Profile? selectedProfile;
    if (selectedGroupId != null &&
        selectedGroupId != serverSelectionUngroupedId) {
      for (final Profile profile in profilesController.profiles) {
        if (profile.id == selectedGroupId) {
          selectedProfile = profile;
          break;
        }
      }
    }
    // Configs without selectable servers still have an active profile whose
    // subscription card must remain visible even though it has no group chip.
    if (selectedProfile == null && groups.isEmpty) {
      selectedProfile = profilesController.activeProfile;
    }

    // Profile or engine changed: the cached delay results belong to another
    // profile's tags or came through the previous tunnel's client - drop
    // them together with the in-flight markers (mirrors the Groups page's
    // cache keys).
    if (!identical(controller.client, _lastClient) ||
        activeProfileId != _lastProfileId) {
      _lastClient = controller.client;
      _lastProfileId = activeProfileId;
      _delays.clear();
      _testing.clear();
    }

    return Scaffold(
      extendBody: widget.showConnectionPanel,
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        // Product name in the page header; the navigation destination keeps
        // its localized Dashboard/Обзор label.
        title: const Text('Ghost'),
        // Match the 16dp content inset below. Without this the last action's
        // 48dp tap target reaches the window edge while page content stops
        // 16dp earlier, making the two rows visibly misaligned.
        actionsPadding: const EdgeInsets.only(right: 16),
        actions: <Widget>[
          IconButton(
            tooltip: context.l10n.profilesUpdateAll,
            icon: const Icon(Icons.sync),
            onPressed: () => updateAllSubscriptions(context),
          ),
          IconButton(
            tooltip: context.l10n.profilesAdd,
            icon: const Icon(Icons.add),
            onPressed: () => showAddProfileDialog(context),
          ),
          IconButton(
            onPressed: _pushProfiles,
            tooltip: context.l10n.dashboardManageProfiles,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
      body: DesktopContent(
        child: SafeArea(
          // The floating panel owns bottom inset handling. Applying SafeArea
          // here too would cancel Scaffold.extendBody and make the dock look
          // attached.
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              // Keep the server list pull-to-refresh gesture; live connection
              // values themselves arrive through the shared panel's controller.
              await Future<void>.delayed(const Duration(milliseconds: 100));
            },
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              slivers: <Widget>[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: ServerSelectionChips(
                      groups: groups,
                      selectedGroupId: selectedGroupId,
                      onSelected: (String id) {
                        setState(() => _selectedGroupId = id);
                      },
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverList.list(
                    children: <Widget>[
                      _ActiveSubscriptionCard(
                        urlOpener: widget.urlOpener,
                        profile: selectedProfile,
                      ),
                      _StatsToggleCard(
                        expanded: _showStats,
                        onTap: _toggleStats,
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 250),
                        curve: Easing.emphasizedDecelerate,
                        alignment: Alignment.topCenter,
                        child: _showStats
                            ? Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: _StatsPanel(controller: controller),
                              )
                            : const SizedBox(width: double.infinity),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: ServerSelectionSliver(
                    embedded: true,
                    flatMode: true,
                    selectedGroupId: selectedGroupId,
                    onServerSelected: _selectServer,
                    delayResults: _delays,
                    testingDelays: _testing,
                    // The per-server ping controls exist only while the engine
                    // is live; the view further confines them to the active
                    // profile's rows.
                    onServerDelayTest: controller.client == null
                        ? null
                        : _testServerDelay,
                    onSubscriptionDelayTest: controller.client == null
                        ? null
                        : _testSubscriptionDelays,
                    // With no tunnel there is no Clash API; the controller
                    // runs a temporary probe engine instead. Disabled while
                    // that session is already active.
                    onOfflineSubscriptionTest:
                        controller.status == ConnectionStatus.disconnected &&
                            !controller.isProbing
                        ? _testSubscriptionOffline
                        : null,
                    // The per-subscription sync button opens the shared
                    // direct/whitelist update choice flow.
                    onSubscriptionUpdate: _updateSubscriptionProfile,
                  ),
                ),
                const SliverToBoxAdapter(
                  child: SizedBox(
                    key: ValueKey<String>('dashboard-connection-clearance'),
                    height: ConnectionPanel.listBottomClearance,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: widget.showConnectionPanel
          ? ConnectionPanel(connectionProbe: widget.connectionProbe)
          : null,
    );
  }
}

/// Floating Material 3 connection dock shared by every shell destination.
///
/// The compact row always exposes the connection state and the VPN action.
/// The public-egress check and errors live here too. Subscription metadata and
/// statistics stay at the top of the Dashboard, above Profiles.
class ConnectionPanel extends StatefulWidget {
  const ConnectionPanel({
    super.key,
    this.connectionProbe = probeCurrentConnection,
  });

  /// Bottom space reserved by scrollable page content so the floating dock
  /// never makes the final rows impossible to read or tap.
  static const double listBottomClearance = shellFloatingPanelClearance;

  final ConnectionProbe connectionProbe;

  @override
  State<ConnectionPanel> createState() => _ConnectionPanelState();
}

class _ConnectionPanelState extends State<ConnectionPanel> {
  bool _probingConnection = false;
  ConnectionProbeResult? _connectionProbeResult;

  Future<void> _probeConnection(LocalInbound? inbound) async {
    if (_probingConnection || inbound == null) return;
    setState(() => _probingConnection = true);
    try {
      final ConnectionProbeResult result = await widget.connectionProbe(
        inbound,
      );
      if (!mounted) return;
      setState(() {
        _connectionProbeResult = result;
        _probingConnection = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _probingConnection = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.dashboardConnectionCheckFailed('$error')),
        ),
      );
    }
  }

  String _connectionProbeLabel(ConnectionProbeResult? result) {
    if (result == null) {
      return context.l10n.dashboardCheckConnection;
    }
    if (result.country.isEmpty) {
      return result.ip;
    }
    return context.l10n.dashboardConnectionResult(result.ip, result.country);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    final ConnectionController controller = context
        .watch<ConnectionController>();
    final LocalInbound? probeInbound = connectionProbeInbound(
      context.watch<SettingsController>().settings.localInbounds,
    );
    final bool showProbe =
        controller.client != null &&
        probeInbound != null &&
        PlatformCapabilities.current.supportsConnectionProbe;
    return Stack(
      children: <Widget>[
        // Scrim strictly under the dock: it darkens the background in the
        // panel's footprint (margins, rounded corners, safe-area strip) and
        // does not paint a band above the card.
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    colorScheme.scrim.withValues(alpha: 0),
                    colorScheme.scrim.withValues(alpha: dark ? 0.32 : 0.10),
                  ],
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Material(
                key: const ValueKey<String>('vpn-connection-panel'),
                color: colorScheme.surfaceContainerHigh,
                elevation: 6,
                shadowColor: colorScheme.shadow.withValues(alpha: 0.35),
                shape: const RoundedRectangleBorder(
                  borderRadius: GhostShape.extraLargeRadius,
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _ConnectionSummary(
                        controller: controller,
                        probeLabel: showProbe
                            ? _connectionProbeLabel(_connectionProbeResult)
                            : null,
                        showProbeResult: _connectionProbeResult != null,
                        probing: _probingConnection,
                        onProbe: () => _probeConnection(probeInbound),
                      ),
                      if (controller.error != null) ...<Widget>[
                        const SizedBox(height: 8),
                        _ErrorCard(message: controller.error!),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ConnectionSummary extends StatelessWidget {
  const _ConnectionSummary({
    required this.controller,
    required this.probeLabel,
    required this.showProbeResult,
    required this.probing,
    required this.onProbe,
  });

  final ConnectionController controller;
  final String? probeLabel;
  final bool showProbeResult;
  final bool probing;
  final VoidCallback onProbe;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ConnectionStatus status = controller.status;
    final bool connected = status == ConnectionStatus.connected;
    final Profile? activeProfile = context
        .watch<ProfilesController>()
        .activeProfile;
    final Duration? uptime = controller.uptime;
    final Color statusColor = connected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;
    final String statusLabel = switch (status) {
      ConnectionStatus.disconnected => context.l10n.dashboardStatusDisconnected,
      ConnectionStatus.connecting => context.l10n.dashboardStatusConnecting,
      ConnectionStatus.connected => context.l10n.dashboardStatusConnected,
    };
    final String? probeLabel = this.probeLabel;
    final String? activeServer = activeProfile == null
        ? null
        : effectiveServerTag(
            activeProfile.rawConfig,
            activeProfile.selectedServer,
          );
    final String? subtitle = showProbeResult
        ? probeLabel
        : activeServer == null
        ? null
        : serverDisplayTag(activeServer);
    final String traffic =
        '↓ ${formatRate(controller.downRate)}  ↑ ${formatRate(controller.upRate)}';
    final String metrics = connected && uptime != null
        ? '$traffic   ${formatUptime(uptime)}'
        : traffic;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return Row(
          children: <Widget>[
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleLarge?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (subtitle != null)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          const SizedBox(height: 2),
                          Text(
                            metrics,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (probeLabel != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Tooltip(
                        message: probeLabel,
                        child: IconButton.filledTonal(
                          key: const ValueKey<String>(
                            'connection-probe-button',
                          ),
                          onPressed: probing ? null : onProbe,
                          constraints: const BoxConstraints.tightFor(
                            width: 48,
                            height: 48,
                          ),
                          icon: probing
                              ? const SizedBox(
                                  key: ValueKey<String>(
                                    'connection-probe-busy',
                                  ),
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.signal_cellular_alt_outlined),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            _VpnControl(
              controller: controller,
              compact: constraints.maxWidth < 420,
            ),
          ],
        );
      },
    );
  }
}

class _VpnControl extends StatelessWidget {
  const _VpnControl({required this.controller, required this.compact});

  final ConnectionController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ConnectionStatus status = controller.status;
    final bool connected = status == ConnectionStatus.connected;
    final bool connecting = status == ConnectionStatus.connecting;
    final String label = connected
        ? context.l10n.dashboardDisconnect
        : connecting
        ? context.l10n.dashboardStarting
        : context.l10n.dashboardConnect;
    final Widget icon = connecting
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            connected ? Icons.stop_rounded : Icons.power_settings_new,
            size: 24,
          );
    final VoidCallback? onPressed = connecting
        ? null
        : () => unawaited(connected ? controller.stop() : controller.start());

    return Tooltip(
      message: label,
      child: FilledButton(
        key: const ValueKey<String>('vpn-connect-button'),
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: connected
              ? colorScheme.errorContainer
              : colorScheme.primary,
          foregroundColor: connected
              ? colorScheme.onErrorContainer
              : colorScheme.onPrimary,
          minimumSize: Size(compact ? 64 : 96, 56),
          padding: EdgeInsets.symmetric(horizontal: compact ? 16 : 24),
          shape: const StadiumBorder(),
        ),
        child: icon,
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Card(
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: <Widget>[
            Icon(Icons.error_outline, color: colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact card above Profiles that toggles the detailed statistics panel.
class _StatsToggleCard extends StatelessWidget {
  const _StatsToggleCard({required this.expanded, required this.onTap});

  final bool expanded;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Card(
      margin: EdgeInsets.zero,
      color: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.groupRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.bar_chart,
                size: 20,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.l10n.dashboardStats,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 180),
                child: Icon(
                  Icons.expand_more,
                  size: 20,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The compact statistics panel behind the Statistics toggle: ONE small
/// card with the live upload/download rates and cumulative totals in two
/// body-small columns (each label carrying its small arrow icon), plus thin
/// rows for uptime and the connection count.
/// Replaces the old rate cards + session card stack.
class _StatsPanel extends StatelessWidget {
  const _StatsPanel({required this.controller});

  final ConnectionController controller;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final AppLocalizations l10n = context.l10n;
    final Duration? uptime = controller.uptime;
    return Card(
      margin: EdgeInsets.zero,
      color: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.groupRadius),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: _rateColumn(
                    colorScheme,
                    textTheme,
                    icon: Icons.arrow_upward,
                    label: l10n.dashboardUpload,
                    rate: formatRate(controller.upRate),
                    total: l10n.dashboardTotalLabel(
                      formatBytes(controller.uploadTotal),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _rateColumn(
                    colorScheme,
                    textTheme,
                    icon: Icons.arrow_downward,
                    label: l10n.dashboardDownload,
                    rate: formatRate(controller.downRate),
                    total: l10n.dashboardTotalLabel(
                      formatBytes(controller.downloadTotal),
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 16),
            if (uptime != null)
              Text(
                formatUptime(uptime),
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            _statLine(
              colorScheme,
              textTheme,
              l10n.dashboardConnectionsLabel,
              '${controller.connectionCount}',
            ),
          ],
        ),
      ),
    );
  }

  /// One column of the rates section: localized label with its small trend
  /// icon, live rate, cumulative total.
  Widget _rateColumn(
    ColorScheme colorScheme,
    TextTheme textTheme, {
    required IconData icon,
    required String label,
    required String rate,
    required String total,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(icon, size: 14, color: colorScheme.primary),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                label,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        Text(
          rate,
          style: textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        Text(
          total,
          style: textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  /// One thin label/value row of the footer section (uptime, connections).
  Widget _statLine(
    ColorScheme colorScheme,
    TextTheme textTheme,
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Text(
            value,
            style: textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Active-subscription details above the Dashboard's profile list: one compact
/// card with the ACTIVE profile's traffic progress
/// bar, the expiry countdown and the portal/support shortcuts.
///
/// It is rendered ONLY while the active profile is a remote subscription
/// carrying metadata (any traffic counter, a known expiry, or portal/support
/// URLs); it renders nothing otherwise (no active profile, a local
/// config, or a remote profile with no subscription metadata).
/// The profiles section header and its per-tile menu keep their existing
/// entries - this card is an addition, not a move.
class _ActiveSubscriptionCard extends StatelessWidget {
  const _ActiveSubscriptionCard({
    required this.urlOpener,
    required this.profile,
  });

  /// Opens the portal/support URLs (wired through the hosting page).
  final UrlOpener urlOpener;

  /// The chip-selected profile whose metadata is previewed; null for the
  /// synthetic Ungrouped group or when no profile offers servers.
  final Profile? profile;

  /// Opens [url] through [urlOpener]; a `false` hand-off (the opener never
  /// throws) is reported with a snackbar (same shape as the profiles
  /// page's menu links).
  Future<void> _openUrl(BuildContext context, String? url) async {
    if (url == null || url.isEmpty) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool opened = await urlOpener(url);
    if (!opened && context.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l10n.profilesOpenUrlFailed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final SubscriptionInfo subscription =
        profile?.subscription ?? SubscriptionInfo.none;
    final String? title = subscription.title?.trim();
    final String? announce = subscription.announce?.trim();
    final bool hasMetadata =
        subscription.hasQuota ||
        subscription.expire != null ||
        subscription.portalUrl != null ||
        subscription.supportUrl != null ||
        (announce?.isNotEmpty ?? false);
    // Only a remote subscription profile with something known gets the
    // card; everything else collapses to nothing.
    if ((profile?.remoteUrl ?? '').isEmpty || !hasMetadata) {
      return const SizedBox.shrink();
    }
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final AppLocalizations l10n = context.l10n;
    final DateTime now = DateTime.now();
    final int? used = subscription.usedBytes;
    final int? total = subscription.total;
    final bool hasTotal = total != null && total > 0;
    final double? fraction = subscription.usedFraction;
    final int? daysLeft = subscription.daysLeftAt(now);
    final bool expired = subscription.expiredAt(now);
    // The countdown turns red once the deadline has passed or is near.
    final Color expiryColor = expired || (daysLeft != null && daysLeft <= 3)
        ? colorScheme.error
        : colorScheme.onSurfaceVariant;
    final bool hasTraffic = subscription.hasQuota && used != null;
    final bool hasExpiry = subscription.expire != null && daysLeft != null;
    final bool hasPortal = subscription.portalUrl != null;
    final bool hasSupport = subscription.supportUrl != null;
    final bool hasActions = hasPortal || hasSupport;
    final bool hasStatus = hasTraffic || hasExpiry;
    final ButtonStyle actionStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    );
    final Widget? headerActions = hasActions
        ? Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.end,
            children: <Widget>[
              if (hasPortal)
                FilledButton.tonalIcon(
                  style: actionStyle,
                  onPressed: () => _openUrl(context, subscription.portalUrl),
                  icon: const Icon(Icons.public, size: 18),
                  label: Text(l10n.profilesMenuPortal),
                ),
              if (hasSupport)
                FilledButton.tonalIcon(
                  style: actionStyle,
                  onPressed: () => _openUrl(context, subscription.supportUrl),
                  icon: const Icon(Icons.help_outline, size: 18),
                  label: Text(l10n.profilesMenuSupport),
                ),
            ],
          )
        : null;
    final Widget titleColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          profile!.name,
          overflow: TextOverflow.ellipsis,
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        // The provider's profile title, when the user named the profile
        // differently, keeps the subscription identifiable.
        if (title != null && title.isNotEmpty && title != profile!.name)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.groupRadius),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (headerActions != null)
              LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  // Short names and wide panels keep their actions on the
                  // right; on narrow cards the buttons move below the title
                  // so neither side is squeezed.
                  if (constraints.maxWidth >= 360) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(child: titleColumn),
                        const SizedBox(width: 12),
                        headerActions,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      titleColumn,
                      const SizedBox(height: 10),
                      headerActions,
                    ],
                  );
                },
              )
            else
              titleColumn,
            // The provider's announcement (plain text or decoded Base64
            // from the `announce` header / `#announce:` body directive).
            if (announce != null && announce.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHigh,
                  borderRadius: GhostShape.mediumRadius,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.campaign_outlined,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        announce,
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (hasStatus) const SizedBox(height: 14),
            // Traffic progress: the bar plus the "used of total" line and
            // the rounded percentage (only with actually counted traffic).
            if (hasTraffic) ...<Widget>[
              SizedBox(
                height: 6,
                child: LinearProgressIndicator(
                  // [usedFraction] is already clamped to 0..1; without a
                  // positive total there is no fraction and the bar sits
                  // empty.
                  value: fraction ?? 0.0,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(6),
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  color: expired || (fraction != null && fraction >= 0.9)
                      ? colorScheme.error
                      : colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      hasTotal
                          ? l10n.profilesTrafficOfTotal(
                              formatBytes(used),
                              formatBytes(total),
                            )
                          : l10n.profilesTrafficUsed(formatBytes(used)),
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (hasTotal)
                    Text(
                      '${((fraction ?? 0.0) * 100).round()}%',
                      style: textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            // Expiry countdown (same strings as the profiles page's tile).
            if (hasExpiry)
              Padding(
                padding: EdgeInsets.only(top: hasTraffic ? 8 : 0),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.schedule, size: 16, color: expiryColor),
                    const SizedBox(width: 6),
                    Text(
                      daysLeft > 0
                          ? l10n.profilesDaysLeft(daysLeft)
                          : daysLeft == 0
                          ? l10n.profilesExpiresToday
                          : l10n.profilesExpired,
                      style: textTheme.bodySmall?.copyWith(color: expiryColor),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
