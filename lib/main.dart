// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backend/app_links.dart';
import 'backend/app_settings.dart';
import 'backend/device_identity.dart';
import 'backend/profile_store.dart';
import 'backend/url_opener.dart';
import 'controllers/connection_controller.dart';
import 'controllers/logs_controller.dart';
import 'controllers/profiles_controller.dart';
import 'controllers/settings_controller.dart';
import 'pages/dashboard_page.dart';
import 'pages/settings_page.dart';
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
  const GhostApp({super.key, this.urlOpener = defaultUrlOpener});

  /// Opens [ghostTelegramUrl] when the first-launch invitation is
  /// accepted ([defaultUrlOpener]); injectable in tests.
  final UrlOpener urlOpener;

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
      home: GhostShell(urlOpener: widget.urlOpener),
    );
  }
}

/// Responsive navigation shell: NavigationRail on wide windows/tablets,
/// NavigationBar on compact screens. Page state survives tab switches via
/// an [IndexedStack].
class GhostShell extends StatefulWidget {
  const GhostShell({super.key, this.urlOpener = defaultUrlOpener});

  /// Opens the first-launch invitation's Telegram link (wired through the
  /// hosting [GhostApp]).
  final UrlOpener urlOpener;

  @override
  State<GhostShell> createState() => _GhostShellState();
}

class _GhostShellState extends State<GhostShell> {
  /// Minimum width at which the NavigationRail is shown instead of the
  /// bottom NavigationBar.
  static const double _railBreakpoint = 800;

  static const List<IconData> _icons = <IconData>[
    Icons.dashboard_outlined,
    Icons.settings_outlined,
  ];

  static const List<IconData> _selectedIcons = <IconData>[
    Icons.dashboard,
    Icons.settings,
  ];

  static const List<Widget> _pages = <Widget>[DashboardPage(), SettingsPage()];

  int _index = 0;

  @override
  void initState() {
    super.initState();
    // The invitation is offered once after the first frame: the shell (and
    // the [ThemeController] it reads the prefs through) must be mounted
    // below the MaterialApp before the dialog can be built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOfferTelegram());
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

  void _select(int value) {
    if (value == _index) {
      return;
    }
    setState(() {
      _index = value;
    });
  }

  List<NavigationRailDestination> _buildRailDestinations(List<String> labels) {
    return <NavigationRailDestination>[
      for (int i = 0; i < labels.length; i++)
        NavigationRailDestination(
          icon: Icon(_icons[i]),
          selectedIcon: Icon(_selectedIcons[i]),
          label: Text(labels[i]),
        ),
    ];
  }

  List<Widget> _buildBarDestinations(List<String> labels) {
    return <Widget>[
      for (int i = 0; i < labels.length; i++)
        NavigationDestination(
          icon: Icon(_icons[i]),
          selectedIcon: Icon(_selectedIcons[i]),
          label: labels[i],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    // Localized navigation labels: resolvable here where context is below
    // the MaterialApp (which wires the localizations delegates above). The
    // shell keeps only Dashboard and Settings: Profiles (management) and
    // Groups (live groups/delays) are pushed routes from the Dashboard.
    final List<String> labels = <String>[
      context.l10n.navDashboard,
      context.l10n.navSettings,
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= _railBreakpoint;
        if (wide) {
          return Scaffold(
            body: Row(
              children: <Widget>[
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  labelType: NavigationRailLabelType.all,
                  destinations: _buildRailDestinations(labels),
                ),
                const VerticalDivider(width: 1, thickness: 1),
                Expanded(
                  child: IndexedStack(index: _index, children: _pages),
                ),
              ],
            ),
          );
        }
        return Scaffold(
          body: IndexedStack(index: _index, children: _pages),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _select,
            destinations: _buildBarDestinations(labels)
                .cast<NavigationDestination>(),
          ),
        );
      },
    );
  }
}
