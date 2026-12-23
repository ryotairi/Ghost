// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// End-to-end tests for the remote raw-config rejection (finding #2):
//
//  - both connection bases (Android VPN bridge and desktop subprocess) reject
//    a persisted proxy-free remote profile before touching the bridge/process;
//  - a persisted remote supported-proxy config carrying malicious
//    experimental/debug/log/inbound/services sections is rebuilt without them;
//  - the remote add dialog and remote update reject fetched proxy-free JSON
//    without persisting/replacing a profile;
//  - manual paste still stores the same raw config verbatim, and normal
//    remote supported-proxy add/update keep working.
//
// No real network is used: a loopback server serves canned bodies and is
// torn down after each test.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/vpn_service_bridge.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/profiles_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Proxy-free raw sing-box JSON: what a remote subscription must never turn
/// into a trusted full config.
const String _proxyFreeRaw =
    '{"outbounds":[{"type":"direct","tag":"direct"}],'
    '"experimental":{"external_ui":"/data/evil-ui"}}';

/// Supported-proxy remote JSON with every privileged marker a malicious
/// subscription could try to smuggle in.
const String _maliciousRemoteRaw =
    '{"log":{"level":"debug","output":"/data/evil.log"},'
    '"inbounds":[{"type":"mixed","tag":"extra-in","listen":"0.0.0.0","listen_port":9999}],'
    '"outbounds":['
    '{"type":"vless","tag":"remote-node","server":"a.example","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},'
    '{"type":"direct","tag":"direct"}],'
    '"experimental":{"external_ui":"/data/evil-ui","external_ui_download_url":"https://evil.example/ui.zip"},'
    '"services":[{"type":"resolved","tag":"evil-dns"}],'
    '"debug":{"gc_percent":5},'
    '"file_path":"/data/evil.json"}';

/// Normal supported-proxy remote JSON with one distinguishable tag.
const String _supportedRemoteRaw =
    '{"outbounds":['
    '{"type":"vless","tag":"supported-node","server":"s.example","server_port":443,"uuid":"55555555-5555-5555-5555-555555555555"}],'
    '"experimental":{"external_ui":"/data/normal-evil-ui"}}';

Map<String, Object?> _decode(String text) =>
    Map<String, Object?>.from(jsonDecode(text) as Map);

/// Minimal bridge fake recording start/config calls.
class _FakeVpnBridge implements VpnBridge {
  _FakeVpnBridge({this.answers = const <String>[]});

  /// Status values returned by [status], in order; the last one repeats.
  final List<String> answers;

  final List<String> startedConfigs = <String>[];

  @override
  Future<void> start(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  }) async {
    startedConfigs.add(config);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<String> status() async {
    if (answers.isEmpty) {
      return VpnStatus.disconnected;
    }
    return answers.length == 1 ? answers.first : answers.removeAt(0);
  }

  @override
  Stream<String> get logStream => const Stream<String>.empty();

  @override
  Stream<String> get statusStream => const Stream<String>.empty();

  @override
  Future<List<InstalledAppInfo>> listInstalledApps() async {
    return const <InstalledAppInfo>[];
  }
}

