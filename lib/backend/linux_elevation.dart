// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

/// Runs a short-lived helper process and returns its result. Injectable so
/// tests can script `id`/`getcap`/`sudo` answers without touching the host.
typedef LinuxProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Asks the user for the sudo password. Returns null when the prompt was
/// cancelled - the tunnel must then NOT be started.
typedef LinuxPasswordPrompt = Future<String?> Function();

/// Default [LinuxProcessRunner] backed by `dart:io` [Process.run].
Future<ProcessResult> defaultLinuxProcessRunner(
  String executable,
  List<String> arguments,
) {
  return Process.run(
    executable,
    arguments,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

/// A TUN start cannot proceed (missing sudo, or the password prompt was
/// cancelled). The message is safe to show verbatim in the UI/Logs page.
class LinuxElevationException implements Exception {
  const LinuxElevationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// How sing-box has to be spawned for the Linux TUN mode.
class LinuxElevationPlan {
  const LinuxElevationPlan({
    this.executable,
    this.arguments = const <String>[],
    this.stdinSecret,
    required this.reason,
  });

  /// Executable spawned INSTEAD of the sing-box binary (`sudo`), or null
  /// when sing-box can run directly (root, or the binary already carries
  /// CAP_NET_ADMIN).
  final String? executable;

  /// Arguments placed BEFORE sing-box's own `run -c ... -D ...` arguments.
  /// For sudo plans this is e.g. `['-n', '--', binaryPath]` or
  /// `['-S', '-p', '', '--', binaryPath]`.
  final List<String> arguments;

  /// Secret written to the child's stdin right after spawning (`sudo -S`),
  /// then stdin is closed. Never logged; SingboxProcess treats it as
  /// write-only.
  final String? stdinSecret;

  /// Short explanation for the Logs page (no secrets).
  final String reason;

  /// Whether a helper (`sudo`) is used instead of spawning sing-box itself.
  bool get elevated => executable != null;
}

/// Decides whether Linux TUN mode needs privilege elevation and how to get
/// it.
///
/// Why `sudo` and not `pkexec`: pkexec `setreuid(0, 0)`s itself before
/// exec'ing the payload, so after the switch an unprivileged app process is
/// no longer ALLOWED to signal it (kill(2) checks real/saved uid) - the app
/// could never stop its own tunnel. sudo deliberately runs as a monitor
/// process that keeps the caller's real uid and RELAYS received signals to
/// the command, so `Process.kill(..., sigterm)` reaches sing-box through
/// sudo and a normal stop works without a second elevation.
///
/// The order of attempts:
///  1. Already root (`id -u` == 0): run sing-box directly.
///  2. The binary already carries `cap_net_admin` (`getcap`): run directly -
///     a one-time `setcap` setup therefore never prompts again.
///  3. `sudo -n true` succeeds (cached credentials or passwordless sudo):
///     spawn `sudo -n -- <binary> ...`, no prompt.
///  4. Otherwise ask the user through [passwordPrompt] and spawn
///     `sudo -S -p '' -- <binary> ...`, writing the password to stdin.
///     Cancelling the prompt throws [LinuxElevationException], so TUN mode
///     never starts without the privileges it needs.
class LinuxElevationService {
  const LinuxElevationService({this.runner = defaultLinuxProcessRunner});

  final LinuxProcessRunner runner;

  /// Resolves the spawn plan for [binaryPath]. [passwordPrompt] is only
  /// invoked when sudo actually needs a password; it may be null, in which
  /// case a required prompt aborts with [LinuxElevationException].
  Future<LinuxElevationPlan> plan({
    required String binaryPath,
    LinuxPasswordPrompt? passwordPrompt,
  }) async {
    if (await _isRoot()) {
      return const LinuxElevationPlan(
        reason: 'already running as root, sing-box runs directly',
      );
    }
    if (await _hasNetAdminCapability(binaryPath)) {
      return const LinuxElevationPlan(
        reason: 'binary carries CAP_NET_ADMIN, sing-box runs directly',
      );
    }

    final bool? cached = await _sudoNonInteractive();
    if (cached == null) {
      throw const LinuxElevationException(
        'TUN mode on Linux needs root privileges, but sudo was not found. '
        'Install sudo, run the app as root, or grant the binary '
        'CAP_NET_ADMIN (sudo setcap cap_net_admin,cap_net_raw+ep <binary>).',
      );
    }
    if (cached) {
      return LinuxElevationPlan(
        executable: 'sudo',
        arguments: <String>['-n', '--', binaryPath],
        reason: 'sudo with cached/passwordless credentials (no prompt)',
      );
    }

    final String? password = passwordPrompt == null
        ? null
        : await passwordPrompt();
    if (password == null || password.isEmpty) {
      throw const LinuxElevationException(
        'TUN mode on Linux needs root privileges. The sudo password prompt '
        'was cancelled, so the tunnel was not started. Switch to Proxy mode '
        'to use the local proxies without root.',
      );
    }
    return LinuxElevationPlan(
      executable: 'sudo',
      arguments: <String>['-S', '-p', '', '--', binaryPath],
      stdinSecret: password,
      reason: 'sudo with a password supplied by the user',
    );
  }

  /// Whether the current process runs as uid 0.
  Future<bool> _isRoot() async {
    try {
      final ProcessResult result = await runner('id', const <String>['-u']);
      return result.exitCode == 0 && '${result.stdout}'.trim() == '0';
    } catch (_) {
      return false;
    }
  }

  /// Whether [binaryPath] carries the capability TUN needs.
  Future<bool> _hasNetAdminCapability(String binaryPath) async {
    try {
      final ProcessResult result = await runner('getcap', <String>[binaryPath]);
      if (result.exitCode != 0) {
        return false;
      }
      return '${result.stdout}'.contains('cap_net_admin');
    } catch (_) {
      // getcap missing/unreadable: assume no capability, sudo takes over.
      return false;
    }
  }

  /// `sudo -n true`: true when sudo works without a password, false when it
  /// needs one, null when sudo itself is unavailable.
  Future<bool?> _sudoNonInteractive() async {
    try {
      final ProcessResult result = await runner('sudo', const <String>[
        '-n',
        'true',
      ]);
      return result.exitCode == 0;
    } on ProcessException {
      return null; // sudo is not installed / not on PATH.
    } catch (_) {
      return false;
    }
  }
}

/// Extracts the PIDs of sing-box processes running [configPath] from
/// `ps -eo pid=,args=` output.
///
/// The match is deliberately narrow: the argv must contain BOTH a
/// `sing-box` executable name and the exact `run -c <configPath>` sequence
/// the app spawns. This catches sing-box started directly AND through sudo,
/// while never matching the `ps` process itself, the Flutter UI, or an
/// unrelated daemon.
List<int> singboxPidsForConfig(String psOutput, String configPath) {
  final String marker = 'run -c $configPath';
  final List<int> pids = <int>[];
  for (final String line in const LineSplitter().convert(psOutput)) {
    final RegExpMatch? match = RegExp(r'^\s*(\d+)\s+(.*)$').firstMatch(line);
    if (match == null) {
      continue;
    }
    final String arguments = match.group(2)!;
    if (arguments.contains('sing-box') && arguments.contains(marker)) {
      pids.add(int.parse(match.group(1)!));
    }
  }
  return pids;
}

/// Stops sing-box processes left over from an earlier app run.
///
/// This matters for Linux TUN: an orphaned non-root sing-box can keep the
/// Clash API port alive without owning a tun interface. A later elevated
/// start then either loses the API port or - worse - the UI attaches to the
/// OLD process and looks connected while no tunnel exists.
class LinuxSingboxCleanup {
  const LinuxSingboxCleanup({this.runner = defaultLinuxProcessRunner});

  final LinuxProcessRunner runner;

  /// Lists stale sing-box PIDs for [configPath]. Errors mean "unknown",
  /// represented as an empty list so a broken `ps` never blocks a connect.
  Future<List<int>> findStale(String configPath) async {
    try {
      final ProcessResult result = await runner('ps', const <String>[
        '-eo',
        'pid=,args=',
      ]);
      if (result.exitCode != 0) {
        return const <int>[];
      }
      return singboxPidsForConfig('${result.stdout}', configPath);
    } catch (_) {
      return const <int>[];
    }
  }

  /// SIGTERMs every stale sing-box for [configPath] and returns the PIDs it
  /// found (whether or not signalling succeeded). A non-empty result tells
  /// the caller to wait for the old Clash API to disappear before spawning
  /// the new engine.
  ///
  /// With [elevation] null the processes are signalled directly (works for
  /// same-user leftovers). With a sudo plan, one sudo invocation kills them
  /// all as root, reusing the plan's `-n`/`-S` flags and password, so a
  /// root-owned leftover needs no second prompt.
  Future<List<int>> stopStale({
    required String configPath,
    LinuxElevationPlan? elevation,
  }) async {
    final List<int> pids = await findStale(configPath);
    if (pids.isEmpty) {
      return const <int>[];
    }
    if (elevation == null || !elevation.elevated) {
      for (final int pid in pids) {
        Process.killPid(pid, ProcessSignal.sigterm);
      }
      return pids;
    }

    final List<String> sudoFlags = <String>[];
    // Keep only sudo's own flags (`-n` or `-S -p ''`); everything after
    // `--` is the sing-box command and must not be reused for kill.
    for (final String argument in elevation.arguments) {
      if (argument == '--') {
        break;
      }
      sudoFlags.add(argument);
    }

    try {
      final Process process = await Process.start(
        elevation.executable!,
        <String>[
          ...sudoFlags,
          '--',
          'kill',
          '-TERM',
          for (final int pid in pids) '$pid',
        ],
      );
      final String? secret = elevation.stdinSecret;
      if (secret != null) {
        process.stdin.writeln(secret);
        await process.stdin.flush();
      }
      await process.stdin.close();
      await process.exitCode.timeout(const Duration(seconds: 5));
      return pids;
    } catch (_) {
      return pids;
    }
  }
}
