// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Dart-side in-flight bridge cancellation regression for the Android VPN
// branch.
//
// The native session ids are the real race defense (see TunVpnService);
// this test only proves the Dart contract around them: when stop() runs
// while `vpnBridge.start` is still awaiting the platform, stop must reach
// the bridge immediately and a late completion of the OLD start must not
// flip the controller back to connected or start its timers.
//
// The fake holds start on a Completer so the test controls exactly when
// the native call would return; no platform channel or binary is touched.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/vpn_service_bridge.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal sing-box config fixture (no inbounds; the VPN path injects one).
const String _rawConfig = '{"outbounds":[{"type":"direct"}]}';

/// Bridge whose [start] blocks until the test releases [releaseStart].
/// [stop] still resolves at once, exactly like the platform stop handler
/// cancelling a start that is queued/blocked on the native side.
class _PendingStartVpnBridge implements VpnBridge {
  final Completer<void> startEntered = Completer<void>();
  final Completer<void> releaseStart = Completer<void>();

  int startCalls = 0;
  int stopCalls = 0;

  @override
  Future<void> start(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  }) async {
    startCalls++;
    if (!startEntered.isCompleted) {
      startEntered.complete();
    }
    await releaseStart.future;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<String> status() async => VpnStatus.disconnected;

  @override
  Stream<String> get logStream => const Stream<String>.empty();

  @override
  Stream<String> get statusStream => const Stream<String>.empty();

  @override
  Future<List<InstalledAppInfo>> listInstalledApps() async {
    return const <InstalledAppInfo>[];
  }
}

/// Builds the controller stack wired to [bridge] on the VPN branch.
Future<(ConnectionController, ProfilesController)> _buildController(
  _PendingStartVpnBridge bridge,
) async {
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
    // Null would kill the desktop path; the VPN branch must never consult
    // it, so the test also guards that separation.
    singboxBinaryResolver: () => null,
    useVpnChannel: () => true,
    vpnBridge: bridge,
    apiReadinessTimeout: const Duration(milliseconds: 200),
    vpnStatusPollInterval: const Duration(milliseconds: 5),
  );
  return (controller, profiles);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stop during an in-flight bridge start cancels the late completion',
    () async {
      final _PendingStartVpnBridge bridge = _PendingStartVpnBridge();
      final (ConnectionController controller, ProfilesController profiles) =
          await _buildController(bridge);
      addTearDown(controller.dispose);
      await profiles.addProfile(name: 'test', rawConfig: _rawConfig);

      // start() must not be awaited here: it stays blocked inside
      // vpnBridge.start until the fake gate is released.
      final Future<void> startFuture = controller.start();
      await bridge.startEntered.future;

      expect(controller.status, ConnectionStatus.connecting);
      expect(bridge.startCalls, 1);
      expect(bridge.stopCalls, 0);

      // Stop while the native start is still pending. It must reach the
      // bridge now (the native side uses its session id to cancel), not
      // after the old start resolves.
      await controller.stop();

      expect(bridge.stopCalls, 1);
      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, isNull);
      expect(controller.uptime, isNull);

      // The platform finally answers the OLD start. The controller must
      // recognize the generation change, stay disconnected, not start its
      // uptime/poll timers, and not issue a second blind stop that could
      // kill a newer native session.
      bridge.releaseStart.complete();
      await startFuture;
      await pumpEventQueue();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, isNull);
      expect(controller.uptime, isNull);
      expect(bridge.stopCalls, 1);
    },
  );
}
