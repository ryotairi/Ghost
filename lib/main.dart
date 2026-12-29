// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backend/app_links.dart';
import 'backend/app_settings.dart';
import 'backend/deep_links.dart';
import 'backend/device_identity.dart';
import 'backend/platform_capabilities.dart';
import 'backend/profile_store.dart';
import 'backend/update_checker.dart';
import 'backend/url_opener.dart';
import 'controllers/connection_controller.dart';
import 'controllers/logs_controller.dart';
import 'controllers/profiles_controller.dart';
import 'controllers/settings_controller.dart';
import 'pages/app_update_dialog.dart';
import 'pages/connections_page.dart';
import 'pages/dashboard_page.dart';
import 'pages/linux_sudo_dialog.dart';
import 'pages/logs_page.dart';
import 'pages/profiles_page.dart';
import 'pages/settings_device_identity_page.dart';
import 'pages/settings_page.dart';
import 'pages/shell_navigation.dart';
import 'theme.dart';
import 'utils/l10n.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final SharedPreferences preferences = await SharedPreferences.getInstance();

  final ThemeController themeController = ThemeController(
    preferences: preferences,
  )..load();
  final ProfilesController profilesController = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  final SettingsController settingsController = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  final DeviceIdentityController deviceIdentityController =
      DeviceIdentityController(
        store: DeviceIdentityStore(preferences: preferences),
      );
  final LogsController logsController = LogsController();
  final ConnectionController connectionController = ConnectionController(
    profiles: profilesController,
    settings: settingsController,
    logs: logsController,
    // qWDTT binds a password to a device id; reuse the install identity so
    // app restarts and offline probes keep the same server-side device.
    qwdttDeviceID: () => deviceIdentityController.identity.hwid,
  );

  await Future.wait(<Future<void>>[
    profilesController.load(),
    settingsController.load(),
    deviceIdentityController.load(),
    // Resolves the Material You accent (no-op off Android 12+) before the
    // first frame so `system` does not flash the violet fallback and then
    // repaint.
    themeController.refreshSystemAccent(),
  ]);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeController>.value(value: themeController),
        ChangeNotifierProvider<ProfilesController>.value(
          value: profilesController,
        ),
        ChangeNotifierProvider<SettingsController>.value(
          value: settingsController,
        ),
        ChangeNotifierProvider<LogsController>.value(value: logsController),
        ChangeNotifierProvider<ConnectionController>.value(
          value: connectionController,
        ),
        ChangeNotifierProvider<DeviceIdentityController>.value(
          value: deviceIdentityController,
        ),
      ],
      child: const GhostApp(),
    ),
  );
}

/// Root widget: wires the Material 3 themes and the responsive navigation
/// shell. Theme mode/accent/AMOLED selection live in [ThemeController], the
/// seed color and AMOLED flag are baked into both `MaterialApp` themes.
/// The shell also owns the one-time Telegram invitation shown on first
/// launch through [GhostApp.urlOpener].
class GhostApp extends StatefulWidget {
  const GhostApp({
    super.key,
    this.urlOpener = defaultUrlOpener,
    this.updateChecker = const AppUpdateChecker(),
  });

  /// Opens [ghostTelegramUrl] when the first-launch invitation is
  /// accepted ([defaultUrlOpener]); injectable in tests.
  final UrlOpener urlOpener;

  /// Performs the startup update check ([AppUpdateChecker]); injectable in
  /// tests so the shell never touches the network there.
  final AppUpdateChecker updateChecker;

  @override
  State<GhostApp> createState() => _GhostAppState();
}

