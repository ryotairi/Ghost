// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../backend/app_links.dart';
import '../backend/app_settings.dart';
import '../backend/connection_mode.dart';
import '../backend/platform_capabilities.dart';
import '../backend/update_checker.dart';
import '../backend/url_opener.dart';
import '../controllers/connection_controller.dart';
import '../controllers/settings_controller.dart';
import '../theme.dart';
import 'app_update_dialog.dart';
import 'connections_page.dart';
import 'desktop_content.dart';
import 'logs_page.dart';
import 'settings_apps_tab.dart';
import 'settings_device_identity_page.dart';
import 'settings_routes_tab.dart';
import 'settings_section.dart';
import 'shell_navigation.dart';

/// Opens Ghost's Telegram channel through the platform opener.
Future<void> openGhostTelegram(
  BuildContext context,
  UrlOpener urlOpener,
) async {
  final AppLocalizations l10n = context.l10n;
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final bool opened = await urlOpener(ghostTelegramUrl);
  if (!opened && context.mounted) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.profilesOpenUrlFailed)));
  }
}

/// Shows the shared Material about dialog from either Settings or the drawer.
Future<void> showGhostAbout(BuildContext context) async {
  final PackageInfo packageInfo = await PackageInfo.fromPlatform();
  if (!context.mounted) return;
  showAboutDialog(
    context: context,
    applicationName: 'Ghost',
    applicationVersion: packageInfo.version,
    applicationLegalese: context.l10n.settingsAboutLegalese,
  );
}