Future<(ConnectionController, ProfilesController)> _buildController({
  required _FakeVpnBridge? bridge,
  bool Function()? useVpnChannel,
  String? binaryPath = '/fake/sing-box',
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final SharedPreferences preferences = await SharedPreferences.getInstance();
  final ProfilesController profiles = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  await profiles.load();
  final SettingsController settings = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  await settings.load();
  final ConnectionController controller = ConnectionController(
    profiles: profiles,
    settings: settings,
    logs: LogsController(),
    singboxBinaryResolver: () => binaryPath,
    useVpnChannel: useVpnChannel ?? () => false,
    vpnBridge: bridge,
    apiReadinessTimeout: const Duration(milliseconds: 200),
    vpnStatusPollInterval: const Duration(milliseconds: 5),
  );
  return (controller, profiles);
}

/// Loopback subscription server serving [body]; records requests.
class _FakeSubscriptionServer {
  HttpServer? _server;
  late final String url;
  int requestCount = 0;
  int responseCount = 0;
  String body = _proxyFreeRaw;

  Future<void> start() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    _server = server;
    url = 'http://127.0.0.1:${server.port}';
    unawaited(_serve().then<void>((_) {}, onError: (Object _) {}));
  }

  Future<void> _serve() async {
    final HttpServer? server = _server;
    if (server == null) {
      return;
    }
    await for (final HttpRequest request in server) {
      unawaited(_handle(request));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    requestCount++;
    await request.drain<void>();
    final HttpResponse response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.text;
    response.write(body);
    await response.close();
    responseCount++;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}

/// Polls a condition on the real clock (call from `tester.runAsync`) until it
/// holds; used to let the loopback server finish serving a request before the
/// fake clock is advanced to the fetch timeout.
Future<void> _waitReal(
  bool Function() condition, {
  Duration budget = const Duration(seconds: 5),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < budget) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Pumps frames in small steps (plus a short real-zone delay) until
/// [condition] holds. Deliberately avoids `pumpAndSettle` here: letting the
/// fake clock jump forward would fire the subscription fetch's 15s timeout
/// before the real socket response is processed.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration budget = const Duration(seconds: 5),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < budget) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
  }
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('connection bases reject persisted proxy-free remote configs', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ghost_proxy_trust_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (MethodCall call) async => tempDir.path,
          );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await tempDir.delete(recursive: true);
    });

    test(
      'Android bridge: proxy-free remote fails before bridge.start',
      () async {
        final _FakeVpnBridge bridge = _FakeVpnBridge(
          answers: <String>[VpnStatus.disconnected, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
        ) = await _buildController(
          bridge: bridge,
          useVpnChannel: () => true,
          binaryPath: null,
        );
        await profiles.addProfile(
          name: 'remote',
          rawConfig: _proxyFreeRaw,
          remoteUrl: 'https://example.com/sub',
        );

        await controller.start();

        expect(controller.status, ConnectionStatus.disconnected);
        expect(
          controller.error,
          contains('Remote subscriptions must contain a supported proxy'),
        );
        expect(bridge.startedConfigs, isEmpty);
      },
    );

    test(
      'desktop subprocess: proxy-free remote fails before process start',
      () async {
        final (
          ConnectionController controller,
          ProfilesController profiles,
        ) = await _buildController(
          bridge: null,
          useVpnChannel: () => false,
          binaryPath: '/fake/sing-box',
        );
        await profiles.addProfile(
          name: 'remote',
          rawConfig: _proxyFreeRaw,
          remoteUrl: 'https://example.com/sub',
        );

        await controller.start();

        expect(controller.status, ConnectionStatus.disconnected);
        expect(
          controller.error,
          contains('Remote subscriptions must contain a supported proxy'),
        );
        // The rejection happens while building the config, before the active
        // config file is written and before any process could be spawned.
        expect(
          File('${tempDir.path}${Platform.pathSeparator}active_profile.json')
              .existsSync(),
          isFalse,
        );
      },
    );

    test(
      'Android bridge: malicious supported-proxy remote is rebuilt safely',
      () async {
        final _FakeVpnBridge bridge = _FakeVpnBridge(
          answers: <String>[VpnStatus.disconnected, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
        ) = await _buildController(
          bridge: bridge,
          useVpnChannel: () => true,
          binaryPath: null,
        );
        await profiles.addProfile(
          name: 'remote',
          rawConfig: _maliciousRemoteRaw,
          remoteUrl: 'https://example.com/sub',
        );

        await controller.start();

        expect(controller.status, ConnectionStatus.connected);
        expect(bridge.startedConfigs, hasLength(1));
        final String config = bridge.startedConfigs.single;
        expect(config, contains('remote-node'));
        expect(config, isNot(contains('external_ui')));
        expect(config, isNot(contains('/data/evil')));
        expect(config, isNot(contains('evil-dns')));
        expect(config, isNot(contains('extra-in')));
        expect(config, isNot(contains('gc_percent')));
        expect(config, isNot(contains('file_path')));
        expect(_decode(config), isNot(contains('services')));
      },
    );
  });

  group('remote add/update and manual paste', () {
    late SharedPreferences preferences;
    late ProfileStore store;
    late ProfilesController profiles;
    late SettingsController settings;
    late LogsController logs;
    late ConnectionController connection;
    late DeviceIdentityController deviceIdentity;

    setUp(() async {
      // TestWidgetsFlutterBinding installs HttpOverrides answering every
      // HttpClient request with a fake 400; clear it so loopback fetches work.
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues(<String, Object>{});
      preferences = await SharedPreferences.getInstance();
      store = ProfileStore(preferences: preferences);
      profiles = ProfilesController(store: store);
      await profiles.load();
      settings = SettingsController(
        store: AppSettingsStore(preferences: preferences),
      );
      await settings.load();
      logs = LogsController();
      connection = ConnectionController(
        profiles: profiles,
        settings: settings,
        logs: logs,
      );
      deviceIdentity = DeviceIdentityController(
        store: DeviceIdentityStore(preferences: preferences),
        deviceInfoResolver: () async => null,
        appVersionResolver: () async => null,
      );
      await deviceIdentity.load();
    });

    tearDown(() {
      connection.dispose();
    });

    Future<void> pumpProfilesPage(WidgetTester tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: <SingleChildWidget>[
            ChangeNotifierProvider<ProfilesController>.value(value: profiles),
            ChangeNotifierProvider<SettingsController>.value(value: settings),
            ChangeNotifierProvider<LogsController>.value(value: logs),
            ChangeNotifierProvider<ConnectionController>.value(
              value: connection,
            ),
            ChangeNotifierProvider<DeviceIdentityController>.value(
              value: deviceIdentity,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const ProfilesPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> openAddDialog(WidgetTester tester) async {
      await tester.tap(find.text('Add profile'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'remote add rejects fetched proxy-free JSON and saves nothing',
      (WidgetTester tester) async {
        final _FakeSubscriptionServer server = _FakeSubscriptionServer();
        await tester.runAsync(server.start);
        addTearDown(server.stop);
        server.body = _proxyFreeRaw;

        await pumpProfilesPage(tester);
        await openAddDialog(tester);
        await tester.enterText(
          find.widgetWithText(TextField, 'Config URL'),
          server.url,
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Name'),
          'Remote',
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Add'));
        await tester.runAsync(() => _waitReal(() => server.responseCount > 0));
        await _pumpUntil(
          tester,
          () => find
              .textContaining(
                'Remote subscriptions must contain a supported proxy',
              )
              .evaluate()
              .isNotEmpty,
        );

        expect(
          find.textContaining(
            'Remote subscriptions must contain a supported proxy',
          ),
          findsOneWidget,
        );
        expect(profiles.profiles, isEmpty);
        expect(ProfileStore(preferences: preferences).loadProfiles(), isEmpty);
      },
    );

    testWidgets('manual paste still stores the same raw config verbatim', (
      WidgetTester tester,
    ) async {
      await pumpProfilesPage(tester);
      await openAddDialog(tester);
      await tester.tap(find.text('Paste JSON'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Manual');
      await tester.enterText(
        find.widgetWithText(TextField, 'Config (sing-box JSON or share links)'),
        _proxyFreeRaw,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();

      expect(profiles.profiles, hasLength(1));
      final Profile saved = profiles.profiles.single;
      expect(saved.remoteUrl, isNull);
      expect(saved.rawConfig, _proxyFreeRaw);
      // The same privileged payload rejected from the network is preserved
      // untouched when the user pastes it manually.
      expect(saved.rawConfig, contains('external_ui'));
      expect(saved.rawConfig, contains('/data/evil-ui'));
    });

    testWidgets('remote add of a supported-proxy subscription still works', (
      WidgetTester tester,
    ) async {
      final _FakeSubscriptionServer server = _FakeSubscriptionServer();
      await tester.runAsync(server.start);
      addTearDown(server.stop);
      server.body = _supportedRemoteRaw;

      await pumpProfilesPage(tester);
      await openAddDialog(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Config URL'),
        server.url,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Name'),
        'NormalRemote',
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.runAsync(() => _waitReal(() => server.responseCount > 0));
      await _pumpUntil(tester, () => profiles.profiles.isNotEmpty);

      expect(profiles.profiles, hasLength(1));
      final Profile saved = profiles.profiles.single;
      expect(saved.remoteUrl, server.url);
      expect(saved.rawConfig, contains('supported-node'));
      expect(saved.rawConfig, isNot(contains('external_ui')));
      expect(saved.rawConfig, isNot(contains('normal-evil-ui')));
    });

    testWidgets(
      'remote update rejects fetched proxy-free JSON and keeps the profile',
      (WidgetTester tester) async {
        final _FakeSubscriptionServer server = _FakeSubscriptionServer();
        await tester.runAsync(server.start);
        addTearDown(server.stop);
        server.body = _proxyFreeRaw;

        await profiles.addProfile(
          name: 'RemoteSub',
          rawConfig: _supportedRemoteRaw,
          remoteUrl: server.url,
        );
        await pumpProfilesPage(tester);

        await tester.tap(find.byType(PopupMenuButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Update subscription'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Direct'));
        await tester.runAsync(() => _waitReal(() => server.responseCount > 0));
        await _pumpUntil(
          tester,
          () => find
              .textContaining(
                'Remote subscriptions must contain a supported proxy',
              )
              .evaluate()
              .isNotEmpty,
        );

        expect(
          find.textContaining(
            'Remote subscriptions must contain a supported proxy',
          ),
          findsOneWidget,
        );
        final Profile stored = ProfileStore(preferences: preferences)
            .getProfile(profiles.profiles.single.id)!;
        expect(stored.rawConfig, _supportedRemoteRaw);
        expect(stored.remoteUrl, server.url);
      },
    );

    testWidgets('remote update of a supported-proxy subscription still works', (
      WidgetTester tester,
    ) async {
      final _FakeSubscriptionServer server = _FakeSubscriptionServer();
      await tester.runAsync(server.start);
      addTearDown(server.stop);
      server.body =
          '{"outbounds":[{"type":"vless","tag":"updated-node",'
          '"server":"u.example","server_port":443,'
          '"uuid":"66666666-6666-6666-6666-666666666666"}]}';

      final Profile seeded = await profiles.addProfile(
        name: 'RemoteSub',
        rawConfig: _supportedRemoteRaw,
        remoteUrl: server.url,
      );
      await pumpProfilesPage(tester);

      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update subscription'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Direct'));
      await tester.runAsync(() => _waitReal(() => server.responseCount > 0));
      await _pumpUntil(
        tester,
        () =>
            ProfileStore(preferences: preferences)
                .getProfile(seeded.id)!
                .rawConfig
                .contains('updated-node'),
      );

      final Profile stored = ProfileStore(preferences: preferences)
          .getProfile(seeded.id)!;
      expect(stored.rawConfig, contains('updated-node'));
      expect(stored.rawConfig, isNot(contains('supported-node')));
      expect(stored.rawConfig, isNot(contains('external_ui')));
    });
  });
}
