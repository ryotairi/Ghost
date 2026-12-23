// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the Android VPN-channel branch of [ConnectionController].
//
// The controller branches on an injectable `useVpnChannel` predicate (the
// real one returns `Platform.isAndroid`). These tests force the VPN branch
// with a fake [VpnBridge] so no platform channel or binary is touched, and
// keep the desktop branch untouched with a stub binary resolver.
//
// SharedPreferences use `setMockInitialValues` so no platform channel is
// hit during store setup.
//
// The FakeClashApiServer also records `PUT /proxies/:selector` selection
// calls (optionally answering a failure status) so the startup
// selected-server reconciliation - the controller reapplying
// Profile.selectedServer through the Clash API because sing-box's
// cache_file selection beats the config's `default` - is covered
// end-to-end on the Android attach path.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/connection_mode.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/vpn_service_bridge.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal sing-box config fixture: no experimental section, no inbounds,
/// no route section.
const String _rawConfig = '{"outbounds":[{"type":"direct"}]}';

/// Two distinguishable minimal configs for the active-profile-change tests:
/// each carries a unique explicit outbound tag so an assertion can tell
/// WHICH profile a merged bridge config was built from.
const String _firstRawConfig =
    '{"outbounds":[{"type":"direct","tag":"alpha-out"}]}';
const String _secondRawConfig =
    '{"outbounds":[{"type":"direct","tag":"beta-out"}]}';

/// A generated-profile-shaped config for the selected-server integration
/// test: the `proxy` selector lists two concrete members in order, then the
/// servers themselves, and `route.final` points back at the selector.
const String _selectorRawConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["alpha-node","beta-node"]},'
    '{"type":"vless","tag":"alpha-node","server":"a.example","port":443,"uuid":"u-alpha"},'
    '{"type":"trojan","tag":"beta-node","server":"b.example","port":8443,"password":"p-beta"}],'
    '"route":{"final":"proxy"}}';

/// Decodes a config string so tests can assert on its structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

/// Finds the first outbound entry tagged [tag] inside [json0] (decoded
/// per-entry, so nested structure assertions stay type-safe).
Map<String, Object?> _outbound(String json0, String tag) {
  return Map<String, Object?>.from(
    (_decode(json0)['outbounds']! as List)
        .map((Object? entry) => Map<String, Object?>.from(entry! as Map))
        .firstWhere((Map<String, Object?> entry) => entry['tag'] == tag),
  );
}

/// Records every bridge call; scripted answers drive the polling loop.
class FakeVpnBridge implements VpnBridge {
  FakeVpnBridge({
    this.answers = const <String>[],
    this.startError,
    this.logSink,
    this.statusSink,
  });

  /// Status values returned by [status], in order; the last value repeats.
  final List<String> answers;

  /// When set, [start] throws this instead of returning.
  Object? startError;

  /// Optional stream tests can push fake native log lines through when set;
  /// otherwise [logStream] is empty (the off-Android shape).
  final StreamController<String>? logSink;

  /// Optional stream tests can push fake native status values through when
  /// set (they land in the controller's status subscription exactly like
  /// the platform EventChannel would); otherwise [statusStream] is empty.
  final StreamController<String>? statusSink;

  final List<String> startedConfigs = <String>[];

  /// The `debugLog` value of every [start] call, in order.
  final List<bool> startedDebugFlags = <bool>[];

  /// The `useTun` value of every [start] call, in order.
  final List<bool> startedUseTun = <bool>[];
  int stopCalls = 0;
  int statusCalls = 0;

  @override
  Future<void> start(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  }) async {
    if (startError != null) {
      throw startError!;
    }
    startedConfigs.add(config);
    startedDebugFlags.add(debugLog);
    startedUseTun.add(useTun);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<String> status() async {
    statusCalls++;
    if (answers.isEmpty) {
      return VpnStatus.disconnected;
    }
    return answers.length == 1 ? answers.first : answers.removeAt(0);
  }

  @override
  Stream<String> get logStream =>
      logSink?.stream ?? const Stream<String>.empty();

  @override
  Stream<String> get statusStream =>
      statusSink?.stream ?? const Stream<String>.empty();

  @override
  Future<List<InstalledAppInfo>> listInstalledApps() async {
    // The fake drives no package listing; the empty off-Android shape.
    return const <InstalledAppInfo>[];
  }
}

