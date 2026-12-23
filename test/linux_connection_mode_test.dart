// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// End-to-end Linux connection-mode wiring: the desktop (subprocess) start
// path must write the config for the selected mode and hand it to sing-box.
//
// A real process is spawned (a shell script that just sleeps) so the
// controller walks its normal write -> spawn -> readiness-poll path; the
// Clash API never answers, which is irrelevant here - the test asserts the
// file written BEFORE the spawn and the Linux TUN permission hint appended
// to the failure in TUN mode.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/linux_elevation.dart';
import 'package:ghost_proxy/backend/platform_capabilities.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _rawConfig =
    '{"outbounds":[{"type":"direct","tag":"proxy"}],'
    '"route":{"final":"proxy"}}';

Map<String, Object?> _readConfig(Directory dir) {
  final File file = File(
    '${dir.path}${Platform.pathSeparator}active_profile.json',
  );
  return Map<String, Object?>.from(jsonDecode(file.readAsStringSync()) as Map);
}

List<Map<String, Object?>> _inbounds(Map<String, Object?> config) {
  final Object? raw = config['inbounds'];
  if (raw is! List) {
    return const <Map<String, Object?>>[];
  }
  return <Map<String, Object?>>[
    for (final Object? entry in raw) Map<String, Object?>.from(entry! as Map),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String binaryPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ghost_linux_mode_');
    // path_provider mock: the active config is written under this directory.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => tempDir.path,
        );
    // Stand-in for the sing-box binary: stays alive until the controller's
    // stop() SIGTERMs it, so the readiness poll times out normally. The
    // marker file proves a process was actually spawned.
    binaryPath = '${tempDir.path}${Platform.pathSeparator}fake-sing-box.sh';
    final File script = File(binaryPath)
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'printf started > "${tempDir.path}${Platform.pathSeparator}spawned.txt"\n'
        'exec sleep 30\n',
      );
    Process.runSync('chmod', <String>['755', script.path]);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await tempDir.delete(recursive: true);
  });

  Future<ConnectionController> buildController(
    String mode, {
    LinuxElevationService? elevation,
    LinuxSingboxCleanup? cleanup,
    LinuxPasswordPrompt? passwordPrompt,
  }) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      AppSettingsStore.storageKey: jsonEncode(<String, Object?>{
        'connectionMode': mode,
        // Keep every test away from any real Clash API on the host's 9090.
        'clashApiUrl': 'http://127.0.0.1:1',
      }),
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
    final ConnectionController controller = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: LogsController(),
      singboxBinaryResolver: () => binaryPath,
      useVpnChannel: () => false,
      capabilities: PlatformCapabilities.forPlatform(TargetPlatform.linux),
      linuxElevation: elevation ?? const _DirectElevation(),
      linuxCleanup: cleanup ?? const LinuxSingboxCleanup(),
      apiReadinessTimeout: const Duration(milliseconds: 200),
    );
    controller.linuxPasswordPrompt = passwordPrompt;
    addTearDown(controller.dispose);
    await profiles.addProfile(name: 'test', rawConfig: _rawConfig);
    return controller;
  }

  test(
    'TUN mode writes the Linux tun config and hints at the capability',
    () async {
      final ConnectionController controller = await buildController('tun');
      expect(controller.connectionMode.id, 'tun');
      expect(controller.usesTun, isTrue);

      await controller.start();
      // The fake binary never serves the Clash API, so the attempt ends
      // disconnected with the Linux TUN permission hint in the error.
      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, contains('CAP_NET_ADMIN'));
      expect(controller.error, contains(binaryPath));

      final Map<String, Object?> config = _readConfig(tempDir);
      final List<Map<String, Object?>> inbounds = _inbounds(config);
      expect(inbounds.first['type'], 'tun');
      expect(inbounds.first['tag'], 'tun-in');
      final Map<String, Object?> route = Map<String, Object?>.from(
        config['route']! as Map,
      );
      expect(route['auto_detect_interface'], isTrue);
      expect(config.containsKey('dns'), isTrue);
    },
  );

  test('proxy mode writes a tun-less Linux config', () async {
    final ConnectionController controller = await buildController('proxy');
    expect(controller.connectionMode.id, 'proxy');
    expect(controller.usesTun, isFalse);

    await controller.start();

    final Map<String, Object?> config = _readConfig(tempDir);
    final List<Map<String, Object?>> inbounds = _inbounds(config);
    expect(
      inbounds.any((Map<String, Object?> entry) => entry['type'] == 'tun'),
      isFalse,
    );
    expect(
      inbounds.any((Map<String, Object?> entry) => entry['type'] == 'mixed'),
      isTrue,
    );
    final Map<String, Object?> route = Map<String, Object?>.from(
      config['route']! as Map,
    );
    expect(route.containsKey('auto_detect_interface'), isFalse);
    // No Linux TUN hint outside TUN mode.
    expect(controller.error ?? '', isNot(contains('CAP_NET_ADMIN')));
  });

  test('a cancelled sudo prompt aborts the Linux TUN connect', () async {
    final _PromptedElevation elevation = _PromptedElevation(
      planFor: (_) => const LinuxElevationPlan(reason: 'unused'),
    );
    final ConnectionController controller = await buildController(
      'tun',
      elevation: elevation,
      // The user dismisses the password dialog.
      passwordPrompt: () async => null,
    );

    await controller.start();

    expect(controller.status, ConnectionStatus.disconnected);
    expect(controller.error, contains('cancelled'));
    expect(elevation.planCalls, 1);
    // Nothing was spawned: TUN must not start without root privileges.
    expect(
      File('${tempDir.path}${Platform.pathSeparator}spawned.txt').existsSync(),
      isFalse,
    );
  });

  test(
    'a supplied sudo password spawns sing-box through the launcher',
    () async {
      final String fakeSudo =
          '${tempDir.path}${Platform.pathSeparator}fake-sudo.sh';
      final String argsFile =
          '${tempDir.path}${Platform.pathSeparator}sudo-args.txt';
      final String secretFile =
          '${tempDir.path}${Platform.pathSeparator}sudo-secret.txt';
      File(fakeSudo).writeAsStringSync(
        '#!/bin/sh\n'
        'printf \'%s\\n\' "\$@" > "$argsFile"\n'
        'IFS= read -r line\n'
        'printf \'%s\' "\$line" > "$secretFile"\n'
        // Skip the sudo flags, then exec the real command (the fake sing-box).
        'while [ "\$1" != "--" ]; do shift; done\n'
        'shift\n'
        'exec "\$@"\n',
      );
      Process.runSync('chmod', <String>['755', fakeSudo]);

      final _PromptedElevation elevation = _PromptedElevation(
        planFor: (String password) => LinuxElevationPlan(
          executable: fakeSudo,
          arguments: <String>['-S', '-p', '', '--', binaryPath],
          stdinSecret: password,
          reason: 'test double: sudo with password',
        ),
      );
      final ConnectionController controller = await buildController(
        'tun',
        elevation: elevation,
        passwordPrompt: () async => 'hunter2',
      );

      await controller.start();

      expect(elevation.planCalls, 1);
      expect(elevation.seenBinary, binaryPath);
      expect(
        File(secretFile).readAsStringSync(),
        'hunter2',
        reason: 'sudo -S must receive the password on stdin',
      );
      final String rawArgs = File(argsFile).readAsStringSync();
      // Preserve empty argv entries (`-p ''`), drop only the final newline.
      final List<String> args = rawArgs
          .substring(0, rawArgs.length - 1)
          .split('\n');
      expect(args.take(5).toList(), <String>['-S', '-p', '', '--', binaryPath]);
      expect(args.sublist(5).take(2).toList(), <String>['run', '-c']);
      // The fake sing-box really ran behind the launcher.
      expect(
        File('${tempDir.path}${Platform.pathSeparator}spawned.txt')
            .existsSync(),
        isTrue,
      );
      // The password is not in any log line.
      expect(controller.error ?? '', isNot(contains('hunter2')));
    },
  );

  test('stale sing-box cleanup runs before spawning the new engine', () async {
    final _RecordingCleanup cleanup = _RecordingCleanup();
    final ConnectionController controller = await buildController(
      'tun',
      cleanup: cleanup,
    );

    await controller.start();

    expect(cleanup.calls, 1);
    expect(cleanup.seenConfigPath, contains('active_profile.json'));
    expect(cleanup.seenElevation, isNotNull);
    // A stale API answer must not be mistaken for the new engine: the fake
    // sing-box is still what was spawned, and the readiness poll timed out.
    expect(controller.status, ConnectionStatus.disconnected);
  });
}

