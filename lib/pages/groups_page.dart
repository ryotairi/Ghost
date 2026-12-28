// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../backend/clash_api_client.dart';
import '../backend/profile_store.dart';
import '../backend/server_selection.dart';
import '../controllers/connection_controller.dart';
import '../controllers/profiles_controller.dart';
import '../controllers/settings_controller.dart';
import '../utils/l10n.dart';
import 'server_selection_view.dart';

/// Leading icon for a proxy node based on its backend type.
IconData proxyTypeIcon(String type) {
  switch (type) {
    case 'selector':
      return Icons.account_tree_outlined;
    case 'urltest':
      return Icons.speed;
    case 'direct':
      return Icons.arrow_downward;
    case 'block':
      return Icons.block;
    case 'dns':
      return Icons.dns_outlined;
    case 'wireguard':
      return Icons.vpn_key_outlined;
    case 'masque':
      return Icons.cloud_outlined;
    case 'slipstream':
      return Icons.dns_outlined;
    case 'dnstt':
      return Icons.dns_outlined;
    case 'ssh':
      return Icons.terminal;
    case 'qwdtt':
      return Icons.vpn_lock_outlined;
    default:
      return Icons.public;
  }
}

/// Proxy groups overview: one expansion tile per group, members selectable
/// via the Clash API, per-member delay tests. The whole cache (groups,
/// delays, selections, error) is dropped whenever the active profile or the
/// [ClashApiClient] instance changes, so a restarted tunnel can never serve
/// data from the previous config.
class GroupsPage extends StatefulWidget {
  const GroupsPage({super.key});

  @override
  State<GroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends State<GroupsPage> {
  static const int _testAllConcurrency = 6;

  List<ProxyGroup>? _groups;

  /// Profile id the cached group data was fetched under: part one of the
  /// cache key watched in [build].
  String? _lastProfileId;

  /// Client instance the cached group data came through: part two of the
  /// cache key (a new tunnel always means a new engine).
  ClashApiClient? _lastClient;

  final Map<String, String> _groupNowOverrides = <String, String>{};
  final Map<String, DelayResult> _delays = <String, DelayResult>{};
  final Set<String> _testing = <String>{};
  bool _loading = false;
  String? _error;
  bool _loadingScheduled = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ClashApiClient? client = context.watch<ConnectionController>().client;
    final String? profileId = context
        .watch<ProfilesController>()
        .activeProfileId;
    // Profile or engine changed: the cached groups came from another
    // config - drop them together with the delay/selection state.
    if (client != _lastClient || profileId != _lastProfileId) {
      _lastClient = client;
      _lastProfileId = profileId;
      _groups = null;
      _groupNowOverrides.clear();
      _delays.clear();
      _testing.clear();
      _error = null;
    }
    if (client == null) {
      // Disconnected: the live groups need the engine's Clash API. Instead
      // of a dead "connect to inspect" hint, show the offline server
      // picker: servers from ALL saved profiles (subscriptions grouped,
      // standalone configs flat), so a server can be chosen before
      // connecting. No delay tests down (there is no engine).
      return Scaffold(
        appBar: AppBar(title: Text(context.l10n.navGroups)),
        body: const ServerSelectionView(),
      );
    }
    _scheduleLoad();
    final List<ProxyGroup>? groups = _groups;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.navGroups),
        actions: <Widget>[
          if (groups != null && groups.isNotEmpty)
            IconButton(
              tooltip: context.l10n.groupsTestAllTooltip,
              icon: const Icon(Icons.speed),
              onPressed: _testing.isEmpty ? _testAllMembers : null,
            ),
          IconButton(
            tooltip: context.l10n.groupsRefreshTooltip,
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(context, colorScheme),
    );
  }

