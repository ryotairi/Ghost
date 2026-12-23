// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Lifecycle states of the managed sing-box subprocess.
enum SingboxProcessState {
  /// No process exists (initial state, after a clean stop or an exit).
  stopped,

  /// [SingboxProcess.start] is spawning the process.
  starting,

  /// The process is alive and its output is being streamed.
  running,

  /// [SingboxProcess.stop] is in progress.
  stopping,
}

/// Receives decoded stdout/stderr lines from the sing-box subprocess.
typedef SingboxLogCallback = void Function(String line);

/// Receives the process exit code when sing-box terminates on its own
/// (crash, killed externally, failed startup). Not invoked for a deliberate
/// [SingboxProcess.stop].
typedef SingboxExitCallback = void Function(int exitCode);

/// Owns one sing-box subprocess (`sing-box run -c <config> -D <workdir>`)
/// and streams its output to a log callback.
///
/// The class intentionally knows nothing about Flutter widgets; it only uses
/// `dart:io` plus an optional [defaultWorkDirectory] helper backed by
/// `path_provider`.
class SingboxProcess {
  SingboxProcess({
    required this.binaryPath,
    required this.configPath,
    required this.onLog,
    this.workDir,
    this.onExit,
    this.launcherExecutable,
    this.launcherArguments = const <String>[],
    this.stdinSecret,
  });

  /// Path to the sing-box executable (e.g. `assets/singbox/sing-box-linux-amd64`).
  final String binaryPath;

  /// Path of the sing-box JSON configuration to run.
  final String configPath;

  /// Working directory handed to sing-box via `-D`. When null, a default
  /// directory from [defaultWorkDirectory] is used and created on start.
  final String? workDir;

  /// Called for every stdout/stderr line produced by the process.
  final SingboxLogCallback onLog;

  /// Called once when the process exits on its own (not when stopped via
  /// [stop]).
  final SingboxExitCallback? onExit;

  /// Optional launcher spawned INSTEAD of [binaryPath] - `sudo` for Linux
  /// TUN mode. [launcherArguments] are placed before sing-box's own
  /// `run -c ... -D ...` arguments and normally already contain [binaryPath]
  /// after a `--` separator.
  ///
  /// sudo is a monitor process that keeps the caller's real uid and relays
  /// signals to the command, so [stop]'s SIGTERM still reaches sing-box
  /// through it (unlike pkexec, which setreuid(0,0)s itself and therefore
  /// becomes unsignalable for the unprivileged app).
  final String? launcherExecutable;
  final List<String> launcherArguments;

  /// Secret (the sudo password for `sudo -S`) written to stdin once, then
  /// stdin is closed. It is NEVER logged: the log lines only ever carry the
  /// executable name and pid.
  final String? stdinSecret;

  Process? _process;
  SingboxProcessState _state = SingboxProcessState.stopped;
  Completer<int>? _exitCompleter;
  bool _stopping = false;

  SingboxProcessState get state => _state;

  /// True while the process is being spawned or is alive.
  bool get isRunning =>
      _state == SingboxProcessState.starting ||
      _state == SingboxProcessState.running;

  /// OS process id of the running sing-box, or null.
  int? get pid => _process?.pid;

  /// Resolves with the exit code of the most recently spawned process (-1 on
  /// spawn failure). Resolves with null immediately when nothing was ever
  /// started.
  Future<int?> waitForExit() async => _exitCompleter?.future;

