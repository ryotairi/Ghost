// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Process-level tests for the launcher support of [SingboxProcess]: the
// desktop TUN path on Linux spawns `sudo` (not sing-box itself) with the
// binary path in the launcher arguments, appends sing-box's own
// `run -c ... -D ...` arguments, writes the sudo password to stdin and never
// logs it, and SIGTERM still tears the process down.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/singbox_process.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String workDir;
  late String configPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ghost_launcher_');
    workDir = '${tempDir.path}${Platform.pathSeparator}work';
    configPath = '${tempDir.path}${Platform.pathSeparator}config.json';
    File(configPath).writeAsStringSync('{}');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  /// Writes an executable shell script recording its argv into `args.txt`.
  /// With [readSecret] it also reads one stdin line into `secret.txt`.
  String writeScript(String name, {bool readSecret = false}) {
    final String path = '${tempDir.path}${Platform.pathSeparator}$name';
    final String argsFile = '${tempDir.path}${Platform.pathSeparator}args.txt';
    final String secretFile =
        '${tempDir.path}${Platform.pathSeparator}secret.txt';
    File(path).writeAsStringSync(
      '#!/bin/sh\n'
      'printf \'%s\\n\' "\$@" > "$argsFile"\n'
      '${readSecret ? 'IFS= read -r line\nprintf \'%s\' "\$line" > "$secretFile"\n' : ''}'
      'exit 0\n',
    );
    Process.runSync('chmod', <String>['755', path]);
    return path;
  }

  /// Splits recorded argv lines while PRESERVING empty arguments (`-p ''`),
  /// dropping only the final newline.
  List<String> splitArgs(String content) {
    if (content.isEmpty) {
      return const <String>[];
    }
    final String trimmed = content.endsWith('\n')
        ? content.substring(0, content.length - 1)
        : content;
    return trimmed.split('\n');
  }

  List<String> recordedArgs() => splitArgs(
    File('${tempDir.path}${Platform.pathSeparator}args.txt').readAsStringSync(),
  );

  test('direct start appends run/-c/-D to the sing-box binary', () async {
    final String binary = writeScript('sing-box-direct.sh');
    final List<String> logs = <String>[];
    final SingboxProcess process = SingboxProcess(
      binaryPath: binary,
      configPath: configPath,
      workDir: workDir,
      onLog: logs.add,
    );

    await process.start();
    expect(await process.waitForExit(), 0);

    expect(recordedArgs(), <String>['run', '-c', configPath, '-D', workDir]);
    expect(logs.join('\n'), contains(binary));
  });

  test(
    'sudo launcher carries the binary path and the stdin password',
    () async {
      final String fakeSudo = writeScript('sudo.sh', readSecret: true);
      final List<String> logs = <String>[];
      final SingboxProcess process = SingboxProcess(
        binaryPath: '/opt/ghost/sing-box',
        configPath: configPath,
        workDir: workDir,
        onLog: logs.add,
        launcherExecutable: fakeSudo,
        launcherArguments: const <String>[
          '-S',
          '-p',
          '',
          '--',
          '/opt/ghost/sing-box',
        ],
        stdinSecret: 'hunter2',
      );

      await process.start();
      expect(await process.waitForExit(), 0);

      expect(recordedArgs(), <String>[
        '-S',
        '-p',
        '',
        '--',
        '/opt/ghost/sing-box',
        'run',
        '-c',
        configPath,
        '-D',
        workDir,
      ]);
      expect(
        File('${tempDir.path}${Platform.pathSeparator}secret.txt')
            .readAsStringSync(),
        'hunter2',
      );
      // The password must never reach the log stream.
      expect(logs.join('\n'), isNot(contains('hunter2')));
      expect(logs.join('\n'), contains(fakeSudo));
    },
  );

  test('stop() SIGTERMs a launcher process that stays alive', () async {
    final String marker = '${tempDir.path}${Platform.pathSeparator}stopped.txt';
    final String launcher =
        '${tempDir.path}${Platform.pathSeparator}sudo-wait.sh';
    File(launcher).writeAsStringSync(
      '#!/bin/sh\n'
      'trap \'printf stopped > "$marker"; exit 0\' TERM\n'
      'while true; do sleep 1; done\n',
    );
    Process.runSync('chmod', <String>['755', launcher]);

    final SingboxProcess process = SingboxProcess(
      binaryPath: '/opt/ghost/sing-box',
      configPath: configPath,
      workDir: workDir,
      onLog: (_) {},
      launcherExecutable: launcher,
      launcherArguments: const <String>['-n', '--', '/opt/ghost/sing-box'],
    );

    await process.start();
    expect(process.isRunning, isTrue);
    await process.stop(gracePeriod: const Duration(seconds: 5));
    expect(process.isRunning, isFalse);
    expect(File(marker).existsSync(), isTrue);
  });
}
