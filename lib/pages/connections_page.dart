// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../backend/clash_api_client.dart';
import '../controllers/connection_controller.dart';
import '../utils/format.dart';
import '../utils/l10n.dart';
import 'desktop_content.dart';
import 'shell_navigation.dart';

/// Per-connection rate estimate derived from successive `GET /connections`
/// snapshots.
class _RateEstimate {
  const _RateEstimate({required this.up, required this.down});

  final String up;
  final String down;
}

/// Live list of active connections (host, network, chains, rule, rates) with
/// close-one and close-all actions.
class ConnectionsPage extends StatefulWidget {
  const ConnectionsPage({super.key});

  @override
  State<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends State<ConnectionsPage> {
  static const Duration _refreshInterval = Duration(seconds: 2);

  ConnectionsSnapshot? _snapshot;
  final Map<String, _RateEstimate> _rates = <String, _RateEstimate>{};
  final Map<String, (int, int)> _previousTotals = <String, (int, int)>{};
  ClashApiClient? _activeClient;
  Timer? _timer;
  bool _refreshing = false;
  String? _error;
  DateTime? _lastRefreshAt;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Polls the API while a client is bound to the running sing-box; tears the
  /// polling down and clears the view as soon as the tunnel is disconnected.
  void _syncPolling(ClashApiClient? client) {
    if (client == null) {
      if (_activeClient == null && _timer == null && _snapshot == null) {
        return;
      }
      _activeClient = null;
      _timer?.cancel();
      _timer = null;
      _refreshing = false;
      setState(() {
        _snapshot = null;
        _error = null;
        _rates.clear();
        _previousTotals.clear();
      });
      return;
    }
    if (identical(_activeClient, client) && _timer != null) {
      return;
    }
    _timer?.cancel();
    _activeClient = client;
    _timer = Timer.periodic(_refreshInterval, (Timer _) {
      unawaited(_refresh());
    });
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final ClashApiClient? client = _activeClient;
    if (client == null || _refreshing) {
      return;
    }
    _refreshing = true;
    final DateTime requestedAt = DateTime.now();
    try {
      final ConnectionsSnapshot snapshot = await client.getConnections();
      if (!mounted || !identical(_activeClient, client)) {
        return;
      }
      final DateTime sampledAt = _lastRefreshAt == null
          ? requestedAt
          : DateTime.now();
      setState(() {
        _snapshot = snapshot;
        _error = null;
        _updateRates(snapshot, sampledAt);
        _lastRefreshAt = sampledAt;
      });
    } on Exception catch (error) {
      if (!mounted || !identical(_activeClient, client)) {
        return;
      }
      setState(() {
        _error = context.l10n.connectionsRefreshFailed('$error');
      });
    } finally {
      _refreshing = false;
    }
  }

  /// Computes per-connection rates from the delta between the last two
  /// snapshots of the same connection id.
  void _updateRates(ConnectionsSnapshot snapshot, DateTime sampledAt) {
    if (_lastRefreshAt == null) {
      _previousTotals.clear();
      for (final ConnectionInfo connection in snapshot.connections) {
        _previousTotals[connection.id] = (
          connection.upload,
          connection.download,
        );
      }
      _lastRefreshAt = sampledAt;
      return;
    }
    final double seconds =
        sampledAt.difference(_lastRefreshAt!).inMilliseconds.clamp(1, 10000) /
        1000;
    final Map<String, (int, int)> next = <String, (int, int)>{};
    for (final ConnectionInfo connection in snapshot.connections) {
      final (int, int)? previous = _previousTotals[connection.id];
      final (int, int) current = (connection.upload, connection.download);
      next[connection.id] = current;
      if (previous == null || seconds <= 0) {
        _rates.remove(connection.id);
        continue;
      }
      final int upDelta = current.$1 - previous.$1;
      final int downDelta = current.$2 - previous.$2;
      _rates[connection.id] = _RateEstimate(
        up: formatRate(upDelta < 0 ? 0 : (upDelta / seconds).round()),
        down: formatRate(downDelta < 0 ? 0 : (downDelta / seconds).round()),
      );
    }
    _previousTotals
      ..clear()
      ..addAll(next);
    _rates.removeWhere(
      (String id, _) => !snapshot.connections.any(
        (ConnectionInfo connection) => connection.id == id,
      ),
    );
  }

  Future<void> _close(ConnectionInfo connection) async {
    final ClashApiClient? client = _activeClient;
    if (client == null) {
      return;
    }
    try {
      await client.closeConnection(connection.id);
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.connectionsCloseFailed('$error')),
          ),
        );
      }
      return;
    }
    if (mounted) {
      unawaited(_refresh());
    }
  }

  Future<void> _closeAll() async {
    final ClashApiClient? client = _activeClient;
    if (client == null) {
      return;
    }
    try {
      await client.closeAllConnections();
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.connectionsCloseAllFailed('$error')),
          ),
        );
      }
      return;
    }
    if (mounted) {
      unawaited(_refresh());
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ClashApiClient? client = context.watch<ConnectionController>().client;
    if (client == null) {
      return Scaffold(
        appBar: AppBar(
          leading: shellAppBarLeading(context, allowPushedRoute: true),
          title: Text(context.l10n.navConnections),
        ),
        body: shellPushedDrawerSwipe(
          context,
          const DesktopContent(child: _NotConnectedView()),
        ),
      );
    }
    // Scheduling side effects from build is safe here: the post-frame
    // callback runs after the current frame completes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncPolling(client);
      }
    });
    final ConnectionsSnapshot? snapshot = _snapshot;
    final List<ConnectionInfo> connections =
        snapshot?.connections ?? const <ConnectionInfo>[];
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context, allowPushedRoute: true),
        title: Text(context.l10n.navConnections),
        actions: <Widget>[
          IconButton(
            tooltip: context.l10n.connectionsRefreshTooltip,
            icon: const Icon(Icons.refresh),
            onPressed: _refreshing ? null : () => unawaited(_refresh()),
          ),
          IconButton(
            tooltip: context.l10n.connectionsCloseAllTooltip,
            icon: const Icon(Icons.link_off),
            onPressed: connections.isEmpty
                ? null
                : () => unawaited(_closeAll()),
          ),
        ],
      ),
      body: shellPushedDrawerSwipe(
        context,
        DesktopContent(
          child: connections.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.south_east,
                        size: 48,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _error ?? context.l10n.connectionsEmpty,
                        style: Theme.of(context).textTheme.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              : Column(
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: <Widget>[
                          Text(
                            context.l10n.connectionsActiveCount(
                              connections.length,
                            ),
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                          const Spacer(),
                          Text(
                            context.l10n.connectionsTotals(
                              formatBytes(snapshot?.uploadTotal ?? 0),
                              formatBytes(snapshot?.downloadTotal ?? 0),
                            ),
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                  fontFeatures: const <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                        ],
                      ),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: colorScheme.error,
                            fontSize: 12,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.only(
                            bottom: shellFloatingPanelClearance,
                          ),
                          itemCount: connections.length,
                          itemBuilder: (BuildContext context, int index) {
                            return _ConnectionTile(
                              connection: connections[index],
                              rates: _rates[connections[index].id],
                              onClose: () =>
                                  unawaited(_close(connections[index])),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _ConnectionTile extends StatelessWidget {
  const _ConnectionTile({
    required this.connection,
    required this.rates,
    required this.onClose,
  });

  final ConnectionInfo connection;
  final _RateEstimate? rates;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ConnectionMetadata metadata = connection.metadata;
    final String host = metadata.host.isEmpty
        ? (metadata.destinationIp.isEmpty
              ? context.l10n.connectionsUnknownHost
              : '${metadata.destinationIp}:${metadata.destinationPort}')
        : metadata.host;
    final String network = metadata.network.toUpperCase();
    final String chains = connection.chains.isEmpty
        ? '-'
        : connection.chains.reversed.join(' > ');
    final String rule = connection.rulePayload.isEmpty
        ? connection.rule
        : '${connection.rule} (${connection.rulePayload})';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  metadata.network == 'udp'
                      ? Icons.swap_vert
                      : Icons.swap_horiz,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    host,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.connectionsCloseTooltip,
                  icon: const Icon(Icons.close, size: 18),
                  color: colorScheme.onSurfaceVariant,
                  onPressed: onClose,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                _MiniChip(label: network, color: colorScheme.secondary),
                if (metadata.process.isNotEmpty)
                  _MiniChip(
                    label: metadata.process,
                    color: colorScheme.tertiary,
                  ),
                if (rates != null)
                  _MiniChip(
                    label: '${rates!.up} / ${rates!.down}',
                    color: colorScheme.primary,
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.connectionsChains(chains),
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            if (rule.isNotEmpty)
              Text(
                context.l10n.connectionsRule(rule),
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
      ),
    );
  }
}

class _MiniChip extends StatelessWidget {
  const _MiniChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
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

class _NotConnectedView extends StatelessWidget {
  const _NotConnectedView();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.link_off, size: 48, color: colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(context.l10n.connectionsConnectToInspect),
          const SizedBox(height: 4),
          Text(
            context.l10n.connectionsSingboxHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
