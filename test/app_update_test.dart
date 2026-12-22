// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for update checks: the default-enabled General switch and its
// persisted disable, the automatic startup dialog, disabled automatic checks
// making zero loader calls, the deferred tunnel-proxied automatic retry, the
// silent automatic failure paths, and the manual check paths (update, latest,
// failure, immediate proxy fallback) including Download opening the release
// page. Every test injects fake version/loader behavior so no real network is
// touched, and the fake tunnel is a ConnectionController subclass.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_links.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/clash_api_client.dart';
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

const ForgejoRelease _newerRelease = ForgejoRelease(
  tagName: '1.2.0',
  name: 'Ghost 1.2.0',
  body: 'Release notes',
  htmlUrl: 'https://source.extera.xyz/rustyraven/Ghost/releases/tag/v1.2.0',
);

/// Fake tunnel/API state layered over the real controller so the shell and
/// the settings page can observe "connected with a live client".
class _FakeConnectionController extends ConnectionController {
  _FakeConnectionController({
    required super.profiles,
    required super.settings,
    required super.logs,
  });

  ConnectionStatus _fakeStatus = ConnectionStatus.disconnected;
  ClashApiClient? _fakeClient;

  @override
  ConnectionStatus get status => _fakeStatus;

  @override
  ClashApiClient? get client => _fakeClient;

  void setTunnel({required ConnectionStatus status, ClashApiClient? client}) {
    _fakeStatus = status;
    _fakeClient = client;
    notifyListeners();
  }
}

/// Records every loader invocation (null == direct) and answers through
/// [handler], so tests control failures and releases deterministically.
class _UpdateBackend {
  _UpdateBackend(this.handler);

  final Future<ForgejoRelease?> Function(LocalInbound? proxy) handler;
  final List<LocalInbound?> calls = <LocalInbound?>[];

  AppUpdateChecker get checker => AppUpdateChecker(
    resolveVersion: () async => '1.0.0',
    loadRelease: ({LocalInbound? proxy}) {
      calls.add(proxy);
      return handler(proxy);
    },
  );
}

class _RecordingOpener {
  final List<String> opened = <String>[];
  bool result = true;

  UrlOpener get fn => (String url) async {
    opened.add(url);
    return result;
  };
}

/// Creates the provider graph the shell expects around [GhostApp], with the
/// fake connection controller shared with the test.
class _AppHost {
  _AppHost({
    required this.preferences,
    required this.settings,
    required this.checker,
    required this.opener,
  }) {
    profiles = ProfilesController(
      store: ProfileStore(preferences: preferences),
    );
    logs = LogsController();
    connection = _FakeConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
  }

  final SharedPreferences preferences;
  final SettingsController settings;
  final AppUpdateChecker checker;
  final UrlOpener opener;
  late final ProfilesController profiles;
  late final LogsController logs;
  late final _FakeConnectionController connection;

  Widget build() {
    return MultiProvider(
      providers: <SingleChildWidget>[
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController(preferences: preferences)..load(),
        ),
        ChangeNotifierProvider<ProfilesController>.value(value: profiles),
        ChangeNotifierProvider<SettingsController>.value(value: settings),
        ChangeNotifierProvider<LogsController>.value(value: logs),
        ChangeNotifierProvider<ConnectionController>.value(value: connection),
      ],
      child: GhostApp(urlOpener: opener, updateChecker: checker),
    );
  }
}

/// Settings-page harness; [withConnection] can be false to prove the page
/// (and the new manual row) does not require a ConnectionController until the
/// row is tapped.
Widget _settingsHost({
  required SharedPreferences preferences,
  required SettingsController settings,
  required AppUpdateChecker checker,
  required UrlOpener opener,
  _FakeConnectionController? connection,
}) {
  final List<SingleChildWidget> providers = <SingleChildWidget>[
    ChangeNotifierProvider<ThemeController>(
      create: (_) => ThemeController(preferences: preferences)..load(),
    ),
    ChangeNotifierProvider<SettingsController>.value(value: settings),
    if (connection != null)
      ChangeNotifierProvider<ConnectionController>.value(value: connection),
  ];
  return MultiProvider(
    providers: providers,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: SettingsPage(urlOpener: opener, updateChecker: checker),
    ),
  );
}