/// Records cleanup calls and pretends one stale process was found.
class _RecordingCleanup extends LinuxSingboxCleanup {
  int calls = 0;
  String? seenConfigPath;
  LinuxElevationPlan? seenElevation;

  @override
  Future<List<int>> stopStale({
    required String configPath,
    LinuxElevationPlan? elevation,
  }) async {
    calls++;
    seenConfigPath = configPath;
    seenElevation = elevation;
    return <int>[424242];
  }
}

/// Elevation double used by the plain config tests: sing-box runs directly,
/// so no host `sudo` is ever involved.
class _DirectElevation extends LinuxElevationService {
  const _DirectElevation();

  @override
  Future<LinuxElevationPlan> plan({
    required String binaryPath,
    LinuxPasswordPrompt? passwordPrompt,
  }) async {
    return const LinuxElevationPlan(reason: 'test double: no elevation');
  }
}

/// Elevation double that drives the UI prompt and then either throws
/// (cancelled) or returns the plan built by [planFor].
class _PromptedElevation extends LinuxElevationService {
  _PromptedElevation({required this.planFor});

  final LinuxElevationPlan Function(String password) planFor;

  int planCalls = 0;
  String? seenBinary;

  @override
  Future<LinuxElevationPlan> plan({
    required String binaryPath,
    LinuxPasswordPrompt? passwordPrompt,
  }) async {
    planCalls++;
    seenBinary = binaryPath;
    final String? password = passwordPrompt == null
        ? null
        : await passwordPrompt();
    if (password == null || password.isEmpty) {
      throw const LinuxElevationException('sudo password prompt cancelled');
    }
    return planFor(password);
  }
}