/// Builds a controller stack wired to [bridge]; predicate is injectable.
/// Returns the logs controller too so libbox log pipe tests can inspect it.
/// [seedSettingsJson] is stored as the app settings blob before load, so
/// tests can exercise non-default AppSettings (e.g. a custom tun stack).
Future<(ConnectionController, ProfilesController, LogsController)>
buildController({
  required FakeVpnBridge? bridge,
  bool Function()? useVpnChannel,
  String? binaryPath = '/fake/sing-box',
  String? seedSettingsJson,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    AppSettingsStore.storageKey: ?seedSettingsJson,
  });
  final SharedPreferences preferences = await SharedPreferences.getInstance();
  final ProfilesController profiles = ProfilesController(
    store: ProfileStore(preferences: preferences),
  );
  await profiles.load();
  final SettingsController settings = SettingsController(
    store: AppSettingsStore(preferences: preferences),
  );
  await settings.load();
  final LogsController logs = LogsController();
  final ConnectionController controller = ConnectionController(
    profiles: profiles,
    settings: settings,
    logs: logs,
    singboxBinaryResolver: () => binaryPath,
    useVpnChannel: useVpnChannel ?? () => false,
    vpnBridge: bridge,
    apiReadinessTimeout: const Duration(milliseconds: 200),
    vpnStatusPollInterval: const Duration(milliseconds: 5),
  );
  return (controller, profiles, logs);
}

Future<Profile> addActiveProfile(ProfilesController profiles) {
  return profiles.addProfile(name: 'test', rawConfig: _rawConfig);
}

/// Minimal in-process Clash API stand-in: answers GET /version and
/// GET /connections like libbox's `experimental.clash_api` surface and
/// upgrades WS /traffic to a WebSocket push. Bound to an ephemeral loopback
/// port so tests are deterministic and never race a real 9090 listener;
/// [buildController]'s seedSettingsJson then points AppSettings.clashApiUrl
/// at this URL, which is exactly the URL the controller's attach path polls.
class FakeClashApiServer {
  HttpServer? _server;

  /// Base URL the fake answers on; set by [start].
  late final String url;

  /// Every `PUT /proxies/:selector {'name': <member>}` selection sent by
  /// the controller's Clash API client, in order, as (selector tag,
  /// requested member name) pairs. A member that fails to decode stays an
  /// empty string.
  final List<(String, String)> selections = <(String, String)>[];

  /// When set, selection PUTs answer with this HTTP status instead of the
  /// successful 204 (drives failed-reconciliation tests).
  int? selectionFailureStatus;

  Future<void> start() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    _server = server;
    url = 'http://127.0.0.1:${server.port}';
    unawaited(
      _serve().then<void>(
        (_) {},
        // Force-close during teardown can end/abort the accept loop.
        onError: (Object _) {},
      ),
    );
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
    final HttpResponse response = request.response;
    final List<String> segments = request.uri.pathSegments;
    if (request.uri.path == '/version') {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(<String, Object?>{'version': 'test'}));
      await response.close();
    } else if (request.method == 'PUT' &&
        segments.length == 2 &&
        segments.first == 'proxies') {
      // Mirror libbox's selector SelectOutbound: decode the {'name': ...}
      // body and record (selector tag, member) for assertions.
      final String selector = Uri.decodeComponent(segments[1]);
      String memberName = '';
      try {
        final String body = await utf8.decoder.bind(request).join();
        final Object? decoded = jsonDecode(body);
        if (decoded is Map && decoded['name'] is String) {
          memberName = decoded['name']! as String;
        }
      } on FormatException {
        // Unparseable body: recorded with an empty member name.
      }
      selections.add((selector, memberName));
      final int? failure = selectionFailureStatus;
      if (failure != null) {
        response.statusCode = failure;
      }
      await response.close();
    } else if (request.uri.path == '/connections') {
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode(<String, Object?>{
          'uploadTotal': 0,
          'downloadTotal': 0,
          'connections': <Object?>[],
        }),
      );
      await response.close();
    } else if (request.uri.path == '/traffic') {
      // Mirror libbox: upgrade to WebSocket and push one traffic frame; the
      // socket stays open until the client tears its subscription down.
      final WebSocket socket = await WebSocketTransformer.upgrade(request);
      socket.add(jsonEncode(<String, Object?>{'up': 12, 'down': 34}));
      socket.listen(
        (Object? _) {},
        onDone: socket.close,
        onError: (Object _) {},
      );
      unawaited(_closeTrafficSocketAfter(socket));
    } else {
      response.statusCode = HttpStatus.notFound;
      await response.close();
    }
  }

  /// Closes [socket] shortly after the initial frame. Necessary because a
  /// stream built on an async* `await for` (see ClashApiClient._streamJson)
  /// only unwinds a pending subscription.cancel once its source delivers a
  /// next event/done/error: `_teardown`'s `await _trafficSub?.cancel()`
  /// would otherwise never resolve against a silent socket, and stop() would
  /// hang. libbox's real /traffic pushes a frame every second, so this is a
  /// test-only concern; the fake pushes one frame up front and closes right
  /// after, which lets any in-flight cancel resolve promptly.
  Future<void> _closeTrafficSocketAfter(
    WebSocket socket, {
    Duration delay = const Duration(milliseconds: 400),
  }) async {
    await Future<void>.delayed(delay);
    try {
      await socket.close();
    } on WebSocketException {
      // Already closed by the client or the test teardown.
    } catch (_) {
      // Socket torn down with the test server: nothing to close.
    }
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }
}

