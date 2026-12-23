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
import 'server_selection_view.dart';

/// Unified compact Dashboard: hero connect button with live status, the
/// statistics panel hidden behind a Statistics toggle, and the offline
/// server picker ([ServerSelectionView], embedded) below a profiles section
/// header; while the tunnel is live, the ACTIVE profile's picker rows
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
  });

  /// Opens the active subscription's portal/support links through the
  /// platform ([defaultUrlOpener]); injectable in tests.
  final UrlOpener urlOpener;

  /// Public egress lookup; injectable so widget tests never use the network.
  final ConnectionProbe connectionProbe;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  /// Statistics are collapsed to keep the dashboard compact; the toggle
  /// reveals the single small stats panel.
  bool _showStats = false;
  bool _probingConnection = false;
  ConnectionProbeResult? _connectionProbeResult;

  /// Probe URL for the per-server delay tests (same as the Groups page's).
  static const String _delayTestUrl = 'https://www.gstatic.com/generate_204';
  static const int _subscriptionTestConcurrency = 6;

  /// Latest per-tag delay measurements for the ACTIVE profile's picker rows.
  final Map<String, DelayResult> _delays = <String, DelayResult>{};

  /// Tags with a measurement currently in flight.
  final Set<String> _testing = <String>{};

  Future<void> _probeConnection(LocalInbound inbound) async {
    if (_probingConnection) return;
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

  /// Label of the connection-check button: the localized call to action
  /// before the first probe, then the observed public egress. When the
  /// winning probe provider supplies a country, the localized
  /// `ip - country` pair renders; an IP-only provider (empty country)
  /// renders the bare IP with no separator and no country part.
  String _connectionProbeLabel(ConnectionProbeResult? result) {
    if (result == null) {
      return context.l10n.dashboardCheckConnection;
    }
    if (result.country.isEmpty) {
      return result.ip;
    }
    return context.l10n.dashboardConnectionResult(result.ip, result.country);
  }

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
  /// parks the result for [ServerSelectionView]'s badge.
  ///
  /// Every post-await state write re-validates mounted, the captured client
  /// and the active profile id, so a completion that races a tunnel restart
  /// or a profile switch can never populate the new profile's/engine's
  /// cache (that one is dropped and rebuilt through the [build] keys).
  Future<void> _testServerDelay(Profile profile, ProfileServer server) async {
    final ProfilesController profiles = context.read<ProfilesController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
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
    try {
      final DelayResult result = await client.getProxyDelay(
        tag,
        url: _delayTestUrl,
      );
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
    final ClashApiClient? client = connection.client;
    if (client == null || profiles.activeProfileId != profile.id) return;
    final List<ProfileServer> queue = servers
        .where((ProfileServer server) => !_testing.contains(server.tag))
        .toList(growable: false);
    if (queue.isEmpty) return;
    setState(() {
      _testing.addAll(queue.map((ProfileServer server) => server.tag));
    });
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
        ),
    ]);
  }

  Future<void> _measureSubscriptionQueue(
    List<ProfileServer> queue,
    int offset,
    Profile profile,
    ClashApiClient client,
    ConnectionController connection,
    ProfilesController profiles,
  ) async {
    for (
      int index = offset;
      index < queue.length;
      index += _subscriptionTestConcurrency
    ) {
      final String tag = queue[index].tag;
      try {
        final DelayResult result = await client.getProxyDelay(
          tag,
          url: _delayTestUrl,
        );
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
    setState(() {
      _showStats = !_showStats;
    });
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ConnectionController controller = context
        .watch<ConnectionController>();
    final ConnectionStatus status = controller.status;
    final LocalInbound? probeInbound = connectionProbeInbound(
      context.watch<SettingsController>().settings.localInbounds,
    );
    final String? activeProfileId = context
        .watch<ProfilesController>()
        .activeProfileId;
    // The public-egress probe is a native Android method channel; other
    // platforms hide the button instead of failing on a missing plugin.
    final bool supportsConnectionProbe =
        PlatformCapabilities.current.supportsConnectionProbe;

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
      appBar: AppBar(
        // Product name in the page header; the navigation destination keeps
        // its localized Dashboard/Обзор label.
        title: const Text('Ghost'),
        // Match the 16dp content inset below. Without this the last action's
        // 48dp tap target reaches the window edge while the Profiles edit
        // action stops 16dp earlier, making the two rows visibly misaligned.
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
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            // Refreshing here simply repaints the uptime readout; traffic
            // rates arrive through the stream and totals through the poll.
            await Future<void>.delayed(const Duration(milliseconds: 100));
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: <Widget>[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverList.list(
                  children: <Widget>[
                    Center(child: HeroConnectButton(status: status)),
                    const SizedBox(height: 12),
                    Center(
                      child: Text(
                        switch (status) {
                          ConnectionStatus.disconnected =>
                            context.l10n.dashboardStatusDisconnected,
                          ConnectionStatus.connecting =>
                            context.l10n.dashboardStatusConnecting,
                          ConnectionStatus.connected =>
                            context.l10n.dashboardStatusConnected,
                        },
                        style: textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Center(child: _StatusUptimeText(controller: controller)),
                    if (controller.client != null &&
                        probeInbound != null &&
                        supportsConnectionProbe) ...<Widget>[
                      const SizedBox(height: 4),
                      Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          child: _probingConnection
                              ? const SizedBox(
                                  key: ValueKey<String>(
                                    'connection-probe-busy',
                                  ),
                                  width: 180,
                                  child: LinearProgressIndicator(minHeight: 3),
                                )
                              : TextButton.icon(
                                  key: const ValueKey<String>(
                                    'connection-probe-button',
                                  ),
                                  // A live Clash client is the authoritative
                                  // sign that requests can traverse the active
                                  // tunnel (and is also what connected-time
                                  // delay controls use).
                                  onPressed: () =>
                                      _probeConnection(probeInbound),
                                  icon: const Icon(
                                    Icons.signal_cellular_alt_outlined,
                                    size: 18,
                                  ),
                                  label: Text(
                                    _connectionProbeLabel(
                                      _connectionProbeResult,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ],
                    if (controller.error != null) ...<Widget>[
                      const SizedBox(height: 12),
                      _ErrorCard(message: controller.error!),
                    ],
                    const SizedBox(height: 12),
                    _StatsToggleCard(expanded: _showStats, onTap: _toggleStats),
                    // The panel is built ONLY while expanded (the collapsed child
                    // is an empty box), so its texts stay out of the tree until
                    // the toggle is tapped; the size animation is short and the
                    // collapsed state settles back to zero height.
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: _showStats
                          ? Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: _StatsPanel(controller: controller),
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                    const SizedBox(height: 12),
                    _ActiveSubscriptionCard(urlOpener: widget.urlOpener),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        // Expanded: the section title flexes away before the
                        // compact edit action can overflow. Styled like the
                        // settings section headers (secondary, semibold).
                        Expanded(
                          child: Text(
                            context.l10n.navProfiles,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleSmall?.copyWith(
                              color: colorScheme.secondary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: _pushProfiles,
                          tooltip: context.l10n.dashboardManageProfiles,
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: ServerSelectionSliver(
                  embedded: true,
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
                  // The per-subscription sync button: every subscription
                  // group header opens the shared direct/whitelist update
                  // choice flow.
                  onSubscriptionUpdate: _updateSubscriptionProfile,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
        ),
      ),
    );
  }
}

/// The big circular icon-only connect button: a power-button glyph sized to
/// dominate the circle (no text label), with a subtle static halo ring while
/// connecting and while connected. The Tooltip carries the localized action
/// label for all three states - the only affordance left, and the
/// screen-reader name for the button.
class HeroConnectButton extends StatelessWidget {
  const HeroConnectButton({super.key, required this.status});

  final ConnectionStatus status;

  static const double _diameter = 152;

  /// The power glyph fills ~55% of the 124 px inner circle so it clearly
  /// dominates the icon-only button.
  static const double _iconSize = 68;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ConnectionController controller = context
        .watch<ConnectionController>();
    final ConnectionStatus status = this.status;
    final bool connected = status == ConnectionStatus.connected;
    final bool connecting = status == ConnectionStatus.connecting;

    final Color ringColor = connected
        ? GhostStatusColors.of(context).success
        : connecting
        ? colorScheme.primary
        : colorScheme.outlineVariant;

    final String label = connected
        ? context.l10n.dashboardDisconnect
        : connecting
        ? context.l10n.dashboardStarting
        : context.l10n.dashboardConnect;

    return SizedBox(
      width: _diameter,
      height: _diameter,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          if (status != ConnectionStatus.disconnected)
            Container(
              width: _diameter,
              height: _diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: ringColor.withValues(alpha: 0.2),
                  width: 8,
                ),
              ),
            ),
          SizedBox(
            width: _diameter - 28,
            height: _diameter - 28,
            child: Tooltip(
              message: label,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  backgroundColor: connected
                      ? colorScheme.errorContainer
                      : colorScheme.primaryContainer,
                  foregroundColor: connected
                      ? colorScheme.onErrorContainer
                      : colorScheme.onPrimaryContainer,
                ),
                onPressed: connecting
                    ? null
                    : () {
                        if (status == ConnectionStatus.connected) {
                          controller.stop();
                        } else {
                          controller.start();
                        }
                      },
                child: const Icon(Icons.power_settings_new, size: _iconSize),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Uptime readout under the hero button (or the tap-connect hint while the
/// tunnel is down).
class _StatusUptimeText extends StatelessWidget {
  const _StatusUptimeText({required this.controller});

  final ConnectionController controller;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Duration? uptime = controller.uptime;
    if (controller.status == ConnectionStatus.connected && uptime != null) {
      return Text(
        context.l10n.dashboardUptime(formatUptime(uptime)),
        style: textTheme.bodyLarge?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      );
    }
    return const SizedBox.shrink();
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

/// The slim, full-width low-emphasis row that toggles the statistics panel:
/// one inkwell card with the existing chart icon (collapsed) that flips to
/// the existing collapse chevron (expanded) plus the existing Statistics
/// label. The whole row is the tap target.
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

/// The active-subscription card on the Dashboard: one compact card under the
/// stats panel with the ACTIVE subscription profile's traffic progress
/// bar, the expiry countdown and the portal/support shortcuts.
///
/// It is rendered ONLY while the active profile is a remote subscription
/// carrying metadata (any traffic counter, a known expiry, or portal/support
/// URLs); it renders nothing otherwise (no active profile, a local
/// config, or a remote profile with no subscription metadata).
/// The profiles section header and its per-tile menu keep their existing
/// entries - this card is an addition, not a move.
class _ActiveSubscriptionCard extends StatelessWidget {
  const _ActiveSubscriptionCard({required this.urlOpener});

  /// Opens the portal/support URLs (wired through the hosting page).
  final UrlOpener urlOpener;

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
    final Profile? profile = context.watch<ProfilesController>().activeProfile;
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
    return Card(
      margin: EdgeInsets.zero,
      color: colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(borderRadius: GhostShape.groupRadius),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              profile!.name,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            // The provider's profile title, when the user named the profile
            // differently, keeps the subscription identifiable.
            if (title != null && title.isNotEmpty && title != profile.name)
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
            // The provider's announcement (plain text or decoded Base64
            // from the `announce` header / `#announce:` body directive).
            if (announce != null && announce.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  announce,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            // Traffic progress: the bar plus the "used of total" line and
            // the rounded percentage (only with actually counted traffic).
            if (subscription.hasQuota && used != null) ...<Widget>[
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
                        color: colorScheme.onSurfaceVariant,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            // Expiry countdown (same strings as the profiles page's tile).
            if (subscription.expire != null && daysLeft != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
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
            // Portal/support shortcuts (left aligned; wrapped when both are
            // present so they cannot overflow on narrow screens).
            if (subscription.portalUrl != null ||
                subscription.supportUrl != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  children: <Widget>[
                    if (subscription.portalUrl != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: TextButton.icon(
                          onPressed: () =>
                              _openUrl(context, subscription.portalUrl),
                          icon: const Icon(Icons.public),
                          label: Text(l10n.profilesMenuPortal),
                        ),
                      ),
                    if (subscription.supportUrl != null)
                      TextButton.icon(
                        onPressed: () =>
                            _openUrl(context, subscription.supportUrl),
                        icon: const Icon(Icons.help_outline),
                        label: Text(l10n.profilesMenuSupport),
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