Future<SharedPreferences> _freshPreferences() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  return SharedPreferences.getInstance();
}

Future<SettingsController> _loadedSettings(
  SharedPreferences preferences,
) async {
  final SettingsController settings = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  await settings.load();
  return settings;
}

Future<_FakeConnectionController> _fakeConnection(
  SharedPreferences preferences,
  SettingsController settings,
) async {
  final ProfilesController profiles = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  final LogsController logs = LogsController();
  return _FakeConnectionController(
    profiles: profiles,
    settings: settings,
    logs: logs,
  );
}

/// Pumps the shell with the Telegram invitation already dismissed, so the
/// startup flow proceeds straight to the automatic update check.
Future<void> _pumpApp(WidgetTester tester, _AppHost host) async {
  await host.preferences.setBool(telegramPromptStorageKey, true);
  await tester.pumpWidget(host.build());
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;

  setUp(() async {
    preferences = await _freshPreferences();
  });

  testWidgets('General switch defaults enabled and persists a disable', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => null,
    );

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Automatic update checks'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    final Finder tile = find.widgetWithText(
      SwitchListTile,
      'Automatic update checks',
    );
    expect(tile, findsOneWidget);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(settings.settings.checkForUpdates, isFalse);

    final SettingsController reloaded = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    )..load();
    expect(reloaded.settings.checkForUpdates, isFalse);
  });

  testWidgets('automatic update shows the dialog and Download opens the page', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => _newerRelease,
    );
    final _AppHost host = _AppHost(
      preferences: preferences,
      settings: settings,
      checker: backend.checker,
      opener: opener.fn,
    );

    await _pumpApp(tester, host);

    expect(backend.calls, hasLength(1));
    expect(backend.calls.single, isNull);
    expect(find.text('Update available'), findsOneWidget);
    expect(
      find.text('Ghost 1.2.0 is available. Installed version: 1.0.0.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();

    expect(opener.opened, <String>[_newerRelease.htmlUrl]);
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('disabled automatic checks make zero loader calls', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    await settings.update(settings.settings.copyWith(checkForUpdates: false));
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => _newerRelease,
    );
    final _AppHost host = _AppHost(
      preferences: preferences,
      settings: settings,
      checker: backend.checker,
      opener: opener.fn,
    );

    await _pumpApp(tester, host);

    expect(backend.calls, isEmpty);
    expect(find.text('Update available'), findsNothing);
    expect(find.text('Could not check for updates'), findsNothing);
  });

  testWidgets(
    'automatic direct failure retries once through the proxy after connect',
    (WidgetTester tester) async {
      final SettingsController settings = await _loadedSettings(preferences);
      final _RecordingOpener opener = _RecordingOpener();
      final _UpdateBackend backend = _UpdateBackend((
        LocalInbound? proxy,
      ) async {
        if (proxy == null) {
          throw const SocketException('offline');
        }
        return _newerRelease;
      });
      final _AppHost host = _AppHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
      );

      await _pumpApp(tester, host);

      // Direct leg failed: silent, retry armed, no UI.
      expect(backend.calls, hasLength(1));
      expect(backend.calls.single, isNull);
      expect(find.text('Update available'), findsNothing);
      expect(find.text('Could not check for updates'), findsNothing);

      final ClashApiClient client = ClashApiClient(
        baseUrl: 'http://127.0.0.1:9090',
      );
      addTearDown(client.close);
      host.connection.setTunnel(
        status: ConnectionStatus.connected,
        client: client,
      );
      await tester.pumpAndSettle();

      // Exactly one proxy attempt, through the enabled http inbound.
      expect(backend.calls, hasLength(2));
      expect(backend.calls[1], isNotNull);
      expect(backend.calls[1]!.type, 'http');
      expect(find.text('Update available'), findsOneWidget);

      // The pending retry was consumed: further notifications stay silent.
      host.connection.setTunnel(
        status: ConnectionStatus.connected,
        client: client,
      );
      await tester.pumpAndSettle();
      expect(backend.calls, hasLength(2));
    },
  );

  testWidgets('a failed automatic proxy retry is silent and not repeated', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => throw const SocketException('offline'),
    );
    final _AppHost host = _AppHost(
      preferences: preferences,
      settings: settings,
      checker: backend.checker,
      opener: opener.fn,
    );

    await _pumpApp(tester, host);
    expect(backend.calls, hasLength(1));

    final ClashApiClient client = ClashApiClient(
      baseUrl: 'http://127.0.0.1:9090',
    );
    addTearDown(client.close);
    host.connection.setTunnel(
      status: ConnectionStatus.connected,
      client: client,
    );
    await tester.pumpAndSettle();
    expect(backend.calls, hasLength(2));

    for (int i = 0; i < 3; i++) {
      host.connection.setTunnel(
        status: ConnectionStatus.connected,
        client: client,
      );
      await tester.pumpAndSettle();
    }
    expect(backend.calls, hasLength(2));
    expect(find.text('Update available'), findsNothing);
    expect(find.text('Could not check for updates'), findsNothing);
  });

  testWidgets('manual check shows an update even with automatic checks off', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    await settings.update(settings.settings.copyWith(checkForUpdates: false));
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => _newerRelease,
    );
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(backend.calls, <LocalInbound?>[null]);
    expect(find.text('Update available'), findsOneWidget);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('manual check reports the latest version', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => null,
    );
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(find.text('You have the latest version'), findsOneWidget);
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('manual direct failure without a tunnel shows the failure', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => throw const SocketException('offline'),
    );
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(backend.calls, hasLength(1));
    expect(find.text('Could not check for updates'), findsOneWidget);
  });

  testWidgets('manual direct failure retries through the connected proxy', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend((LocalInbound? proxy) async {
      if (proxy == null) {
        throw const SocketException('offline');
      }
      return _newerRelease;
    });
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);
    final ClashApiClient client = ClashApiClient(
      baseUrl: 'http://127.0.0.1:9090',
    );
    addTearDown(client.close);
    connection.setTunnel(status: ConnectionStatus.connected, client: client);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(backend.calls, hasLength(2));
    expect(backend.calls.first, isNull);
    expect(backend.calls[1]!.type, 'http');
    expect(find.text('Update available'), findsOneWidget);
  });

  testWidgets('manual proxy retry failure shows the failure snackbar', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener();
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => throw const SocketException('offline'),
    );
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);
    final ClashApiClient client = ClashApiClient(
      baseUrl: 'http://127.0.0.1:9090',
    );
    addTearDown(client.close);
    connection.setTunnel(status: ConnectionStatus.connected, client: client);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(backend.calls, hasLength(2));
    expect(find.text('Could not check for updates'), findsOneWidget);
  });

  testWidgets('a failed Download hand-off shows the URL failure snackbar', (
    WidgetTester tester,
  ) async {
    final SettingsController settings = await _loadedSettings(preferences);
    final _RecordingOpener opener = _RecordingOpener()..result = false;
    final _UpdateBackend backend = _UpdateBackend(
      (LocalInbound? proxy) async => _newerRelease,
    );
    final _FakeConnectionController connection = await _fakeConnection(
      preferences,
      settings,
    );
    addTearDown(connection.dispose);

    await tester.pumpWidget(
      _settingsHost(
        preferences: preferences,
        settings: settings,
        checker: backend.checker,
        opener: opener.fn,
        connection: connection,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();

    expect(opener.opened, <String>[_newerRelease.htmlUrl]);
    expect(find.text('Could not open the link'), findsOneWidget);
  });
}