/// Observes app lifecycle: when the app resumes ([AppLifecycleState.resumed],
/// e.g. after the user changed the wallpaper or a themed system setting), the
/// platform accent is re-read so the `system` palette follows along.
class _GhostAppState extends State<GhostApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      // Desktop sing-box is a child process: stop it when the window/app is
      // gone, otherwise it stays orphaned with the Clash API port open. The
      // Android VPN service intentionally keeps running across UI teardown.
      if (!PlatformCapabilities.current.usesVpnService) {
        context.read<ConnectionController>().shutdown();
      }
      return;
    }
    if (state == AppLifecycleState.resumed) {
      // Idempotent: only notifies listeners when the accent changed.
      context.read<ThemeController>().refreshSystemAccent();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeController themeController = context.watch<ThemeController>();
    return MaterialApp(
      title: 'Ghost',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildGhostTheme(
        Brightness.light,
        seedColor: themeController.seedColor,
        amoled: themeController.amoled,
      ),
      darkTheme: buildGhostTheme(
        Brightness.dark,
        seedColor: themeController.seedColor,
        amoled: themeController.amoled,
      ),
      themeMode: themeController.themeMode,
      home: GhostShell(
        urlOpener: widget.urlOpener,
        updateChecker: widget.updateChecker,
      ),
    );
  }
}

/// Responsive Material 3 navigation shell: a permanent NavigationDrawer on
/// desktops/tablets and a modal drawer on compact phones. Page state survives
/// destination switches via an [IndexedStack], while one floating VPN panel
/// stays visible above every destination.
class GhostShell extends StatefulWidget {
  const GhostShell({
    super.key,
    this.urlOpener = defaultUrlOpener,
    this.updateChecker = const AppUpdateChecker(),
  });

  /// Opens the first-launch invitation's Telegram link (wired through the
  /// hosting [GhostApp]).
  final UrlOpener urlOpener;

  /// Runs the automatic startup update check (and any tunnel-proxied retry);
  /// wired through the hosting [GhostApp].
  final AppUpdateChecker updateChecker;

  @override
  State<GhostShell> createState() => _GhostShellState();
}

class _GhostShellState extends State<GhostShell> {
  /// ExteraNext's column breakpoint (2 * 380 + 80): the permanent drawer is
  /// shown only when the WINDOW is wide enough. A narrow desktop window uses
  /// the same modal drawer as a phone instead of always pinning the sidebar.
  static const double _drawerBreakpoint = 840;
  static const double _drawerWidth = 280;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  late final List<Widget> _pages = <Widget>[
    const DashboardPage(showConnectionPanel: false),
    const GeneralSettingsPage(),
    const SettingsDeviceIdentityPage(),
    if (PlatformCapabilities.current.supportsSplitTunnel)
      const AppsSettingsPage(),
    const RoutesSettingsPage(),
    const ConnectionsPage(),
    const LogsPage(),
  ];

  int _index = 0;

  /// Destinations are mounted on first use, then kept alive by IndexedStack.
  final Set<int> _visited = <int>{0};

  /// Controllers observed for the deferred tunnel-proxied update retry;
  /// attached once the providers exist (after the first frame) and detached
  /// in [dispose].
  ConnectionController? _updateConnection;
  SettingsController? _updateSettings;

  /// True once the startup flow has started its single automatic direct
  /// check (or decided not to, because the preference is off).
  bool _updateCheckStarted = false;

  /// Guards against overlapping automatic direct/proxy requests.
  bool _updateCheckInFlight = false;

  /// Set when the automatic direct request failed; consumed by the first
  /// proxy attempt (cleared BEFORE it runs, so a failing proxy request is
  /// retried only on a later launch or manual check, never on every
  /// controller notification).
  bool _proxyRetryPending = false;

  bool _disposed = false;

  /// Android `ghost://add/...` deep-link subscription and the payload
  /// buffered until the startup dialogs (first-run Telegram invitation) are
  /// out of the way.
  StreamSubscription<String>? _deepLinkSubscription;
  String? _pendingDeepLinkInput;
  bool _startupFlowComplete = false;
  bool _deepLinkDialogOpen = false;