  /// Spawns `sing-box run -c <config> -D <workdir>`.
  ///
  /// No-op when the process is already starting or running. Rethrows spawn
  /// errors (binary missing, permission denied, ...) after resetting the
  /// state to [SingboxProcessState.stopped].
  Future<void> start() async {
    if (isRunning || _state == SingboxProcessState.stopping) {
      _log('[ghost_proxy] sing-box start ignored (state: ${_state.name})');
      return;
    }
    _state = SingboxProcessState.starting;
    _stopping = false;
    _exitCompleter = Completer<int>();

    final effectiveWorkDir = workDir ?? await defaultWorkDirectory();
    try {
      await Directory(effectiveWorkDir).create(recursive: true);
      final String executable = launcherExecutable ?? binaryPath;
      final List<String> arguments = <String>[
        ...launcherArguments,
        'run',
        '-c',
        configPath,
        '-D',
        effectiveWorkDir,
      ];
      final process = await Process.start(executable, arguments);
      _process = process;
      _state = SingboxProcessState.running;

      _log(
        '[ghost_proxy] sing-box started via $executable (pid ${process.pid})',
      );

      // `sudo -S` reads its password from stdin. Write it once and close the
      // pipe: sudo then never blocks waiting for more input, and a wrong
      // password fails immediately instead of re-prompting forever. The
      // secret itself never reaches the log callbacks.
      final String? secret = stdinSecret;
      if (secret != null) {
        try {
          process.stdin.writeln(secret);
          await process.stdin.flush();
        } catch (error) {
          _log('[ghost_proxy] failed to pass the sudo password: $error');
        } finally {
          try {
            await process.stdin.close();
          } catch (_) {
            // The child may already be gone; the exit handler reports it.
          }
        }
      }

      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_safeLog);
      process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_safeLog);

      unawaited(
        process.exitCode.then((int code) => _handleExit(process, code)),
      );
    } catch (error) {
      _state = SingboxProcessState.stopped;
      _exitCompleter?.complete(-1);
      _log('[ghost_proxy] failed to start sing-box: $error');
      rethrow;
    }
  }

  /// Stops the process gracefully: sends SIGTERM, waits up to [gracePeriod]
  /// for a normal exit, then escalates to SIGKILL. No-op when not running.
  Future<void> stop({Duration gracePeriod = const Duration(seconds: 5)}) async {
    final process = _process;
    if (process == null ||
        _state == SingboxProcessState.stopped ||
        _state == SingboxProcessState.stopping) {
      return;
    }
    _state = SingboxProcessState.stopping;
    _stopping = true;
    final completer = _exitCompleter;
    _log('[ghost_proxy] stopping sing-box (pid ${process.pid})...');
    process.kill(ProcessSignal.sigterm);
    try {
      await completer?.future.timeout(gracePeriod);
    } on TimeoutException {
      _log('[ghost_proxy] graceful stop timed out, sending SIGKILL');
      process.kill(ProcessSignal.sigkill);
      await completer?.future;
    }
  }

  /// Convenience wrapper: stops the current process (if any), then starts a
  /// fresh one with the same configuration.
  Future<void> restart() async {
    _log('[ghost_proxy] restarting sing-box...');
    await stop();
    await start();
  }

  // Internal ------------------------------------------------------------

  void _handleExit(Process process, int exitCode) {
    if (!identical(_process, process)) {
      // Exit event of a stale process; the current one is tracked separately.
      return;
    }
    _process = null;
    _state = SingboxProcessState.stopped;
    final wasStopping = _stopping;
    _stopping = false;
    _exitCompleter?.complete(exitCode);
    _log(
      '[ghost_proxy] sing-box exited with code $exitCode'
      '${wasStopping ? ' (requested stop)' : ''}',
    );
    if (!wasStopping) {
      onExit?.call(exitCode);
    }
  }

  void _log(String line) => _safeLog(line);

  void _safeLog(String line) {
    try {
      onLog(line);
    } catch (_) {
      // A faulty log callback must not take down the output stream listeners.
    }
  }
}

/// Default working directory for the sing-box process, resolved through
/// `path_provider` (application support directory) so callers do not have to
/// care about per-platform details. Ends with a `singbox` subfolder.
Future<String> defaultWorkDirectory() async {
  final supportDir = await getApplicationSupportDirectory();
  return '${supportDir.path}${Platform.pathSeparator}singbox';
}