  void _scheduleLoad() {
    if (_loading || _loadingScheduled || _groups != null || _error != null) {
      return;
    }
    _loadingScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadingScheduled = false;
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  Widget _buildBody(BuildContext context, ColorScheme colorScheme) {
    if (_loading && _groups == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    if (error != null) {
      return _GroupsErrorView(
        message: error,
        colorScheme: colorScheme,
        onRetry: () {
          setState(() {
            _error = null;
            _groups = null;
          });
          unawaited(_load());
        },
      );
    }
    final List<ProxyGroup> groups = _groups ?? const <ProxyGroup>[];
    if (groups.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.account_tree_outlined,
              size: 48,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.groupsEmpty,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: groups.length,
        itemBuilder: (BuildContext context, int index) {
          return _GroupTile(
            group: groups[index],
            now: _nowFor(groups[index]),
            delays: _delays,
            testing: _testing,
            onMemberSelected: (String member) =>
                unawaited(_select(groups[index], member)),
            onMemberTested: (String member) => unawaited(_testMember(member)),
            onTestGroup: () => unawaited(_testGroupMembers(groups[index])),
          );
        },
      ),
    );
  }

  String? _nowFor(ProxyGroup group) =>
      _groupNowOverrides[group.name] ?? group.now;

  Future<void> _load() async {
    final ClashApiClient? client = context.read<ConnectionController>().client;
    if (client == null) {
      return;
    }
    setState(() {
      _loading = true;
    });
    try {
      final Map<String, ProxyItem> items = await client.getProxies();
      if (!mounted) {
        return;
      }
      setState(() {
        _groups = <ProxyGroup>[
          for (final ProxyItem item in items.values)
            if (item.isGroup) ProxyGroup.tryFromProxyItem(item)!,
        ];
        _error = null;
        _loading = false;
      });
    } on Exception catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = context.l10n.groupsLoadFailed('$error');
      });
    }
  }

  Future<void> _select(ProxyGroup group, String member) async {
    final ClashApiClient? client = context.read<ConnectionController>().client;
    if (client == null) {
      return;
    }
    try {
      await client.selectProxy(group.name, member);
    } on Exception catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.groupsSelectionFailed('$error'))),
      );
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _groupNowOverrides[group.name] = member;
    });
    // A live `proxy`-group pick is also the user's offline server choice:
    // persist it on the active profile (selectServer makes that profile
    // the active one and stores the tag) so the next connect launches the
    // same server. A FAILED API selection returns above and is never
    // persisted. selectServer keeps the active profile id unchanged, so
    // this notification neither clears the caches above (profile-id cache
    // key) nor restarts the tunnel (ConnectionController's active-id
    // comparison).
    if (group.name != 'proxy') {
      return;
    }
    final Profile? active = context.read<ProfilesController>().activeProfile;
    if (active != null) {
      await context.read<ProfilesController>().selectServer(active.id, member);
    }
  }

  Future<void> _testMember(String member) async {
    await _testMembers(<String>{member});
  }

  Future<void> _testGroupMembers(ProxyGroup group) async {
    final Set<String> members = <String>{...group.members};
    await _testMembers(members);
  }

  Future<void> _testAllMembers() async {
    final Set<String> members = <String>{
      for (final ProxyGroup group in _groups ?? const <ProxyGroup>[])
        ...group.members,
    };
    await _testMembers(members);
  }

  Future<void> _testMembers(Set<String> members) async {
    final ClashApiClient? client = context.read<ConnectionController>().client;
    if (client == null || members.isEmpty) {
      return;
    }
    final String delayTestUrl = context
        .read<SettingsController>()
        .settings
        .effectiveDelayTestUrl;
    setState(() {
      _testing.addAll(members);
    });
    // Limiter wrappers cannot be delay-tested directly (the engine can
    // crash on the missing inbound flow metadata): probe their first
    // testable hop, keeping the result under the member's own tag. The
    // persisted selection is applied first so a custom config's chain
    // matches the running engine.
    final Profile? active = context.read<ProfilesController>().activeProfile;
    final Map<String, String?> probeTags = delayProbeTagsForServers(
      active == null
          ? ''
          : ensureSelectedServer(
              active.rawConfig,
              selectedServer: active.selectedServer,
            ),
      members,
    );
    final List<String> queue = members.toList(growable: false);
    final List<Future<void>> workers = <Future<void>>[];
    for (int start = 0; start < _testAllConcurrency; start++) {
      workers.add(_measureQueue(queue, start, client, delayTestUrl, probeTags));
    }
    await Future.wait(workers);
    if (!mounted) {
      return;
    }
    setState(() {
      _testing.removeAll(members);
    });
  }

  Future<void> _measureQueue(
    List<String> queue,
    int offset,
    ClashApiClient client,
    String delayTestUrl,
    Map<String, String?> probeTags,
  ) async {
    for (
      int index = offset;
      index < queue.length;
      index += _testAllConcurrency
    ) {
      final String member = queue[index];
      final String? probeTag = probeTags[member];
      try {
        final DelayResult result = probeTag == null
            ? const DelayResult(
                success: false,
                message: 'This layer has no testable outbound behind it.',
              )
            : await client.getProxyDelay(probeTag, url: delayTestUrl);
        if (!mounted) {
          return;
        }
        setState(() {
          _delays[member] = result;
        });
      } on Exception catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _delays[member] = DelayResult(success: false, message: '$error');
        });
      }
    }
  }
}

