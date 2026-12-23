// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for [LinuxElevationService]: root and CAP_NET_ADMIN binaries
// run sing-box directly, cached sudo runs without a prompt, and a password
// prompt is only shown when sudo actually needs one. Cancelling the prompt
// (or missing sudo) aborts the TUN start.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/linux_elevation.dart';

/// Builds a runner from `id -u`, `getcap` and `sudo -n true` answers.
/// Every call is recorded so tests can assert sudo was never touched.
class ScriptedRunner {
  ScriptedRunner({
    this.uid = '1000',
    this.getcapOutput = '',
    this.getcapExitCode = 1,
    this.sudoExitCode = 1,
    this.sudoMissing = false,
  });

  final String uid;
  final String getcapOutput;
  final int getcapExitCode;
  final int sudoExitCode;
  final bool sudoMissing;

  final List<String> calls = <String>[];

  Future<ProcessResult> call(String executable, List<String> arguments) async {
    calls.add('$executable ${arguments.join(' ')}');
    switch (executable) {
      case 'id':
        return ProcessResult(1, 0, '$uid\n', '');
      case 'getcap':
        return ProcessResult(2, getcapExitCode, getcapOutput, '');
      case 'sudo':
        if (sudoMissing) {
          throw ProcessException(executable, arguments, 'not found', 2);
        }
        return ProcessResult(3, sudoExitCode, '', '');
      default:
        throw StateError('unexpected executable: $executable');
    }
  }
}