  @override
  void initState() {
    super.initState();
    if (PlatformCapabilities.current.isAndroid) {
      _deepLinkSubscription = ghostDeepLinks().listen(
        _onGhostDeepLink,
        onError: (Object _) {
          // A missing native channel (desktop build, plugin hot-reload) must
          // never crash the shell; QR/paste import still works.
        },
      );
    }
    // The invitation is offered once after the first frame: the shell (and
    // the [ThemeController] it reads the prefs through) must be mounted
    // below the MaterialApp before the dialog can be built. The automatic
    // update check runs only after the invitation has been dismissed, so
    // the two AlertDialogs never overlap.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _attachElevationPrompt();
      _runStartupFlow();
    });
  }

  /// Buffers a `ghost://add/...` link and opens the add dialog once startup
  /// is done. Non-add links are ignored (the manifest only routes add links
  /// here anyway).
  void _onGhostDeepLink(String raw) {
    final String? input = decodeGhostAddDeepLink(raw);
    if (input == null || input.isEmpty || _disposed) {
      return;
    }
    _pendingDeepLinkInput = input;
    if (_startupFlowComplete) {
      unawaited(_maybeShowPendingDeepLink());
    }
  }

  Future<void> _maybeShowPendingDeepLink() async {
    final String? input = _pendingDeepLinkInput;
    if (input == null || _deepLinkDialogOpen || _disposed || !mounted) {
      return;
    }
    _pendingDeepLinkInput = null;
    _deepLinkDialogOpen = true;
    try {
      await showAddProfileDialog(context, initialInput: input);
    } finally {
      _deepLinkDialogOpen = false;
    }
    if (_pendingDeepLinkInput != null && mounted && !_disposed) {
      unawaited(_maybeShowPendingDeepLink());
    }
  }

  /// Controller whose Linux TUN connects may need a sudo password; the
  /// prompt callback is installed here because only the UI owns a context
  /// that can show a dialog.
  ConnectionController? _promptConnection;

  /// Shows the sudo password dialog for a Linux TUN connect. A cancelled
  /// dialog resolves null, which makes the controller abort the connect.
  Future<String?> _promptLinuxPassword() {
    if (!mounted) {
      return Future<String?>.value();
    }
    return showLinuxSudoPasswordDialog(context);
  }

  void _attachElevationPrompt() {
    final ConnectionController connection = context
        .read<ConnectionController>();
    if (identical(_promptConnection, connection)) {
      return;
    }
    _promptConnection = connection;
    connection.linuxPasswordPrompt = _promptLinuxPassword;
  }

  Future<void> _runStartupFlow() async {
    await _maybeOfferTelegram();
    _startupFlowComplete = true;
    // Show a deep-linked add dialog before the automatic update check so
    // the two dialogs never stack on a cold start.
    await _maybeShowPendingDeepLink();
    await _maybeCheckForUpdates();
  }

  /// The one-time Telegram invitation: reads the persistence flag through
  /// the ALREADY provided [ThemeController.preferences] (no extra
  /// provider - the invitation is checked exactly once, right after the
  /// first frame, and every later launch simply sees the persisted flag).
  /// The flag is set to `true` BEFORE the dialog opens, so a crash or kill
  /// while the invitation is up can never re-prompt on the next launch.
  Future<void> _maybeOfferTelegram() async {
    if (!mounted) {
      return;
    }
    final SharedPreferences preferences = context
        .read<ThemeController>()
        .preferences;
    if (preferences.getBool(telegramPromptStorageKey) ?? false) {
      return;
    }
    // Persist FIRST (see the doc comment above).
    await preferences.setBool(telegramPromptStorageKey, true);
    if (!mounted) {
      return;
    }
    // Captured before the await below so no context lookup happens across
    // an async gap.
    final AppLocalizations l10n = context.l10n;
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(l10n.onboardingTelegramTitle),
        content: Text(l10n.onboardingTelegramBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.commonNotNow),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              unawaited(widget.urlOpener(ghostTelegramUrl));
            },
            child: Text(l10n.onboardingTelegramJoin),
          ),
        ],
      ),
    );
  }

  /// The single automatic direct update check. Runs after the Telegram
  /// invitation flow; silent for same/older releases and every failure. A
  /// direct failure arms the tunnel-proxied retry, which fires immediately
  /// when the tunnel is already connected.
  Future<void> _maybeCheckForUpdates() async {
    if (!mounted || _disposed || _updateCheckStarted) {
      return;
    }
    _updateCheckStarted = true;
    final SettingsController settings = context.read<SettingsController>();
    final ConnectionController connection = context
        .read<ConnectionController>();
    _attachUpdateListeners(settings, connection);
    if (!settings.settings.checkForUpdates) {
      return;
    }
    if (_updateCheckInFlight) {
      return;
    }
    _updateCheckInFlight = true;
    AppUpdate? update;
    bool failed = false;
    try {
      update = await widget.updateChecker.check();
    } catch (_) {
      // Automatic failures are silent; the retry is deferred to a connected
      // tunnel.
      failed = true;
    }
    _updateCheckInFlight = false;
    if (!mounted || _disposed) {
      return;
    }
    if (failed) {
      _proxyRetryPending = true;
      await _maybeRetryThroughProxy();
      return;
    }
    if (update != null) {
      await showAppUpdateDialog(context, update, urlOpener: widget.urlOpener);
    }
  }

  /// Attaches the update retry listeners exactly once; the shell's providers
  /// exist by the time the post-frame startup flow runs.
  void _attachUpdateListeners(
    SettingsController settings,
    ConnectionController connection,
  ) {
    if (identical(_updateSettings, settings) &&
        identical(_updateConnection, connection)) {
      return;
    }
    _updateSettings?.removeListener(_onUpdateControllersChanged);
    _updateConnection?.removeListener(_onUpdateControllersChanged);
    _updateSettings = settings;
    _updateConnection = connection;
    settings.addListener(_onUpdateControllersChanged);
    connection.addListener(_onUpdateControllersChanged);
  }

  /// A connected tunnel (or a re-enabled preference) is the trigger for the
  /// armed proxy retry; no periodic poll exists.
  void _onUpdateControllersChanged() {
    if (_disposed || !_proxyRetryPending) {
      return;
    }
    unawaited(_maybeRetryThroughProxy());
  }

  /// Runs the ONE armed proxy retry when the preference is still on, the
  /// tunnel is connected with a live client, and an HTTP-capable inbound is
  /// enabled. The pending flag is cleared before the request so a failure
  /// stays silent and is not retried on later notifications.
  Future<void> _maybeRetryThroughProxy() async {
    if (!mounted || _disposed || !_proxyRetryPending) {
      return;
    }
    final SettingsController? settings = _updateSettings;
    final ConnectionController? connection = _updateConnection;
    if (settings == null || connection == null) {
      return;
    }
    if (!settings.settings.checkForUpdates) {
      return;
    }
    if (connection.status != ConnectionStatus.connected ||
        connection.client == null) {
      return;
    }
    final LocalInbound? inbound = updateProxyInbound(
      settings.settings.localInbounds,
    );
    if (inbound == null) {
      return;
    }
    if (_updateCheckInFlight) {
      return;
    }
    _proxyRetryPending = false;
    _updateCheckInFlight = true;
    AppUpdate? update;
    try {
      update = await widget.updateChecker.check(proxy: inbound);
    } catch (_) {
      // Silent: automatic failures never surface UI, and this attempt is
      // not repeated on controller notifications.
      update = null;
    }
    _updateCheckInFlight = false;
    if (!mounted || _disposed) {
      return;
    }
    if (update != null) {
      await showAppUpdateDialog(context, update, urlOpener: widget.urlOpener);
    }
  }

  void _select(int value) {
    if (value != _index) {
      setState(() {
        _index = value;
        _visited.add(value);
      });
    }
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      _scaffoldKey.currentState!.closeDrawer();
    }
  }

  List<_ShellDestination> _destinations(BuildContext context) {
    return <_ShellDestination>[
      _ShellDestination(
        label: context.l10n.navDashboard,
        icon: Icons.dashboard_outlined,
        selectedIcon: Icons.dashboard,
      ),
      _ShellDestination(
        label: context.l10n.settingsTabGeneral,
        icon: Icons.tune_outlined,
        selectedIcon: Icons.tune,
      ),
      _ShellDestination(
        label: context.l10n.settingsDeviceIdentity,
        icon: Icons.fingerprint,
        selectedIcon: Icons.fingerprint,
      ),
      if (PlatformCapabilities.current.supportsSplitTunnel)
        _ShellDestination(
          label: context.l10n.settingsTabApps,
          icon: Icons.apps_outlined,
          selectedIcon: Icons.apps,
        ),
      _ShellDestination(
        label: context.l10n.settingsTabRoutes,
        icon: Icons.alt_route,
        selectedIcon: Icons.alt_route,
      ),
      _ShellDestination(
        label: context.l10n.navConnections,
        icon: Icons.lan_outlined,
        selectedIcon: Icons.lan,
      ),
      _ShellDestination(
        label: context.l10n.navLogs,
        icon: Icons.receipt_long_outlined,
        selectedIcon: Icons.receipt_long,
      ),
    ];
  }

  NavigationDrawerDestination _drawerDestination(
    _ShellDestination destination,
  ) {
    return NavigationDrawerDestination(
      icon: Icon(destination.icon),
      selectedIcon: Icon(destination.selectedIcon),
      label: Expanded(
        child: Text(destination.label, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _buildDrawer(
    List<_ShellDestination> destinations, {
    required bool permanent,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Widget drawer = NavigationDrawer(
      key: const ValueKey<String>('app-navigation-drawer'),
      selectedIndex: _index,
      onDestinationSelected: _select,
      elevation: permanent ? 0 : 1,
      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 28, 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Ghost',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
        ),
        _drawerDestination(destinations.first),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 28, 8),
          child: Text(
            context.l10n.navSettings,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        for (final _ShellDestination destination in destinations.skip(1))
          _drawerDestination(destination),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 28, vertical: 12),
          child: Divider(),
        ),
        SettingsDrawerActions(
          urlOpener: widget.urlOpener,
          updateChecker: widget.updateChecker,
        ),
        const SizedBox(height: 16),
      ],
    );
    if (!permanent) {
      return drawer;
    }
    // The pinned desktop/tablet sidebar is flush with the window edge, so it
    // must not keep the modal drawer's rounded trailing corners.
    final ThemeData theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        // NavigationDrawer delegates its surface to Drawer, whose shape is
        // controlled by DrawerThemeData.
        drawerTheme: theme.drawerTheme.copyWith(
          shape: const RoundedRectangleBorder(),
        ),
      ),
      child: drawer,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _deepLinkSubscription?.cancel();
    _deepLinkSubscription = null;
    ShellDrawerHost.clear();
    _promptConnection?.linuxPasswordPrompt = null;
    _promptConnection = null;
    _updateSettings?.removeListener(_onUpdateControllersChanged);
    _updateConnection?.removeListener(_onUpdateControllersChanged);
    _updateSettings = null;
    _updateConnection = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<_ShellDestination> destinations = _destinations(context);
    assert(destinations.length == _pages.length);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Window width, not the host OS, decides whether the drawer is
        // permanent (same responsive behavior as ExteraNext).
        final bool permanent = constraints.maxWidth >= _drawerBreakpoint;
        ShellDrawerHost.update(
          showMenuButton: !permanent,
          openDrawer: () => _scaffoldKey.currentState?.openDrawer(),
        );
        return ShellNavigationScope(
          showMenuButton: !permanent,
          openDrawer: () => _scaffoldKey.currentState?.openDrawer(),
          child: Scaffold(
            key: _scaffoldKey,
            drawer: permanent
                ? null
                : _buildDrawer(destinations, permanent: false),
            drawerEnableOpenDragGesture: !permanent,
            body: Row(
              children: <Widget>[
                if (permanent)
                  SizedBox(
                    width: _drawerWidth,
                    child: _buildDrawer(destinations, permanent: true),
                  ),
                Expanded(
                  child: Scaffold(
                    extendBody: true,
                    body: IndexedStack(
                      index: _index,
                      children: <Widget>[
                        for (int i = 0; i < _pages.length; i++)
                          if (_visited.contains(i))
                            _pages[i]
                          else
                            const SizedBox.shrink(),
                      ],
                    ),
                    bottomNavigationBar: const ConnectionPanel(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ShellDestination {
  const _ShellDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}