class _GroupTile extends StatelessWidget {
  const _GroupTile({
    required this.group,
    required this.now,
    required this.delays,
    required this.testing,
    required this.onMemberSelected,
    required this.onMemberTested,
    required this.onTestGroup,
  });

  final ProxyGroup group;
  final String? now;
  final Map<String, DelayResult> delays;
  final Set<String> testing;
  final void Function(String member) onMemberSelected;
  final void Function(String member) onMemberTested;
  final VoidCallback onTestGroup;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String? current = now;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          controlAffinity: ListTileControlAffinity.leading,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.only(bottom: 8),
          initiallyExpanded: false,
          title: Text(
            group.name,
            style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              context.l10n.groupsSubtitle(
                group.type,
                now ?? context.l10n.groupsNothingSelected,
                group.members.length,
              ),
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          trailing: IconButton(
            tooltip: context.l10n.groupsTestGroupTooltip,
            icon: const Icon(Icons.speed_outlined),
            onPressed: onTestGroup,
          ),
          children: <Widget>[
            for (final String member in group.members)
              _MemberTile(
                member: member,
                selected: current == member,
                delay: delays[member],
                testing: testing.contains(member),
                onSelected: () => onMemberSelected(member),
                onTested: () => onMemberTested(member),
              ),
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.member,
    required this.selected,
    required this.delay,
    required this.testing,
    required this.onSelected,
    required this.onTested,
  });

  final String member;
  final bool selected;
  final DelayResult? delay;
  final bool testing;
  final VoidCallback onSelected;
  final VoidCallback onTested;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      leading: Icon(
        selected ? Icons.check_circle : Icons.circle_outlined,
        color: selected ? colorScheme.primary : colorScheme.outline,
        size: 22,
      ),
      title: Text(
        member,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          DelayBadge(result: delay, testing: testing),
          IconButton(
            tooltip: context.l10n.groupsTestDelayTooltip,
            icon: const Icon(Icons.network_check, size: 20),
            color: colorScheme.onSurfaceVariant,
            onPressed: onTested,
          ),
        ],
      ),
      onTap: onSelected,
    );
  }
}

class _GroupsErrorView extends StatelessWidget {
  const _GroupsErrorView({
    required this.message,
    required this.colorScheme,
    required this.onRetry,
  });

  final String message;
  final ColorScheme colorScheme;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline, size: 48, color: colorScheme.error),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: onRetry,
              child: Text(context.l10n.groupsRetry),
            ),
          ],
        ),
      ),
    );
  }
}