/// Pumps the real event loop until [condition] holds or [budget] expires.
/// The harness runs plain `test`s (no FakeAsync), so real short waits keep
/// fire-and-forget attach work observable without arbitrary sleeps.
Future<void> _until(
  bool Function() condition, {
  Duration budget = const Duration(seconds: 5),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < budget) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  await pumpEventQueue();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('useVpnChannel branch', () {
    test('defaultUseVpnChannel returns false off Android', () {
      // The test host is not Android; the default must pick the desktop
      // path (the real predicate returns true on Android).
      expect(defaultUseVpnChannel(), isFalse);
    });

    test('android branch skips binary resolution entirely', () async {
      // The first answer feeds the construction-time status query (the
      // fresh controller must NOT adopt here); start's poll then sees
      // 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
        // Null binary would kill the desktop path; the VPN branch must
        // never consult it.
        binaryPath: null,
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.connected);
      expect(bridge.startedConfigs, hasLength(1));
      expect(controller.error, isNull);
      await controller.stop();
    });

    test('connects after the bridge reports connected', () async {
      final FakeVpnBridge bridge = FakeVpnBridge(
        // First query is the construction-time reconciliation ('connecting'
        // is not adoptable); then two readiness polls: still connecting,
        // then connected - the poll loop must really iterate.
        answers: <String>[
          VpnStatus.connecting,
          VpnStatus.connecting,
          VpnStatus.connected,
        ],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.connected);
      expect(controller.uptime, isNotNull);
      expect(bridge.statusCalls, 3);
      expect(controller.error, isNull);
      await controller.stop();
    });

    test(
      'passes the merged, normalized, tun-injected config to the bridge',
      () async {
        // One 'connecting' for the construction-time status query (no
        // adoption); start's poll then sees 'connected'.
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();

        expect(controller.status, ConnectionStatus.connected);
        final String config = bridge.startedConfigs.single;
        expect(config, contains('clash_api'));
        expect(config, contains('"mixed-in"'));
        expect(config, contains('"http-in"'));
        // Default inbounds (mixed 2080 + http 2081) were inserted.
        expect(config, contains('2080'));
        expect(config, contains('2081'));
        // The Android start path guarantees a tun inbound so libbox actually
        // opens the VPN interface (openTun is only called for tun inbounds).
        expect(config, contains('"tun-in"'));
        // The default injected tun stack is gvisor (from AppSettings.tunStack):
        // the userspace stack is the only one that reliably registers TCP
        // streams from the tun on the device.
        final List<Object?> inbounds = _decode(config)['inbounds']! as List;
        final Map<String, Object?> inbound = Map<String, Object?>.from(
          inbounds.first! as Map,
        );
        expect(inbound['type'], 'tun');
        expect(inbound['stack'], 'gvisor');
        // It also guarantees route.auto_detect_interface: sing-box wires the
        // platform socket-protect callback (ProtectFunc) only when the flag
        // is enabled, so without it outbound dials loop back into the tun.
        final Map<String, Object?> route =
            _decode(config)['route']! as Map<String, Object?>;
        expect(route['auto_detect_interface'], isTrue);
        await controller.stop();
      },
    );

    test(
      'applies the profile selected server to the started bridge config',
      () async {
        // One 'connecting' feeds the construction-time status query (no
        // adoption); start's poll then sees 'connected'.
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        // The profile carries a generated-shape config whose `proxy`
        // selector lists alpha-node first; the selection names the SECOND
        // member.
        final Profile profile = await profiles.addProfile(
          name: 'selector',
          rawConfig: _selectorRawConfig,
          selectedServer: 'beta-node',
        );
        expect(profiles.activeProfileId, profile.id);

        await controller.start();

        expect(controller.status, ConnectionStatus.connected);
        expect(controller.error, isNull);
        final String config = bridge.startedConfigs.single;
        final Map<String, Object?> proxy = _outbound(config, 'proxy');
        expect(proxy['type'], 'selector');
        // The selected member is emitted as the selector default the
        // engine starts with...
        expect(proxy['default'], 'beta-node');
        // ...and the member list itself is preserved, including the chosen
        // second member's position.
        expect(proxy['outbounds'], <Object?>['alpha-node', 'beta-node']);
        await controller.stop();
      },
    );

    test('carries the configured tun stack into the bridge config', () async {
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      // Seed the settings blob with a user-selected system stack; the
      // Android start path must pass AppSettings.tunStack through to the
      // injected tun inbound.
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
        seedSettingsJson: jsonEncode(<String, Object?>{'tunStack': 'system'}),
      );
      expect(controller.settings.tunStack, 'system');
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.connected);
      final String config = bridge.startedConfigs.single;
      final List<Object?> inbounds = _decode(config)['inbounds']! as List;
      final Map<String, Object?> inbound = Map<String, Object?>.from(
        inbounds.first! as Map,
      );
      expect(inbound['type'], 'tun');
      expect(inbound['stack'], 'system');
      await controller.stop();
    });

    test(
      'proxy mode sends a tun-less config and skips the VPN tunnel',
      () async {
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
          seedSettingsJson: jsonEncode(<String, Object?>{
            'connectionMode': 'proxy',
          }),
        );
        expect(controller.settings.connectionMode, 'proxy');
        expect(controller.connectionMode, ConnectionMode.proxy);
        expect(controller.usesTun, isFalse);
        await addActiveProfile(profiles);

        await controller.start();

        expect(controller.status, ConnectionStatus.connected);
        // The bridge is told proxy mode, so the native side skips the VPN
        // consent dialog and never establishes a tun.
        expect(bridge.startedUseTun.single, isFalse);
        final String config = bridge.startedConfigs.single;
        expect(config, contains('"mixed-in"'));
        final List<Object?> inbounds = _decode(config)['inbounds']! as List;
        expect(
          inbounds.any(
            (Object? entry) => entry is Map && entry['type'] == 'tun',
          ),
          isFalse,
        );
        // No tun means the socket-protect route flag is not forced.
        final Map<String, Object?> route = Map<String, Object?>.from(
          _decode(config)['route']! as Map,
        );
        expect(route.containsKey('auto_detect_interface'), isFalse);
        // The sniffer still applies in proxy mode.
        expect((route['rules']! as List).first, <String, Object?>{
          'action': 'sniff',
        });
        await controller.stop();
      },
    );

    test('TUN mode (default) asks the bridge for the VPN tunnel', () async {
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      expect(controller.settings.connectionMode, 'tun');
      expect(controller.connectionMode, ConnectionMode.tun);
      expect(controller.usesTun, isTrue);
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.connected);
      expect(bridge.startedUseTun.single, isTrue);
      expect(bridge.startedConfigs.single, contains('"tun-in"'));
      await controller.stop();
    });

    test(
      'surfaces a PlatformException message and goes disconnected',
      () async {
        final FakeVpnBridge bridge = FakeVpnBridge(
          startError: PlatformException(
            code: 'vpn_denied',
            message: 'VPN permission was not granted',
          ),
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();

        expect(controller.status, ConnectionStatus.disconnected);
        expect(controller.error, 'VPN permission was not granted');
        expect(bridge.startedConfigs, isEmpty);
        // Ownership is claimed before the native start resolves, so the
        // failed attempt defensively stops the bridge as well; the native
        // side answers "not_running" and the tunnel stays down.
        expect(bridge.stopCalls, 1);
      },
    );

    test('timeout while never connected surfaces an error', () async {
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, contains('did not report connected'));
      await controller.stop();
    });

    test('native drop before ready surfaces an error', () async {
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.disconnected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, contains('dropped before it became ready'));
      await controller.stop();
    });

    test('stop calls the bridge stop and resets state', () async {
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();
      expect(controller.status, ConnectionStatus.connected);

      await controller.stop();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, isNull);
      expect(controller.uptime, isNull);
      expect(bridge.stopCalls, 1);
      expect(controller.client, isNull);
    });

    test('attaches the clash api client once the api answers', () async {
      // TestWidgetsFlutterBinding installs HttpOverrides answering every
      // HttpClient request with a fake 400, which would starve the
      // controller's real ClashApiClient before it ever reaches the
      // in-process fake server. Clear the override for this test. The SDK's
      // HttpOverrides.global is setter-only (no getter to save/restore);
      // leaving it null is harmless for this suite: every other HttpClient
      // use here is a best-effort connect poll to 127.0.0.1:9090 that
      // cannot succeed either way.
      HttpOverrides.global = null;
      final FakeClashApiServer clashApi = FakeClashApiServer();
      await clashApi.start();
      addTearDown(clashApi.close);
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController logs,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
        seedSettingsJson: jsonEncode(<String, Object?>{
          'clashApiUrl': clashApi.url,
        }),
      );
      await addActiveProfile(profiles);

      await controller.start();

      // The connected transition deliberately does not wait on the Clash
      // API: give the fire-and-forget attach its own moment to poll.
      expect(controller.status, ConnectionStatus.connected);
      await _until(() => controller.client != null);

      expect(controller.client, isNotNull);
      expect(controller.status, ConnectionStatus.connected);
      expect(
        logs.entries.where(
          (LogEntry entry) =>
              entry.type == 'info' &&
              entry.payload.startsWith('clash api ready at'),
        ),
        isNotEmpty,
      );

      await controller.stop();

      expect(controller.client, isNull);
      expect(controller.status, ConnectionStatus.disconnected);
    });

    test('desktop path never touches the bridge', () async {
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => false,
        // Missing binary fails the desktop path before any process work.
        binaryPath: null,
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, contains('sing-box binary not found'));
      expect(bridge.startedConfigs, isEmpty);
      expect(bridge.statusCalls, 0);
    });
  });

  group('VpnServiceBridge platform guards', () {
    test('startVpn throws UnsupportedError off Android', () {
      // The flutter test host is linux/windows/macos, never android.
      expect(
        () => const VpnServiceBridge().startVpn('{}'),
        throwsUnsupportedError,
      );
    });

    test('stopVpn throws UnsupportedError off Android', () {
      expect(() => const VpnServiceBridge().stopVpn(), throwsUnsupportedError);
    });

    test('getVpnStatus throws UnsupportedError off Android', () {
      expect(
        () => const VpnServiceBridge().getVpnStatus(),
        throwsUnsupportedError,
      );
    });
  });

  group('VPN status timeouts stay off the shared budget', () {
    test(
      'readiness poll uses the injected interval, not the 2s default',
      () async {
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        final Stopwatch watch = Stopwatch()..start();
        await controller.start();
        watch.stop();

        expect(controller.status, ConnectionStatus.disconnected);
        // A 2s interval would need several seconds for the 200ms budget;
        // the injected 5ms interval keeps this test well under 1s.
        expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
        // Status polled more than once proves the loop really iterates.
        expect(bridge.statusCalls, greaterThan(1));
      },
    );
  });

  group('native tunnel status push', () {
    test(
      'a native disconnected push while connected tears the state down',
      () async {
        // The tunnel dies on the platform side (revoke, system kill, libbox
        // serviceStop) with no local process exit: the status push must run
        // the same teardown a desktop process exit does.
        final StreamController<String> statusSink = StreamController<String>(
          sync: true,
        );
        addTearDown(statusSink.close);
        // One 'connecting' feeds the construction-time status query (no
        // adoption); #2 is the answer of start's poll seeing 'connected';
        // #3 is the drop-confirmation query the handler now runs against
        // the platform status mirror before tearing the state down.
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[
            VpnStatus.connecting,
            VpnStatus.connected,
            VpnStatus.disconnected,
          ],
          statusSink: statusSink,
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();
        expect(controller.status, ConnectionStatus.connected);

        // Mirror the native death: the platform flips to 'disconnected'
        // while the controller still believes the tunnel is up.
        statusSink.add(VpnStatus.disconnected);
        await _until(() => controller.status == ConnectionStatus.disconnected);

        expect(controller.status, ConnectionStatus.disconnected);
        expect(controller.error, 'VPN tunnel stopped on the platform side');
        expect(controller.uptime, isNull);
        // The teardown stopped the bridge exactly like a user stop.
        expect(bridge.stopCalls, 1);
        expect(
          logs.entries.any(
            (LogEntry entry) =>
                entry.type == 'error' &&
                entry.payload == 'VPN tunnel stopped on the platform side',
          ),
          isTrue,
        );
      },
    );

    test('the echo of a user stop leaves the state clean', () async {
      final StreamController<String> statusSink = StreamController<String>(
        sync: true,
      );
      addTearDown(statusSink.close);
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        statusSink: statusSink,
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();
      expect(controller.status, ConnectionStatus.connected);

      // stop() already handled the tunnel (bridge.stop included); the
      // native 'disconnected' event that follows is the echo of OUR stop
      // and must not set any error or re-tear-down.
      await controller.stop();
      expect(bridge.stopCalls, 1);
      statusSink.add(VpnStatus.disconnected);
      await pumpEventQueue();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, isNull);
      expect(bridge.stopCalls, 1);
    });
  });

  group('reconcileVpnStatus adoption', () {
    test(
      'a fresh controller adopts an already-connected native tunnel',
      () async {
        // The Android foreground service outlived the engine: the fresh
        // controller starts from disconnected over a native tunnel that
        // reports 'connected' (sticky answer) and must adopt it instead of
        // running start().
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );

        // The reconciliation kicked off in the constructor: give its status
        // query a moment to resolve, then the controller must sit
        // connected - WITHOUT any bridge start.
        await _until(() => controller.status == ConnectionStatus.connected);

        expect(controller.status, ConnectionStatus.connected);
        expect(controller.uptime, isNotNull);
        expect(controller.error, isNull);
        expect(bridge.startedConfigs, isEmpty);
        expect(
          logs.entries.any(
            (LogEntry entry) =>
                entry.type == 'info' &&
                entry.payload == 'adopted an already-running VPN tunnel',
          ),
          isTrue,
        );

        // The adopted tunnel is the controller's to stop: stop() must reach
        // the bridge exactly like after a regular connect.
        await controller.stop();
        expect(bridge.stopCalls, 1);
        expect(controller.status, ConnectionStatus.disconnected);
      },
    );
  });

  group('active profile change auto-restart', () {
    test(
      'a profile switch while connected restarts on the new profile',
      () async {
        // One 'connecting' feeds the construction-time status query (no
        // adoption); both start() polls then see 'connected' (the last
        // answer repeats).
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await profiles.addProfile(name: 'first', rawConfig: _firstRawConfig);
        // The default id factory derives ids from microsecond timestamps;
        // keep the two adds apart so the ids cannot collide.
        await Future<void>.delayed(const Duration(milliseconds: 2));
        final Profile second = await profiles.addProfile(
          name: 'second',
          rawConfig: _secondRawConfig,
        );
        // The first profile became the active one at add time.
        expect(profiles.activeProfileId, isNot(second.id));

        await controller.start();
        expect(controller.status, ConnectionStatus.connected);
        expect(bridge.startedConfigs, hasLength(1));
        expect(bridge.startedConfigs.single, contains('alpha-out'));
        expect(bridge.startedConfigs.single, isNot(contains('beta-out')));

        // Switch the ACTIVE profile: the tunnel must restart so the engine
        // serves the NEW profile's config instead of the old one.
        await profiles.setActiveProfile(second.id);

        await _until(
          () =>
              bridge.startedConfigs.length == 2 &&
              controller.status == ConnectionStatus.connected,
        );

        expect(controller.status, ConnectionStatus.connected);
        expect(controller.error, isNull);
        expect(bridge.startedConfigs.last, contains('beta-out'));
        expect(bridge.startedConfigs.last, isNot(contains('alpha-out')));
        // One bridge stop came from the restart's teardown; the final
        // controller.stop() below adds the second.
        expect(bridge.stopCalls, 1);
        expect(
          logs.entries.any(
            (LogEntry entry) =>
                entry.type == 'info' &&
                entry.payload ==
                    'active profile changed; restarting the tunnel',
          ),
          isTrue,
        );

        await controller.stop();
        expect(bridge.stopCalls, 2);
      },
    );

    test('the stop echo trailing a profile-switch restart does not tear the '
        'new tunnel down', () async {
      // The native stop handler posts its `stopping`/`disconnected` pair
      // asynchronously, so the echo of the restart's stop() can arrive
      // AFTER the fresh start() already reached 'connected': confirming
      // against the platform mirror must keep the new tunnel alive.
      final StreamController<String> statusSink = StreamController<String>(
        sync: true,
      );
      addTearDown(statusSink.close);
      // One 'connecting' feeds the construction-time status query (no
      // adoption); both start() polls then see 'connected' (the last
      // answer repeats), so the mirror always reports a live tunnel.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        statusSink: statusSink,
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController logs,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await profiles.addProfile(name: 'first', rawConfig: _firstRawConfig);
      // The default id factory derives ids from microsecond timestamps;
      // keep the two adds apart so the ids cannot collide.
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final Profile second = await profiles.addProfile(
        name: 'second',
        rawConfig: _secondRawConfig,
      );

      await controller.start();
      expect(controller.status, ConnectionStatus.connected);
      expect(bridge.startedConfigs, hasLength(1));

      // Switch the ACTIVE profile: the controller stops the old tunnel
      // and starts a new one straight away.
      await profiles.setActiveProfile(second.id);
      await _until(
        () =>
            bridge.startedConfigs.length == 2 &&
            controller.status == ConnectionStatus.connected,
      );

      expect(controller.status, ConnectionStatus.connected);
      expect(controller.error, isNull);
      expect(bridge.startedConfigs.last, contains('beta-out'));
      expect(bridge.stopCalls, 1);

      // The delayed stop echo of the restart's teardown lands once the
      // new tunnel is already connected.
      statusSink.add(VpnStatus.disconnected);
      await pumpEventQueue();

      // The stale echo must not tear the fresh tunnel down.
      expect(controller.status, ConnectionStatus.connected);
      expect(controller.error, isNull);
      // Only the restart's teardown stopped the bridge; no drop teardown
      // ran on top of it.
      expect(bridge.stopCalls, 1);
      expect(
        logs.entries.any(
          (LogEntry entry) =>
              entry.payload.contains('VPN tunnel stopped on the platform side'),
        ),
        isFalse,
      );

      await controller.stop();
    });

    test(
      'a profile switch while disconnected never calls the bridge',
      () async {
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);
        // The default id factory derives ids from microsecond timestamps;
        // keep the two adds apart so the ids cannot collide.
        await Future<void>.delayed(const Duration(milliseconds: 2));
        final Profile second = await profiles.addProfile(
          name: 'second',
          rawConfig: _secondRawConfig,
        );

        // The never-started controller must not react to profile switches
        // (nor to the profile add itself): the next manual start() applies
        // the active profile anyway.
        await profiles.setActiveProfile(second.id);
        await pumpEventQueue();

        expect(controller.status, ConnectionStatus.disconnected);
        expect(bridge.startedConfigs, isEmpty);
        expect(bridge.stopCalls, 0);
      },
    );

    test('a rename (same id) while connected does not restart', () async {
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController _,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
      );
      await addActiveProfile(profiles);

      await controller.start();
      expect(controller.status, ConnectionStatus.connected);
      expect(bridge.startedConfigs, hasLength(1));

      // Update the ACTIVE profile in place (new name, SAME id): renames
      // and other same-id updates must be ignored by the auto-restart.
      final Profile renamed = profiles.activeProfile!.copyWith(name: 'renamed');
      await profiles.updateProfile(renamed);
      await pumpEventQueue();

      expect(controller.status, ConnectionStatus.connected);
      expect(controller.error, isNull);
      expect(bridge.startedConfigs, hasLength(1));
      expect(bridge.stopCalls, 0);

      await controller.stop();
    });
  });

  group('selected-server startup reconciliation', () {
    /// Sets up the common shape of every reconciliation integration test:
    /// a real in-process fake Clash API (cleared HttpOverride, see the
    /// attach test above), a fake bridge that goes connecting -> connected,
    /// a controller pointed at the fake API URL, and [selectedServer]
    /// persisted on a generated-shape profile. Returns the controller, the
    /// profiles controller, the logs controller, and the fake API.
    Future<
      (
        ConnectionController,
        ProfilesController,
        LogsController,
        FakeClashApiServer,
      )
    >
    buildReconciliationStack({String? selectedServer}) async {
      HttpOverrides.global = null;
      final FakeClashApiServer clashApi = FakeClashApiServer();
      await clashApi.start();
      addTearDown(clashApi.close);
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController logs,
      ) = await buildController(
        bridge: bridge,
        useVpnChannel: () => true,
        seedSettingsJson: jsonEncode(<String, Object?>{
          'clashApiUrl': clashApi.url,
        }),
      );
      await profiles.addProfile(
        name: 'selector',
        rawConfig: _selectorRawConfig,
        selectedServer: selectedServer ?? '',
      );
      return (controller, profiles, logs, clashApi);
    }

    test(
      'reapplies the pre-start selection with one PUT to the proxy selector',
      () async {
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
          FakeClashApiServer clashApi,
        ) = await buildReconciliationStack(
          selectedServer: 'beta-node',
        );
        expect(profiles.activeProfile!.selectedServer, 'beta-node');

        await controller.start();

        expect(controller.status, ConnectionStatus.connected);
        // The reconcile PUT lands inside the fire-and-forget attach, right
        // before the client is published: wait for the published client,
        // then drain the queues before counting.
        await _until(() => controller.client != null);
        await pumpEventQueue();

        // Exactly ONE selection PUT, targeting the `proxy` selector with
        // the persisted member - even though the merged config's
        // proxy.default is ALREADY beta-node: without the startup
        // reconciliation no PUT would be issued and sing-box's cache_file
        // would keep the previous run's selection.
        expect(clashApi.selections, <(String, String)>[('proxy', 'beta-node')]);
        expect(controller.error, isNull);
        // The reconciliation succeeded: no failure warning was logged.
        expect(
          logs.entries.where(
            (LogEntry entry) =>
                entry.type == 'warn' &&
                entry.payload.contains('could not reapply'),
          ),
          isEmpty,
        );

        await controller.stop();
        expect(controller.client, isNull);
        expect(controller.status, ConnectionStatus.disconnected);
      },
    );

    test('an empty selection issues no PUT', () async {
      final (
        ConnectionController controller,
        ProfilesController _,
        LogsController _,
        FakeClashApiServer clashApi,
      ) = await buildReconciliationStack();

      await controller.start();

      expect(controller.status, ConnectionStatus.connected);
      await _until(() => controller.client != null);
      await pumpEventQueue();

      // No explicit pick: nothing may be selected in the running engine.
      expect(clashApi.selections, isEmpty);
      expect(controller.error, isNull);

      await controller.stop();
    });

    test('a failed reconciliation response (500) is non-fatal', () async {
      final (
        ConnectionController controller,
        ProfilesController profiles,
        LogsController logs,
        FakeClashApiServer clashApi,
      ) = await buildReconciliationStack(
        selectedServer: 'beta-node',
      );
      expect(profiles.activeProfile!.selectedServer, 'beta-node');
      clashApi.selectionFailureStatus = 500;

      await controller.start();

      // The connection survives the failed reconcile entirely.
      expect(controller.status, ConnectionStatus.connected);
      await _until(() => controller.client != null);
      await pumpEventQueue();

      // The reconcile attempt was actually sent through the API...
      expect(clashApi.selections.single, ('proxy', 'beta-node'));
      // ...its failure was logged as a warning, not surfaced as an
      // error, and the controller stayed connected.
      expect(controller.error, isNull);
      expect(
        logs.entries.any(
          (LogEntry entry) =>
              entry.type == 'warn' &&
              entry.payload.contains('could not reapply'),
        ),
        isTrue,
      );

      await controller.stop();
      expect(controller.status, ConnectionStatus.disconnected);
    });
  });

  group('native libbox log pipe', () {
    test(
      'log lines drain into the logs controller as process entries',
      () async {
        final StreamController<String> logSink = StreamController<String>(
          sync: true,
        );
        addTearDown(logSink.close);
        // One 'connecting' feeds the construction-time status query (no
        // adoption); start's poll then sees 'connected'.
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
          logSink: logSink,
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();

        // Lines styled like the native side publishes them: "[level] message".
        logSink.add('[info] inbound/tun[tun-in]: started');
        logSink.add('[error] outbound/direct: dial failed');
        await pumpEventQueue();

        final List<(String, String)> lines = logs.entries
            .map((LogEntry entry) => (entry.type, entry.payload))
            .toList();
        expect(
          lines,
          containsAll(const <(String, String)>[
            ('process', '[info] inbound/tun[tun-in]: started'),
            ('process', '[error] outbound/direct: dial failed'),
          ]),
        );
        await controller.stop();
      },
    );

    test(
      'default info level starts the tunnel without the debug flag',
      () async {
        final FakeVpnBridge bridge = FakeVpnBridge(
          // One 'connecting' feeds the construction-time status query,
          // then start's poll sees 'connected'.
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController _,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();

        expect(bridge.startedDebugFlags.single, isFalse);
        await controller.stop();
      },
    );

    test('debug log level is forwarded to the native start', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final ProfilesController profiles = ProfilesController(
        store: ProfileStore(preferences: preferences),
      );
      await profiles.load();
      final SettingsController settings = SettingsController(
        store: AppSettingsStore(preferences: preferences),
      );
      await settings.load();
      await settings.update(const AppSettings(logLevel: 'debug'));
      final LogsController logs = LogsController();
      // One 'connecting' feeds the construction-time status query (no
      // adoption); start's poll then sees 'connected'.
      final FakeVpnBridge bridge = FakeVpnBridge(
        answers: <String>[VpnStatus.connecting, VpnStatus.connected],
      );
      final ConnectionController controller = ConnectionController(
        profiles: profiles,
        settings: settings,
        logs: logs,
        singboxBinaryResolver: () => '/fake/sing-box',
        useVpnChannel: () => true,
        vpnBridge: bridge,
        apiReadinessTimeout: const Duration(milliseconds: 200),
        vpnStatusPollInterval: const Duration(milliseconds: 5),
      );
      await addActiveProfile(profiles);

      await controller.start();

      expect(bridge.startedDebugFlags.single, isTrue);
      await controller.stop();
    });

    test(
      'log stream errors are reported and do not kill the controller',
      () async {
        final StreamController<String> logSink = StreamController<String>(
          sync: true,
        );
        addTearDown(logSink.close);
        // One 'connecting' feeds the construction-time status query (no
        // adoption); start's poll then sees 'connected'.
        final FakeVpnBridge bridge = FakeVpnBridge(
          answers: <String>[VpnStatus.connecting, VpnStatus.connected],
          logSink: logSink,
        );
        final (
          ConnectionController controller,
          ProfilesController profiles,
          LogsController logs,
        ) = await buildController(
          bridge: bridge,
          useVpnChannel: () => true,
        );
        await addActiveProfile(profiles);

        await controller.start();

        // Mirrors the engine/stream dying mid-run: the controller must not
        // surface this as a tunnel failure.
        logSink.addError(StateError('channel detached'));
        await pumpEventQueue();

        // The error must be reported, but it need not be the LAST entry:
        // the (fire-and-forget) Clash API attach can log afterwards when
        // something actually answers on the default API port.
        expect(
          logs.entries.any(
            (LogEntry entry) =>
                entry.type == 'error' &&
                entry.payload.contains('VPN log stream error'),
          ),
          isTrue,
        );
        expect(controller.status, ConnectionStatus.connected);
        expect(controller.error, isNull);
        await controller.stop();
      },
    );
  });
}
