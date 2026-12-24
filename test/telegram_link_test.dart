// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the Telegram links: the settings page's centered footer
// hands the exact channel URL (ghostTelegramUrl) to the injected UrlOpener
// without touching the seven menu entries above it, and the one-time
// first-launch invitation shows the localized dialog exactly once - the
// storage flag (telegramPromptStorageKey) is persisted BEFORE the dialog
// opens, so a second app over the same SharedPreferences shows no dialog.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_links.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/update_checker.dart';
import 'package:ghost_proxy/backend/url_opener.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/main.dart';
import 'package:ghost_proxy/pages/settings_page.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Test double recording every URL handed to the opener; always resolves
/// true so the failure-snackbar paths stay out of these tests.
class _RecordingUrlOpener {
  final List<String> opened = <String>[];

  UrlOpener get fn => (String url) async {
    opened.add(url);
    return true;
  };
}

/// The provider stack `main()` wires around [GhostApp]; the
/// [ThemeController] is loaded because the first-launch invitation reads
/// its persistence flag through the ALREADY provided controller's
/// preferences (no dedicated provider exists for the dialog).
List<SingleChildWidget> buildAppProviders(SharedPreferences preferences) {
  final ProfilesController profilesController = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  final SettingsController settingsController = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  final LogsController logsController = LogsController();
  return <SingleChildWidget>[
    ChangeNotifierProvider<ThemeController>(
      create: (_) => ThemeController(preferences: preferences)..load(),
    ),
    ChangeNotifierProvider<ProfilesController>.value(value: profilesController),
    ChangeNotifierProvider<SettingsController>.value(value: settingsController),
    ChangeNotifierProvider<LogsController>.value(value: logsController),
    ChangeNotifierProvider<ConnectionController>(
      create: (_) => ConnectionController(
        profiles: profilesController,
        settings: settingsController,
        logs: logsController,
      ),
    ),
  ];
}

/// No-network update checker for the shell tests: the startup update check
/// must never reach the real Forgejo API here.
AppUpdateChecker _noUpdateChecker() {
  return AppUpdateChecker(
    resolveVersion: () async => '1.0.0',
    loadRelease: ({LocalInbound? proxy}) async => null,
  );
}

/// The settings-page harness: the providers the page and its subpages
/// read (mirroring settings_tabs_test.dart), over the same mock
/// preferences.
MultiProvider _buildSettingsHost(
  SharedPreferences preferences,
  SettingsController controller,
  _RecordingUrlOpener opener,
) {
  return MultiProvider(
    providers: <SingleChildWidget>[
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController(preferences: preferences)..load(),
      ),
      ChangeNotifierProvider<ProfilesController>(
        create: (_) =>
            ProfilesController(store: ProfileStore(preferences: preferences))
              ..load(),
      ),
      ChangeNotifierProvider<SettingsController>.value(value: controller),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: SettingsPage(urlOpener: opener.fn),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
  });

  testWidgets('settings footer shows the Telegram link and opens the channel', (
    WidgetTester tester,
  ) async {
    final _RecordingUrlOpener opener = _RecordingUrlOpener();
    final SettingsController settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await settings.load();

    await tester.pumpWidget(_buildSettingsHost(preferences, settings, opener));
    await tester.pumpAndSettle();

    // Six destination rows, the manual update row, plus the
    // divider-separated About action.
    expect(find.byType(ListTile), findsNWidgets(8));
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(6));

    // The centered footer sits DIRECTLY in the scaffold body (outside the
    // list): plain text only, no send icon.
    expect(find.byIcon(Icons.send_outlined), findsNothing);
    expect(find.text('Telegram channel'), findsOneWidget);

    // Tapping the footer hands the EXACT channel URL to the opener.
    await tester.tap(find.text('Telegram channel'));
    await tester.pumpAndSettle();
    expect(opener.opened, <String>[ghostTelegramUrl]);
    // Successful hand-off: no failure snackbar.
    expect(find.text('Could not open the link'), findsNothing);
  });

  testWidgets('settings footer reports a failed hand-off with a snackbar', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    await settings.load();

    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController(preferences: preferences)..load(),
          ),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsPage(urlOpener: (String url) async => false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // A `false` hand-off is reported with the shared failure snackbar.
    await tester.tap(find.text('Telegram channel'));
    await tester.pumpAndSettle();
    expect(find.text('Could not open the link'), findsOneWidget);
  });

  testWidgets('first launch shows the Telegram invitation once', (
    WidgetTester tester,
  ) async {
    // A wide window pins the drawer (and its Telegram link); the default
    // 800x600 test window is below the responsive drawer breakpoint.
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // First launch over empty prefs: the invitation dialog comes up.
    await tester.pumpWidget(
      MultiProvider(
        providers: buildAppProviders(preferences),
        child: GhostApp(updateChecker: _noUpdateChecker()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Stay in touch'), findsOneWidget);
    expect(
      find.text('Join our Telegram channel for updates, tips and help.'),
      findsOneWidget,
    );
    // The drawer uses a plain text link, not a send glyph as a Telegram logo.
    expect(find.byIcon(Icons.send_outlined), findsNothing);
    expect(find.widgetWithText(TextButton, 'Telegram channel'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);
    expect(find.text('Open Telegram'), findsOneWidget);

    // The flag was persisted BEFORE the dialog was raised, so a crash
    // mid-dialog could never re-prompt.
    expect(preferences.getBool(telegramPromptStorageKey), isTrue);

    // 'Not now' dismisses the dialog without opening anything.
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Stay in touch'), findsNothing);

    // A SECOND app over the SAME preferences: no dialog again.
    await tester.pumpWidget(
      MultiProvider(
        providers: buildAppProviders(preferences),
        child: GhostApp(updateChecker: _noUpdateChecker()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Stay in touch'), findsNothing);
    expect(find.text('Open Telegram'), findsNothing);
  });

  testWidgets(
    'accepting the invitation pops the dialog and hands the channel URL '
    'to the opener',
    (WidgetTester tester) async {
      final _RecordingUrlOpener opener = _RecordingUrlOpener();
      await tester.pumpWidget(
        MultiProvider(
          providers: buildAppProviders(preferences),
          child: GhostApp(
            urlOpener: opener.fn,
            updateChecker: _noUpdateChecker(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Stay in touch'), findsOneWidget);
      await tester.tap(find.text('Open Telegram'));
      await tester.pumpAndSettle();

      expect(find.text('Stay in touch'), findsNothing);
      expect(opener.opened, <String>[ghostTelegramUrl]);
      expect(preferences.getBool(telegramPromptStorageKey), isTrue);
    },
  );
}
