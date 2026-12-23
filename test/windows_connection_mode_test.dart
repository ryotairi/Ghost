// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Windows support tests that do NOT need a Windows host: the privilege check
// is scripted through [WindowsProcessRunner], and the controller integration
// uses injected Windows capabilities plus a fake sing-box shell script.
//
// Contract: TUN requires an elevated Ghost process and never spawns sing-box
// without it; proxy mode neither checks elevation nor writes a tun inbound.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/platform_capabilities.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/windows_privileges.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _rawConfig =
    '{"outbounds":[{"type":"direct","tag":"proxy"}],'
    '"route":{"final":"proxy"}}';

class FakeWindowsPrivileges extends WindowsPrivileges {
  FakeWindowsPrivileges(this.administrator);

  final bool administrator;
  int checks = 0;

  @override
  Future<bool> isAdministrator() async {
    checks++;
    return administrator;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WindowsPrivileges', () {
    test('PowerShell True means elevated', () async {
      final WindowsPrivileges privileges = WindowsPrivileges(
        runner: (String executable, List<String> arguments) async {
          expect(executable, 'powershell.exe');
          expect(arguments, contains('-NonInteractive'));
          return ProcessResult(1, 0, 'True\r\n', '');
        },
      );
      expect(await privileges.isAdministrator(), isTrue);
    });

    test('PowerShell False means not elevated (no fallback needed)', () async {
      int calls = 0;
      final WindowsPrivileges privileges = WindowsPrivileges(
        runner: (String executable, List<String> arguments) async {
          calls++;
          return ProcessResult(1, 0, 'False\r\n', '');
        },
      );
      expect(await privileges.isAdministrator(), isFalse);
      expect(calls, 1);
      expect(
        () => privileges.ensureAdministrator(),
        throwsA(
          isA<WindowsTunException>().having(
            (WindowsTunException e) => e.message,
            'message',
            contains('administrator'),
          ),
        ),
      );
    });

    test(
      'net session is the fallback when PowerShell is unavailable',
      () async {
        final WindowsPrivileges privileges = WindowsPrivileges(
          runner: (String executable, List<String> arguments) async {
            if (executable == 'powershell.exe') {
              throw ProcessException(executable, arguments, 'not found', 2);
            }
            expect(executable, 'net');
            expect(arguments, <String>['session']);
            return ProcessResult(2, 0, '', '');
          },
        );
        expect(await privileges.isAdministrator(), isTrue);
      },
    );

    test('a failed PowerShell and net session mean not elevated', () async {
      final WindowsPrivileges privileges = WindowsPrivileges(
        runner: (String executable, List<String> arguments) async {
          return ProcessResult(1, 1, '', 'access denied');
        },
      );
      expect(await privileges.isAdministrator(), isFalse);
    });
  });

  group('Windows connection mode', () {
    late Directory tempDir;
    late String binaryPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ghost_windows_mode_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (MethodCall call) async => tempDir.path,
          );
      binaryPath = '${tempDir.path}${Platform.pathSeparator}fake-sing-box.sh';
      File(binaryPath).writeAsStringSync(
        '#!/bin/sh\n'
        'printf started > "${tempDir.path}${Platform.pathSeparator}spawned.txt"\n'
        'exec sleep 30\n',
      );
      Process.runSync('chmod', <String>['755', binaryPath]);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await tempDir.delete(recursive: true);
    });

    Future<(ConnectionController, FakeWindowsPrivileges)> buildController(
      String mode, {
      required bool administrator,
    }) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        AppSettingsStore.storageKey: jsonEncode(<String, Object?>{
          'connectionMode': mode,
          'clashApiUrl': 'http://127.0.0.1:1',
        }),
      });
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
      final FakeWindowsPrivileges privileges = FakeWindowsPrivileges(
        administrator,
      );
      final ConnectionController controller = ConnectionController(
        profiles: profiles,
        settings: settings,
        logs: LogsController(),
        singboxBinaryResolver: () => binaryPath,
        useVpnChannel: () => false,
        capabilities: PlatformCapabilities.forPlatform(TargetPlatform.windows),
        windowsPrivileges: privileges,
        apiReadinessTimeout: const Duration(milliseconds: 200),
      );
      addTearDown(controller.dispose);
      await profiles.addProfile(name: 'test', rawConfig: _rawConfig);
      return (controller, privileges);
    }

    Map<String, Object?> readConfig() => Map<String, Object?>.from(
      jsonDecode(
        File('${tempDir.path}${Platform.pathSeparator}active_profile.json')
            .readAsStringSync(),
      ) as Map,
    );

    bool spawned() =>
        File('${tempDir.path}${Platform.pathSeparator}spawned.txt')
            .existsSync();

    test('TUN without administrator rights never spawns sing-box', () async {
      final (
        ConnectionController controller,
        FakeWindowsPrivileges privileges,
      ) = await buildController(
        'tun',
        administrator: false,
      );

      await controller.start();

      expect(controller.status, ConnectionStatus.disconnected);
      expect(controller.error, contains('administrator'));
      expect(privileges.checks, 1);
      expect(spawned(), isFalse);
    });

    test(
      'TUN as administrator writes the tun config and spawns directly',
      () async {
        final (
          ConnectionController controller,
          FakeWindowsPrivileges privileges,
        ) = await buildController(
          'tun',
          administrator: true,
        );

        await controller.start();

        expect(privileges.checks, 1);
        expect(spawned(), isTrue);
        final Map<String, Object?> config = readConfig();
        final List<Object?> inbounds = config['inbounds']! as List;
        expect(
          Map<String, Object?>.from(inbounds.first! as Map)['type'],
          'tun',
        );
      },
    );

    test(
      'proxy mode skips the administrator check and the tun inbound',
      () async {
        final (
          ConnectionController controller,
          FakeWindowsPrivileges privileges,
        ) = await buildController(
          'proxy',
          administrator: false,
        );

        await controller.start();

        expect(privileges.checks, 0);
        expect(spawned(), isTrue);
        final Map<String, Object?> config = readConfig();
        final List<Object?> inbounds = config['inbounds']! as List;
        expect(
          inbounds.any(
            (Object? entry) => entry is Map && entry['type'] == 'tun',
          ),
          isFalse,
        );
      },
    );
  });
}