/// Settings menu: each entry pushes a full-screen subpage - General (Clash
/// API connection parameters, TUN/proxy connection mode, TUN stack, DNS
/// servers/strategy, log level, system-proxy toggle and appearance; see
/// [GeneralSettingsPage]), Apps (Android split tunneling - Android only,
/// see [SettingsAppsTab]), Routes (user routing rules, see
/// [SettingsRoutesTab]), plus the Connections ([ConnectionsPage]) and Logs
/// ([LogsPage]) screens previously reachable from the bottom navigation.
/// A centered footer link to the app's Telegram channel
/// ([ghostTelegramUrl]) is pinned below the menu list.
///
/// Platform-specific entries are hidden through [PlatformCapabilities]: the
/// Apps page only exists where split tunneling is implemented (Android).
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    this.urlOpener = defaultUrlOpener,
    this.updateChecker = const AppUpdateChecker(),
  });

  /// Opens the Telegram channel link through the platform
  /// ([defaultUrlOpener]); on a `false` hand-off the failure is reported
  /// with a snackbar. Injectable in tests.
  final UrlOpener urlOpener;

  /// Runs the manual "Check for updates" request (and its tunnel-proxied
  /// retry); injectable in tests so no real network occurs.
  final AppUpdateChecker updateChecker;

  @override
  Widget build(BuildContext context) {
    final PlatformCapabilities capabilities = PlatformCapabilities.current;
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        title: Text(context.l10n.navSettings),
      ),
      body: DesktopContent(
        child: Column(
          children: <Widget>[
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                children: <Widget>[
                  // Grouped cards with icon avatars, the ExteraNext settings
                  // list style (Material + ListDivider rows).
                  SettingsTileGroup(
                    children: <Widget>[
                      _SettingsEntry(
                        icon: Icons.tune,
                        title: context.l10n.settingsTabGeneral,
                        page: const GeneralSettingsPage(),
                      ),
                      _SettingsEntry(
                        icon: Icons.fingerprint,
                        title: context.l10n.settingsDeviceIdentity,
                        page: const SettingsDeviceIdentityPage(),
                      ),
                      // Split tunneling is enforced through the Android
                      // VpnService package filters, so the page is
                      // Android-only.
                      if (capabilities.supportsSplitTunnel)
                        _SettingsEntry(
                          icon: Icons.apps,
                          title: context.l10n.settingsTabApps,
                          page: const AppsSettingsPage(),
                        ),
                      _SettingsEntry(
                        icon: Icons.alt_route,
                        title: context.l10n.settingsTabRoutes,
                        page: const RoutesSettingsPage(),
                      ),
                      _SettingsEntry(
                        icon: Icons.lan,
                        title: context.l10n.navConnections,
                        page: const ConnectionsPage(),
                      ),
                      _SettingsEntry(
                        icon: Icons.receipt_long,
                        title: context.l10n.navLogs,
                        page: const LogsPage(),
                      ),
                    ],
                  ),
                  const SizedBox(height: settingsSectionGap),
                  SettingsTileGroup(
                    children: <Widget>[
                      _CheckUpdatesTile(
                        updateChecker: updateChecker,
                        urlOpener: urlOpener,
                      ),
                      SettingsTile(
                        icon: Icons.info_outline,
                        title: context.l10n.settingsAboutThisApp,
                        onTap: () => showGhostAbout(context),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Centered footer pinned below the menu list: the app's Telegram
            // channel.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              child: Center(
                child: TextButton(
                  onPressed: () => openGhostTelegram(context, urlOpener),
                  child: Text(context.l10n.settingsTelegramChannel),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Non-navigation actions shown below the shell's drawer destinations.
/// Keeping these actions beside the moved settings entries avoids a redundant
/// Settings landing page while preserving all existing functionality.
class SettingsDrawerActions extends StatelessWidget {
  const SettingsDrawerActions({
    super.key,
    this.urlOpener = defaultUrlOpener,
    this.updateChecker = const AppUpdateChecker(),
  });

  final UrlOpener urlOpener;
  final AppUpdateChecker updateChecker;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _CheckUpdatesTile(
          updateChecker: updateChecker,
          urlOpener: urlOpener,
          drawer: true,
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 28),
          leading: const Icon(Icons.info_outline),
          title: Text(context.l10n.settingsAboutThisApp),
          onTap: () => showGhostAbout(context),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Center(
            child: TextButton(
              onPressed: () => openGhostTelegram(context, urlOpener),
              child: Text(context.l10n.settingsTelegramChannel),
            ),
          ),
        ),
      ],
    );
  }
}

/// One menu row of the settings page: fixed icon, localized title, a
/// chevron and a push of [page] onto the root navigator.
class _SettingsEntry extends StatelessWidget {
  const _SettingsEntry({
    required this.icon,
    required this.title,
    required this.page,
  });

  final IconData icon;
  final String title;
  final Widget page;

  @override
  Widget build(BuildContext context) {
    return SettingsTile(
      icon: icon,
      title: title,
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        Navigator.of(context).push<void>(
          MaterialPageRoute<void>(builder: (BuildContext context) => page),
        );
      },
    );
  }
}

/// Root-menu row for a manual update check. A small stateful entry so
/// repeated taps are disabled while the request is in flight. The
/// [SettingsController] and [ConnectionController] are read ONLY when
/// tapped: not every settings test host provides the latter.
class _CheckUpdatesTile extends StatefulWidget {
  const _CheckUpdatesTile({
    required this.updateChecker,
    required this.urlOpener,
    this.drawer = false,
  });

  final AppUpdateChecker updateChecker;
  final UrlOpener urlOpener;
  final bool drawer;

  @override
  State<_CheckUpdatesTile> createState() => _CheckUpdatesTileState();
}

class _CheckUpdatesTileState extends State<_CheckUpdatesTile> {
  bool _checking = false;

  /// Manual algorithm: direct check first; only a direct FAILURE retries
  /// through the running tunnel's enabled HTTP-capable inbound. Updates open
  /// the shared dialog regardless of the automatic preference; a successful
  /// no-update result shows the "latest version" snackbar, while a failed
  /// direct request without a usable fallback (or a failed proxy retry)
  /// shows the failure snackbar. Manual errors are never silent.
  Future<void> _check() async {
    if (_checking) {
      return;
    }
    final SettingsController settings = context.read<SettingsController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
    final AppLocalizations l10n = context.l10n;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() {
      _checking = true;
    });

    AppUpdate? update;
    bool failed = false;
    try {
      update = await widget.updateChecker.check();
    } catch (_) {
      final LocalInbound? proxy = updateProxyInbound(
        settings.settings.localInbounds,
      );
      if (connection.status == ConnectionStatus.connected &&
          connection.client != null &&
          proxy != null) {
        try {
          update = await widget.updateChecker.check(proxy: proxy);
        } catch (_) {
          failed = true;
        }
      } else {
        // No connected tunnel / usable inbound: the direct failure is final.
        failed = true;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _checking = false;
    });
    if (update != null) {
      await showAppUpdateDialog(context, update, urlOpener: widget.urlOpener);
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            failed ? l10n.updateCheckFailed : l10n.updateCheckLatest,
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final Widget? trailing = _checking
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : null;
    if (widget.drawer) {
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 28),
        leading: const Icon(Icons.system_update_alt_outlined),
        title: Text(context.l10n.settingsCheckUpdates),
        trailing: trailing,
        enabled: !_checking,
        onTap: _checking ? null : _check,
      );
    }
    return SettingsTile(
      icon: Icons.system_update_alt_outlined,
      title: context.l10n.settingsCheckUpdates,
      trailing: trailing,
      enabled: !_checking,
      onTap: _checking ? null : _check,
    );
  }
}

/// The General subpage (formerly the General tab): the same settings form
/// content, pushed as its own page from the settings menu.
class GeneralSettingsPage extends StatefulWidget {
  const GeneralSettingsPage({super.key});

  @override
  State<GeneralSettingsPage> createState() => _GeneralSettingsPageState();
}

class _GeneralSettingsPageState extends State<GeneralSettingsPage> {
  late final TextEditingController _apiUrlController;
  late final TextEditingController _secretController;
  late final TextEditingController _delayUrlController;
  late String _logLevel;
  late bool _enableSystemProxy;
  late final List<_InboundDraft> _inboundDrafts;
  late final List<_DnsDraft> _dnsDrafts;
  late String _dnsStrategy;
  late String _tunStack;
  late ConnectionMode _connectionMode;

  @override
  void initState() {
    super.initState();
    final AppSettings settings = context.read<SettingsController>().settings;
    _apiUrlController = TextEditingController(text: settings.clashApiUrl);
    _secretController = TextEditingController(text: settings.clashSecret);
    _delayUrlController = TextEditingController(text: settings.delayTestUrl);
    _apiUrlController.addListener(_saveConnectionSettings);
    _secretController.addListener(_saveConnectionSettings);
    _delayUrlController.addListener(_saveConnectionSettings);
    _logLevel = settings.logLevel;
    _enableSystemProxy = settings.enableSystemProxy;
    _inboundDrafts = <_InboundDraft>[
      for (final LocalInbound inbound in settings.localInbounds)
        _InboundDraft(inbound),
    ];
    _dnsDrafts = <_DnsDraft>[
      for (final DnsServer dns in settings.dnsServers) _DnsDraft(dns),
    ];
    _dnsStrategy = settings.dnsStrategy;
    _tunStack = settings.tunStack;
    _connectionMode = settings.mode;
  }

  @override
  void dispose() {
    _apiUrlController.removeListener(_saveConnectionSettings);
    _secretController.removeListener(_saveConnectionSettings);
    _delayUrlController.removeListener(_saveConnectionSettings);
    _apiUrlController.dispose();
    _secretController.dispose();
    _delayUrlController.dispose();
    for (final _InboundDraft draft in _inboundDrafts) {
      draft.dispose();
    }
    for (final _DnsDraft draft in _dnsDrafts) {
      draft.dispose();
    }
    super.dispose();
  }

  Future<void> _saveConnectionSettings() async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(
      current.copyWith(
        clashApiUrl: _apiUrlController.text.trim(),
        clashSecret: _secretController.text.trim(),
        delayTestUrl: _delayUrlController.text.trim(),
        logLevel: _logLevel,
        enableSystemProxy: _enableSystemProxy,
      ),
    );
  }

  /// Persists one inbound row through the settings controller via
  /// [AppSettings.copyWith] on that row's list index. Called on every
  /// field change of the row; silently skipped while the row is invalid
  /// (e.g. a half-typed port).
  Future<void> _saveInbound(int index) async {
    final _InboundDraft draft = _inboundDrafts[index];
    if (!draft.valid) {
      return;
    }
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    if (current.localInbounds.length != _inboundDrafts.length) {
      return; // Settings changed elsewhere; the drafts are stale.
    }
    final List<LocalInbound> inbounds = <LocalInbound>[
      for (int i = 0; i < _inboundDrafts.length; i++)
        i == index ? draft.toInbound() : current.localInbounds[i],
    ];
    await controller.update(current.copyWith(localInbounds: inbounds));
  }

  /// Persists the dns rows and strategy immediately through the settings
  /// controller (same immediate-save pattern as the inbound rows). Invalid
  /// rows are silently skipped: while the drafts align with the persisted
  /// list (plain field edits) an invalid row keeps its previously
  /// persisted value; after an add/delete the list is rebuilt from the
  /// valid drafts only.
  Future<void> _saveDns() async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(
      current.copyWith(
        dnsServers: _dnsServersFor(current),
        dnsStrategy: _dnsStrategy,
      ),
    );
  }

  /// The dns list to persist for [current]: valid drafts applied, invalid
  /// rows silently skipped (while the list aligns, such a row keeps its
  /// previously persisted value, mirroring the inbound rows).
  List<DnsServer> _dnsServersFor(AppSettings current) {
    final bool aligned = current.dnsServers.length == _dnsDrafts.length;
    return aligned
        ? <DnsServer>[
            for (int i = 0; i < _dnsDrafts.length; i++)
              _dnsDrafts[i].valid
                  ? _dnsDrafts[i].toDnsServer()
                  : current.dnsServers[i],
          ]
        : <DnsServer>[
            for (final _DnsDraft draft in _dnsDrafts)
              if (draft.valid) draft.toDnsServer(),
          ];
  }

  /// Appends a fresh udp row (the "+ Add server" button).
  void _addDnsServer() {
    setState(() => _dnsDrafts.add(_DnsDraft(const DnsServer())));
    _saveDns();
  }

  /// Persists the tun stack immediately through the settings controller
  /// (same immediate-save pattern as the inbound/dns rows). Only affects
  /// configs written on the next connect while TUN mode is active; proxy
  /// mode has no tun interface.
  Future<void> _saveTunStack(String stack) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(current.copyWith(tunStack: stack));
  }

  /// Persists the TUN/proxy connection mode immediately through the
  /// settings controller. Like the other rows it only affects configs
  /// written on the next connect.
  Future<void> _saveConnectionMode(ConnectionMode mode) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(current.copyWith(connectionMode: mode.id));
  }

  /// Persists the sniffer switch immediately through the settings
  /// controller (same immediate-save pattern as the tun stack). Only
  /// affects configs written on the next connect.
  Future<void> _saveSniffer(bool value) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(current.copyWith(sniffEnabled: value));
  }

  /// Persists the DNS hijack switch immediately through the settings
  /// controller (same immediate-save pattern as the tun stack). Only
  /// affects configs written on the next connect.
  Future<void> _saveDnsHijack(bool value) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(current.copyWith(dnsHijack: value));
  }

  /// Persists the automatic update check switch immediately through the
  /// settings controller. It gates the startup check only; the manual row on
  /// the root settings menu always works.
  Future<void> _saveCheckForUpdates(bool value) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    await controller.update(current.copyWith(checkForUpdates: value));
  }

  /// The stack behavior shown as each dropdown item's subtitle; the
  /// strings name the sing-box `stack` semantics (option/tun.go).
  String _tunStackHint(String stack) {
    switch (stack) {
      case 'system':
        return context.l10n.settingsTunStackSystemHint;
      case 'mixed':
        return context.l10n.settingsTunStackMixedHint;
      default:
        return context.l10n.settingsTunStackGvisorHint;
    }
  }

  /// One editable local inbound row: per-type enable switch plus listen,
  /// port, username and password fields. The fields are only built while
  /// the row is enabled; disabled rows collapse to the switch and type
  /// label. Controllers live on [_InboundDraft], so toggling visibility
  /// never resets typed values.
  Widget _buildInboundRow(int index) {
    final _InboundDraft draft = _inboundDrafts[index];
    return Form(
      key: draft.formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(draft.type),
            value: draft.enabled,
            onChanged: (bool value) {
              setState(() {
                draft.enabled = value;
              });
              _saveInbound(index);
            },
          ),
          if (draft.enabled) ...<Widget>[
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: TextFormField(
                    controller: draft.listen,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: context.l10n.settingsListenAddress,
                      prefixIcon: const Icon(Icons.lan_outlined),
                      hintText: LocalInbound.defaultListen,
                    ),
                    validator: (String? value) {
                      final String address = value?.trim() ?? '';
                      if (address.isEmpty) {
                        return context.l10n.settingsListenAddressError;
                      }
                      return null;
                    },
                    onChanged: (String value) => _saveInbound(index),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: draft.port,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.l10n.settingsPort,
                      prefixIcon: const Icon(Icons.numbers),
                      hintText: LocalInbound.defaultPortFor(draft.type)
                          .toString(),
                    ),
                    validator: (String? value) {
                      final int? port = int.tryParse(value?.trim() ?? '');
                      if (port == null || port < 1 || port > 65535) {
                        return context.l10n.settingsPortRangeError;
                      }
                      return null;
                    },
                    onChanged: (String value) => _saveInbound(index),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: draft.username,
              keyboardType: TextInputType.text,
              decoration: InputDecoration(
                labelText: context.l10n.settingsUsernameLabel,
                prefixIcon: const Icon(Icons.person_outline),
                helperText: context.l10n.settingsUsernameHelper,
              ),
              onChanged: (String value) => _saveInbound(index),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: draft.password,
              obscureText: true,
              decoration: InputDecoration(
                labelText: context.l10n.settingsPasswordLabel,
                prefixIcon: const Icon(Icons.key),
              ),
              onChanged: (String value) => _saveInbound(index),
            ),
          ],
        ],
      ),
    );
  }

  /// One editable DNS server row: type dropdown plus (for remote types) an
  /// address field. `local` rows disable the address input - that transport
  /// is the OS resolver and sing-box rejects a `server` key on it. Every
  /// change persists immediately; a trailing button deletes the row.
  Widget _buildDnsRow(int index) {
    final _DnsDraft draft = _dnsDrafts[index];
    final bool local = draft.isLocal;
    return Form(
      key: draft.formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Widget typeField = DropdownButtonFormField<String>(
            initialValue: draft.type,
            decoration: InputDecoration(
              labelText: context.l10n.settingsDnsTypeLabel,
            ),
            items: <DropdownMenuItem<String>>[
              for (final String type in DnsServer.types)
                DropdownMenuItem<String>(value: type, child: Text(type)),
            ],
            onChanged: (String? value) {
              if (value == null) {
                return;
              }
              setState(() => draft.type = value);
              _saveDns();
            },
          );
          final Widget addressField = TextFormField(
            controller: draft.server,
            enabled: !local,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: context.l10n.settingsDnsAddressLabel,
              hintText: local
                  ? context.l10n.settingsDnsLocalHint
                  : _addressHint(draft.type),
              helperText: local
                  ? context.l10n.settingsDnsLocalHelper
                  : _portHint(draft.type),
            ),
            validator: (String? value) {
              if (local) {
                return null;
              }
              if ((value ?? '').trim().isEmpty) {
                return context.l10n.settingsDnsAddressError;
              }
              return null;
            },
            onChanged: (String value) => _saveDns(),
          );
          final Widget deleteButton = IconButton(
            tooltip: context.l10n.settingsRemoveServerTooltip,
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              setState(() {
                _dnsDrafts.removeAt(index).dispose();
              });
              _saveDns();
            },
          );

          if (constraints.maxWidth < 440) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                typeField,
                const SizedBox(height: 12),
                addressField,
                Align(alignment: Alignment.centerRight, child: deleteButton),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: typeField),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: addressField),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: deleteButton,
              ),
            ],
          );
        },
      ),
    );
  }

  /// Placeholder address shown for a [type]'s input field.
  String _addressHint(String type) {
    switch (type) {
      case 'udp':
      case 'tcp':
        return context.l10n.settingsDnsAddressHintIp;
      // tls / quic (the remote types with a TLS handshake).
      default:
        return context.l10n.settingsDnsAddressHintDoh;
    }
  }

  /// The transport's documented default port (53 for udp/tcp per
  /// dns/transport/udp.go and tcp.go, 853 for tls/quic per tls.go and
  /// quic/quic.go of sing-box-extended) - nothing is emitted for it; the
  /// omission IS the documented default.
  String _portHint(String type) {
    switch (type) {
      case 'udp':
      case 'tcp':
        return context.l10n.settingsDnsPortDefault53;
      default:
        return context.l10n.settingsDnsPortDefault853;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ThemeController themeController = context.watch<ThemeController>();
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        title: Text(context.l10n.settingsTabGeneral),
      ),
      body: DesktopContent(
        child: _buildGeneralTab(colorScheme, textTheme, themeController),
      ),
    );
  }

  /// The General page ListView: the settings form plus the immediate-save
  /// connection-mode selector, TUN-only rows and the sniffer/DNS hijack
  /// switches. [controller] is the watched settings controller: the
  /// switches read their values from it so they stay in sync after every
  /// update.
  Widget _buildGeneralTab(
    ColorScheme colorScheme,
    TextTheme textTheme,
    ThemeController themeController,
  ) {
    final SettingsController controller = context.watch<SettingsController>();
    final PlatformCapabilities capabilities = PlatformCapabilities.current;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        shellFloatingPanelClearance,
      ),
      children: <Widget>[
        SettingsSection(
          title: context.l10n.settingsSectionInbound,
          children: <Widget>[
            for (int i = 0; i < _inboundDrafts.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: 16),
              _buildInboundRow(i),
            ],
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        // Connection mode: only offered where the app implements more than
        // one mode. Platforms without a TUN path (Windows, macOS, iOS) run
        // proxy mode and hide the selector entirely.
        if (capabilities.supportsModeChoice) ...<Widget>[
          SettingsSection(
            title: context.l10n.settingsConnectionMode,
            children: <Widget>[
              Text(
                context.l10n.settingsConnectionModeSubtitle,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SegmentedButton<ConnectionMode>(
                segments: <ButtonSegment<ConnectionMode>>[
                  ButtonSegment<ConnectionMode>(
                    value: ConnectionMode.tun,
                    icon: const Icon(Icons.shield_outlined),
                    label: Text(context.l10n.settingsConnectionModeTun),
                  ),
                  ButtonSegment<ConnectionMode>(
                    value: ConnectionMode.proxy,
                    icon: const Icon(Icons.settings_input_component),
                    label: Text(context.l10n.settingsConnectionModeProxy),
                  ),
                ],
                selected: <ConnectionMode>{_connectionMode},
                onSelectionChanged: (Set<ConnectionMode> selection) {
                  final ConnectionMode mode = selection.first;
                  setState(() {
                    _connectionMode = mode;
                  });
                  _saveConnectionMode(mode);
                },
              ),
              const SizedBox(height: 8),
              Text(
                _connectionMode == ConnectionMode.tun
                    ? context.l10n.settingsConnectionModeTunHint
                    : context.l10n.settingsConnectionModeProxyHint,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: settingsSectionGap),
        ],
        // TUN-only rows (stack, Linux capability hint): hidden in proxy mode
        // and on platforms without a TUN implementation.
        if (capabilities.supportsTun &&
            _connectionMode == ConnectionMode.tun) ...<Widget>[
          SettingsSection(
            title: context.l10n.settingsSectionTunnel,
            children: <Widget>[
              Text(
                context.l10n.settingsTunnelSubtitle,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _tunStack,
                // Two-line items (stack + hint): size to their content
                // instead of the default 48-dip item height.
                itemHeight: null,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsTunStackLabel,
                  helperText: context.l10n.settingsTunStackHelper,
                ),
                items: <DropdownMenuItem<String>>[
                  for (final String stack in AppSettings.tunStacks)
                    DropdownMenuItem<String>(
                      value: stack,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(stack),
                          Text(
                            _tunStackHint(stack),
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                selectedItemBuilder: (BuildContext context) => <Widget>[
                  for (final String stack in AppSettings.tunStacks) Text(stack),
                ],
                onChanged: (String? stack) {
                  if (stack == null) {
                    return;
                  }
                  setState(() {
                    _tunStack = stack;
                  });
                  _saveTunStack(stack);
                },
              ),
              if (capabilities.isLinux) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  context.l10n.settingsLinuxTunHint,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (capabilities.isWindows) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  context.l10n.settingsWindowsTunHint,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: settingsSectionGap),
        ],
        // The sniffer applies to the tun and the local proxy inbounds alike,
        // so it stays visible in both modes.
        SettingsTileGroup(
          children: <Widget>[
            SettingsSwitchTile(
              icon: Icons.hearing,
              contentPadding: null,
              title: context.l10n.settingsSniffer,
              subtitle: context.l10n.settingsSnifferSubtitle,
              value: controller.settings.sniffEnabled,
              onChanged: (bool value) => _saveSniffer(value),
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        SettingsSection(
          title: context.l10n.settingsSectionDns,
          children: <Widget>[
            Text(
              context.l10n.settingsDnsSubtitle,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            for (int i = 0; i < _dnsDrafts.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: 16),
              _buildDnsRow(i),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _addDnsServer,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.settingsAddServer),
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _dnsStrategy,
              decoration: InputDecoration(
                labelText: context.l10n.settingsDnsStrategyLabel,
              ),
              items: <DropdownMenuItem<String>>[
                for (final String strategy in const <String>[
                  'ipv4_only',
                  'ipv6_only',
                  'prefer_ipv4',
                  'prefer_ipv6',
                ])
                  DropdownMenuItem<String>(
                    value: strategy,
                    child: Text(strategy),
                  ),
              ],
              onChanged: (String? strategy) {
                if (strategy == null) {
                  return;
                }
                setState(() {
                  _dnsStrategy = strategy;
                });
                _saveDns();
              },
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        SettingsTileGroup(
          children: <Widget>[
            SettingsSwitchTile(
              icon: Icons.dns_outlined,
              contentPadding: null,
              title: context.l10n.settingsDnsHijack,
              subtitle: context.l10n.settingsDnsHijackSubtitle,
              value: controller.settings.dnsHijack,
              onChanged: (bool value) => _saveDnsHijack(value),
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        SettingsSection(
          title: context.l10n.settingsSectionConnection,
          children: <Widget>[
            TextField(
              controller: _apiUrlController,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.l10n.settingsClashApiUrlLabel,
                prefixIcon: const Icon(Icons.dns_outlined),
                hintText: AppSettings.defaultClashApiUrl,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _secretController,
              obscureText: true,
              decoration: InputDecoration(
                labelText: context.l10n.settingsClashApiSecretLabel,
                prefixIcon: const Icon(Icons.key),
                helperText: context.l10n.settingsClashSecretHelper,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('settings-delay-test-url'),
              controller: _delayUrlController,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.l10n.settingsDelayTestUrlLabel,
                prefixIcon: const Icon(Icons.network_check),
                hintText: AppSettings.defaultDelayTestUrl,
                helperText: context.l10n.settingsDelayTestUrlHelper(
                  AppSettings.defaultDelayTestUrl,
                ),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _logLevel,
              decoration: InputDecoration(
                labelText: context.l10n.settingsLogLevelLabel,
                prefixIcon: const Icon(Icons.format_list_bulleted),
              ),
              items: <String>['debug', 'info', 'warning', 'error', 'silent']
                  .map<DropdownMenuItem<String>>(
                    (String level) => DropdownMenuItem<String>(
                      value: level,
                      child: Text(level),
                    ),
                  )
                  .toList(),
              onChanged: (String? level) {
                if (level != null) {
                  setState(() {
                    _logLevel = level;
                  });
                  _saveConnectionSettings();
                }
              },
            ),
            SettingsSwitchTile(
              icon: Icons.public,
              title: context.l10n.settingsSystemProxy,
              subtitle: context.l10n.settingsSystemProxySubtitle,
              value: _enableSystemProxy,
              onChanged: (bool value) {
                setState(() {
                  _enableSystemProxy = value;
                });
                _saveConnectionSettings();
              },
            ),
            SettingsSwitchTile(
              icon: Icons.system_update_alt_outlined,
              title: context.l10n.settingsAutomaticUpdates,
              subtitle: context.l10n.settingsAutomaticUpdatesSubtitle,
              value: controller.settings.checkForUpdates,
              onChanged: _saveCheckForUpdates,
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        SettingsSection(
          title: context.l10n.settingsSectionAppearance,
          children: <Widget>[
            RadioGroup<ThemeMode>(
              groupValue: themeController.themeMode,
              onChanged: (ThemeMode? value) {
                if (value != null) {
                  themeController.setThemeMode(value);
                }
              },
              child: Column(
                children: <Widget>[
                  _ThemeModeTile(
                    title: context.l10n.settingsThemeSystem,
                    mode: ThemeMode.system,
                    icon: Icons.brightness_auto_outlined,
                  ),
                  _ThemeModeTile(
                    title: context.l10n.settingsThemeLight,
                    mode: ThemeMode.light,
                    icon: Icons.light_mode_outlined,
                  ),
                  _ThemeModeTile(
                    title: context.l10n.settingsThemeDark,
                    mode: ThemeMode.dark,
                    icon: Icons.dark_mode_outlined,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        SettingsSection(
          title: context.l10n.settingsSectionAccent,
          children: <Widget>[
            Text(
              context.l10n.settingsAccentSubtitle,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              runSpacing: 14,
              children: <Widget>[
                for (final AccentColor accent in AccentColor.values)
                  _AccentSwatch(accent: accent, controller: themeController),
              ],
            ),
            if (themeController.accent == AccentColor.system &&
                themeController.systemAccent == null)
              Text(
                context.l10n.settingsAccentSystemUnavailable,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 8),
            const Divider(height: 20),
            SettingsSwitchTile(
              icon: Icons.contrast,
              title: context.l10n.settingsAmoled,
              value: themeController.amoled,
              onChanged: (bool value) => themeController.setAmoled(value),
            ),
          ],
        ),
        const SizedBox(height: settingsSectionGap),
        Text(
          context.l10n.settingsClashApiNote,
          style: textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Apps subpage: wraps the body-only [SettingsAppsTab] (formerly the Apps
/// tab) in its own scaffold pushed from the settings menu. Only reachable on
/// platforms with split tunneling (Android).
class AppsSettingsPage extends StatelessWidget {
  const AppsSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        title: Text(context.l10n.settingsTabApps),
      ),
      body: const DesktopContent(child: SettingsAppsTab()),
    );
  }
}

/// Routes subpage: wraps the body-only [SettingsRoutesTab] (formerly the
/// Routes tab) in its own scaffold pushed from the settings menu.
class RoutesSettingsPage extends StatelessWidget {
  const RoutesSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        title: Text(context.l10n.settingsTabRoutes),
      ),
      body: const DesktopContent(child: SettingsRoutesTab()),
    );
  }
}

/// Radio tile for one [ThemeMode]; group state comes from the enclosing
/// [RadioGroup<ThemeMode>].
class _ThemeModeTile extends StatelessWidget {
  const _ThemeModeTile({
    required this.title,
    required this.mode,
    required this.icon,
  });

  final String title;
  final ThemeMode mode;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return RadioListTile<ThemeMode>(
      secondary: SettingsIconAvatar(icon: icon),
      title: Text(title),
      value: mode,
    );
  }
}

/// One circle swatch of the accent picker: [accent]'s own seed color, the
/// resolved platform accent (for [AccentColor.system]) or a primary-to-
/// tertiary gradient while the system accent is still unknown. Tapping it
/// persists the selection through the [ThemeController]; the check icon and
/// the outer border mark the active palette.
class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({required this.accent, required this.controller});

  final AccentColor accent;
  final ThemeController controller;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String label = _accentLabel(context, accent);
    final bool selected = controller.accent == accent;
    // The swatch fill: the palette's own seed, else the resolved platform
    // accent, else the theme seed (System before the platform accent is
    // known, for the check contrast only - the disc shows the gradient).
    final Color fill =
        accent.seed ?? controller.systemAccent ?? colorScheme.primary;
    final Color? swatchColor = accent.seed ?? controller.systemAccent;

    return Tooltip(
      message: label,
      child: InkWell(
        key: ValueKey<String>('accent-swatch-${accent.id}'),
        customBorder: const CircleBorder(),
        onTap: () => controller.setAccent(accent),
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: Container(
            width: 44,
            height: 44,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? colorScheme.primary : Colors.transparent,
                width: 2.5,
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // While the platform accent is unknown the System swatch
                // shows a primary-to-tertiary gradient so the option still
                // reads as "automatic".
                gradient: swatchColor == null
                    ? LinearGradient(
                        colors: <Color>[
                          colorScheme.primary,
                          colorScheme.tertiary,
                        ],
                      )
                    : null,
                color: swatchColor,
              ),
              child: selected
                  ? Icon(
                      Icons.check,
                      size: 20,
                      color:
                          ThemeData.estimateBrightnessForColor(fill) ==
                              Brightness.dark
                          ? Colors.white
                          : Colors.black,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// Localized label of one [AccentColor] palette for tooltips and
/// screen readers.
String _accentLabel(BuildContext context, AccentColor accent) {
  switch (accent) {
    case AccentColor.system:
      return context.l10n.settingsAccentSystem;
    case AccentColor.violet:
      return context.l10n.settingsAccentViolet;
    case AccentColor.blue:
      return context.l10n.settingsAccentBlue;
    case AccentColor.teal:
      return context.l10n.settingsAccentTeal;
    case AccentColor.green:
      return context.l10n.settingsAccentGreen;
    case AccentColor.amber:
      return context.l10n.settingsAccentAmber;
    case AccentColor.orange:
      return context.l10n.settingsAccentOrange;
    case AccentColor.red:
      return context.l10n.settingsAccentRed;
    case AccentColor.pink:
      return context.l10n.settingsAccentPink;
  }
}

/// Editable working copy of one [LocalInbound] row on the settings page.
/// Holds the field controllers and enabled state until the row is saved
/// through the settings controller.
class _InboundDraft {
  _InboundDraft(LocalInbound inbound)
    : type = inbound.type,
      enabled = inbound.enabled,
      listen = TextEditingController(text: inbound.listen),
      port = TextEditingController(text: inbound.port.toString()),
      username = TextEditingController(text: inbound.username),
      password = TextEditingController(text: inbound.password);

  final String type;
  bool enabled;

  final TextEditingController listen;
  final TextEditingController port;
  final TextEditingController username;
  final TextEditingController password;
  final GlobalKey<FormState> formKey = GlobalKey<FormState>();

  /// Mirrors the row validators: a non-empty listen address and a port in
  /// 1..65535. Invalid rows are not persisted.
  bool get valid {
    if (listen.text.trim().isEmpty) {
      return false;
    }
    final int? parsed = int.tryParse(port.text.trim());
    return parsed != null && LocalInbound.isValidPort(parsed);
  }

  LocalInbound toInbound() {
    return LocalInbound(
      type: type,
      enabled: enabled,
      listen: listen.text.trim(),
      port: int.parse(port.text.trim()),
      username: username.text.trim(),
      password: password.text,
    );
  }

  void dispose() {
    listen.dispose();
    port.dispose();
    username.dispose();
    password.dispose();
  }
}

/// Editable working copy of one [DnsServer] row on the settings page.
/// Holds the field controllers and type until the row is saved through
/// the settings controller. The typed text survives switching the type to
/// `local` and back (only the SAVED value is pinned empty for `local`,
/// since sing-box's LocalDNSServerOptions rejects a `server` field).
class _DnsDraft {
  _DnsDraft(DnsServer dns)
    : type = dns.type,
      server = TextEditingController(text: dns.server);

  String type;

  final TextEditingController server;
  final GlobalKey<FormState> formKey = GlobalKey<FormState>();

  bool get isLocal => type == 'local';

  /// Mirrors the row validator: a remote row needs a non-empty address
  /// (`local` rows are always valid - their address input is disabled).
  /// Invalid rows are not persisted.
  bool get valid => isLocal || server.text.trim().isNotEmpty;

  DnsServer toDnsServer() {
    return DnsServer(type: type, server: isLocal ? '' : server.text.trim());
  }

  void dispose() {
    server.dispose();
  }
}