void main() {
  const String binary = '/opt/ghost/sing-box';

  test('root runs sing-box directly without sudo', () async {
    final ScriptedRunner runner = ScriptedRunner(uid: '0');
    final LinuxElevationPlan plan = await LinuxElevationService(
      runner: runner.call,
    ).plan(binaryPath: binary);

    expect(plan.elevated, isFalse);
    expect(plan.executable, isNull);
    expect(plan.stdinSecret, isNull);
    expect(runner.calls, <String>['id -u']);
  });

  test('a binary with CAP_NET_ADMIN runs directly without sudo', () async {
    final ScriptedRunner runner = ScriptedRunner(
      getcapOutput: '$binary cap_net_admin,cap_net_raw=ep\n',
      getcapExitCode: 0,
    );
    final LinuxElevationPlan plan = await LinuxElevationService(
      runner: runner.call,
    ).plan(binaryPath: binary);

    expect(plan.elevated, isFalse);
    expect(runner.calls, <String>['id -u', 'getcap $binary']);
  });

  test('cached sudo credentials run without a password prompt', () async {
    final ScriptedRunner runner = ScriptedRunner(sudoExitCode: 0);
    bool prompted = false;
    final LinuxElevationPlan plan =
        await LinuxElevationService(runner: runner.call).plan(
          binaryPath: binary,
          passwordPrompt: () async {
            prompted = true;
            return 'secret';
          },
        );

    expect(plan.executable, 'sudo');
    expect(plan.arguments, <String>['-n', '--', binary]);
    expect(plan.stdinSecret, isNull);
    expect(prompted, isFalse);
  });

  test('sudo -S gets the prompted password on stdin', () async {
    final ScriptedRunner runner = ScriptedRunner();
    final LinuxElevationPlan plan = await LinuxElevationService(
      runner: runner.call,
    ).plan(binaryPath: binary, passwordPrompt: () async => 'hunter2');

    expect(plan.elevated, isTrue);
    expect(plan.executable, 'sudo');
    expect(plan.arguments, <String>['-S', '-p', '', '--', binary]);
    expect(plan.stdinSecret, 'hunter2');
    expect(plan.reason, isNot(contains('hunter2')));
  });

  test('a cancelled prompt aborts the TUN start', () async {
    final ScriptedRunner runner = ScriptedRunner();
    expect(
      () =>
          LinuxElevationService(runner: runner.call)
              .plan(binaryPath: binary, passwordPrompt: () async => null),
      throwsA(
        isA<LinuxElevationException>().having(
          (LinuxElevationException e) => e.message,
          'message',
          contains('cancelled'),
        ),
      ),
    );
  });

  test('an empty password is treated like a cancellation', () async {
    final ScriptedRunner runner = ScriptedRunner();
    expect(
      () =>
          LinuxElevationService(runner: runner.call)
              .plan(binaryPath: binary, passwordPrompt: () async => ''),
      throwsA(isA<LinuxElevationException>()),
    );
  });

  test('a missing prompt callback aborts instead of hanging on sudo', () async {
    final ScriptedRunner runner = ScriptedRunner();
    expect(
      () => LinuxElevationService(runner: runner.call).plan(binaryPath: binary),
      throwsA(isA<LinuxElevationException>()),
    );
  });

  test('missing sudo reports an actionable error', () async {
    final ScriptedRunner runner = ScriptedRunner(sudoMissing: true);
    expect(
      () =>
          LinuxElevationService(runner: runner.call)
              .plan(binaryPath: binary, passwordPrompt: () async => 'pw'),
      throwsA(
        isA<LinuxElevationException>().having(
          (LinuxElevationException e) => e.message,
          'message',
          contains('sudo was not found'),
        ),
      ),
    );
  });

  group('LinuxSingboxCleanup', () {
    test('matches direct and sudo sing-box argv, but nothing else', () {
      const String config = '/home/u/.local/share/ghost/active_profile.json';
      final List<int> pids = singboxPidsForConfig(
        '  101 /opt/ghost/sing-box run -c $config -D /tmp/work\n'
        '  202 sudo -n -- /opt/ghost/sing-box run -c $config -D /tmp/work\n'
        '  303 /opt/other/sing-box run -c /tmp/other.json -D /tmp/work\n'
        '  404 ps -eo pid=,args=\n'
        '  505 /usr/bin/grep run -c $config\n',
        config,
      );
      expect(pids, <int>[101, 202]);
    });

    late Directory tempDir;
    late String configPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ghost_cleanup_');
      configPath = '${tempDir.path}${Platform.pathSeparator}active.json';
      File(configPath).writeAsStringSync('{}');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    /// Starts a fake sing-box that stays alive until it is SIGTERMed.
    Future<Process> spawnStale() async {
      final String script =
          '${tempDir.path}${Platform.pathSeparator}fake-sing-box.sh';
      File(script).writeAsStringSync(
        '#!/bin/sh\n'
        // No `exec`: the shell must KEEP its `run -c <config>` argv so ps
        // can identify it, exactly like the real sing-box process.
        'while true; do sleep 1; done\n',
      );
      Process.runSync('chmod', <String>['755', script]);
      return Process.start(script, <String>[
        'run',
        '-c',
        configPath,
        '-D',
        tempDir.path,
      ]);
    }

    test('direct cleanup SIGTERMs a same-user leftover', () async {
      final Process stale = await spawnStale();
      final List<int> found = await const LinuxSingboxCleanup().stopStale(
        configPath: configPath,
      );

      expect(found, contains(stale.pid));
      expect(await stale.exitCode, isNot(0));
      expect(await const LinuxSingboxCleanup().findStale(configPath), isEmpty);
    });

    test('a sudo plan kills the leftover and reuses the password', () async {
      final Process stale = await spawnStale();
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
        'while [ "\$1" != "--" ]; do shift; done\n'
        'shift\n'
        'exec "\$@"\n',
      );
      Process.runSync('chmod', <String>['755', fakeSudo]);

      final LinuxElevationPlan plan = LinuxElevationPlan(
        executable: fakeSudo,
        arguments: const <String>['-S', '-p', '', '--', '/fake/sing-box'],
        stdinSecret: 'hunter2',
        reason: 'test',
      );
      final List<int> found = await const LinuxSingboxCleanup().stopStale(
        configPath: configPath,
        elevation: plan,
      );

      expect(found, contains(stale.pid));
      expect(await stale.exitCode, isNot(0));
      expect(File(secretFile).readAsStringSync(), 'hunter2');
      final String args = File(argsFile).readAsStringSync();
      expect(args, contains('kill\n'));
      expect(args, contains('-TERM\n'));
      expect(args, contains('${stale.pid}\n'));
      // The sing-box part of the plan is not reused for the kill command.
      expect(args, isNot(contains('/fake/sing-box')));
    });
  });
}
