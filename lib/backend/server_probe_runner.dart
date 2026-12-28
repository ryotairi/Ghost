// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'clash_api_client.dart';
import 'profile_store.dart';
import 'server_probe_config.dart';
import 'server_selection.dart';
import 'singbox_process.dart';
import 'vpn_service_bridge.dart';

/// Result reported when a limiter wrapper's chain has no testable hop
/// (see [delayProbeTagForServer]): the UI only renders the failure state.
const DelayResult _untestableDelay = DelayResult(
  success: false,
  message: 'This layer has no testable outbound behind it.',
);

/// Runs a short-lived sing-box engine for OFFLINE server tests.
///
/// The engine is not a tunnel: it is started in proxy mode with no inbounds
/// (see [buildServerProbeConfig]), and only its Clash API is used to issue
/// the same `/proxies/<tag>/delay` requests the connected dashboard already
/// uses. Limiter wrapper tags are redirected to the first testable hop of
/// their chain ([delayProbeTagForServer]): a direct delay probe would dial
/// the limiter without the inbound flow metadata its strategy reads, which
/// can crash the engine. Implementations own exactly one engine lifecycle
/// per [start].
abstract class ServerProbeEngine {
  /// Starts an engine with [config] (already probe-shaped).
  Future<void> start(String config);

  /// Stops the engine and releases its config/working files.
  Future<void> stop();

  /// Whether the engine still owns a live process/service. The runner uses
  /// this to fail fast when a probe engine dies during readiness polling.
  bool get isRunning;
}

/// Desktop probe engine: spawns a normal sing-box subprocess from a private
/// temporary config/work directory. No elevation is ever requested because
/// the probe config has no tun inbound.
class DesktopServerProbeEngine implements ServerProbeEngine {
  DesktopServerProbeEngine({required this.binaryPath, this.onLog});

  final String binaryPath;
  final void Function(String line)? onLog;

  SingboxProcess? _process;
  Directory? _directory;

  @override
  bool get isRunning => _process?.isRunning ?? false;

  @override
  Future<void> start(String config) async {
    final Directory directory = await Directory.systemTemp.createTemp(
      'ghost-probe-',
    );
    _directory = directory;
    final File configFile = File(
      '${directory.path}${Platform.pathSeparator}probe.json',
    );
    await configFile.writeAsString(config, flush: true);
    final SingboxProcess process = SingboxProcess(
      binaryPath: binaryPath,
      configPath: configFile.path,
      workDir: directory.path,
      onLog: onLog ?? (String _) {},
    );
    _process = process;
    await process.start();
  }

  @override
  Future<void> stop() async {
    final SingboxProcess? process = _process;
    _process = null;
    if (process != null) {
      try {
        await process.stop();
      } catch (_) {
        // Best-effort teardown: the process may already be gone.
      }
    }
    final Directory? directory = _directory;
    _directory = null;
    if (directory != null) {
      try {
        await directory.delete(recursive: true);
      } catch (_) {
        // A locked temp file must never mask the probe result.
      }
    }
  }
}

/// Android probe engine: hosts the probe config through the existing
/// foreground VpnService bridge in PROXY mode. `useTun: false` means no VPN
/// consent dialog and no tun interface; only the Clash API is available.
class AndroidServerProbeEngine implements ServerProbeEngine {
  AndroidServerProbeEngine({required this.bridge});

  final VpnBridge bridge;
  bool _started = false;

  @override
  bool get isRunning => _started;

  @override
  Future<void> start(String config) async {
    _started = true;
    try {
      await bridge.start(config, debugLog: false, useTun: false);
    } catch (_) {
      _started = false;
      try {
        await bridge.stop();
      } catch (_) {
        // The original start error is the useful one.
      }
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    if (!_started) {
      return;
    }
    _started = false;
    await bridge.stop();
  }
}

/// Executes one offline delay-test session over a subscription's servers.
///
/// Lifecycle: choose a free loopback port + one-use secret, build the probe
/// config, start [ServerProbeEngine], poll `/version`, measure every tag
/// with a bounded worker pool, then always stop the engine. [cancel] bumps
/// an internal generation, closes the API client and awaits the same cleanup,
/// so a connect that starts mid-probe never races the probe's engine/service.
class ServerProbeRunner {
  ServerProbeRunner({
    required this.engineFactory,
    ClashApiClient Function(String baseUrl, String? secret)? clientFactory,
    this.readinessTimeout = const Duration(seconds: 15),
    this.concurrency = 6,
    this.qwdttDeviceID,
  }) : clientFactory = clientFactory ?? _defaultClientFactory;

  /// Creates a platform-appropriate engine for one probe session.
  final ServerProbeEngine Function() engineFactory;

  /// Builds the Clash client for the probe's private local port. Injectable
  /// so tests can answer `/version` and `/delay` without HTTP.
  final ClashApiClient Function(String baseUrl, String? secret) clientFactory;

  final Duration readinessTimeout;
  final int concurrency;

  /// Resolves the install-wide qWDTT device id written into probe configs, so
  /// a probe cannot bind a qWDTT password to a different random device than
  /// the real tunnel. Null leaves the profile's value (or sing-box's random
  /// fallback) untouched.
  final String Function()? qwdttDeviceID;

  bool _busy = false;
  int _generation = 0;
  ServerProbeEngine? _engine;
  ClashApiClient? _client;
  Future<void>? _runFuture;

  bool get isProbing => _busy;

  /// Measures [servers] of [profile] through a temporary engine.
  ///
  /// [onResult] is invoked per tag as each measurement completes, so rows
  /// stream results instead of waiting for the slowest server. Engine/startup
  /// failures are thrown to the caller; per-server failures are reported as
  /// a failed [DelayResult], exactly like the connected path.
  Future<void> run({
    required Profile profile,
    required List<ProfileServer> servers,
    required String delayTestUrl,
    required void Function(String tag, DelayResult result) onResult,
  }) {
    if (_busy) {
      return Future<void>.error(
        StateError('A server test is already running.'),
      );
    }
    if (servers.isEmpty) {
      return Future<void>.value();
    }
    final Future<void> future = _run(
      profile: profile,
      servers: servers,
      delayTestUrl: delayTestUrl,
      onResult: onResult,
    );
    _runFuture = future;
    return future.whenComplete(() {
      if (identical(_runFuture, future)) {
        _runFuture = null;
      }
    });
  }

  /// Cancels the active probe and waits until its engine is stopped.
  Future<void> cancel() async {
    if (!_busy) {
      return;
    }
    _generation++;
    final ClashApiClient? client = _client;
    _client = null;
    await client?.close();
    final Future<void>? run = _runFuture;
    if (run != null) {
      try {
        await run;
      } catch (_) {
        // Cancellation intentionally discards the in-flight result/error.
      }
    }
    _busy = false;
  }

  Future<void> _run({
    required Profile profile,
    required List<ProfileServer> servers,
    required String delayTestUrl,
    required void Function(String tag, DelayResult result) onResult,
  }) async {
    final int generation = ++_generation;
    _busy = true;
    try {
      final int port = await _freeLoopbackPort();
      if (generation != _generation) {
        return;
      }
      final String secret = _probeSecret();
      final String config = buildServerProbeConfig(
        profile,
        apiPort: port,
        apiSecret: secret,
        qwdttDeviceID: qwdttDeviceID?.call() ?? '',
      );
      final ServerProbeEngine engine = engineFactory();
      _engine = engine;
      await engine.start(config);
      if (generation != _generation) {
        return;
      }

      final ClashApiClient client = clientFactory(
        'http://127.0.0.1:$port',
        secret,
      );
      _client = client;
      await _awaitReady(client, engine, generation);
      if (generation != _generation) {
        return;
      }

      final int workers = servers.length < concurrency
          ? servers.length
          : concurrency;
      // Limiter wrappers cannot be delay-tested directly (see
      // [delayProbeTagForServer]); probe the first testable hop of each
      // wrapper's chain but report the result under the row's own tag. The
      // persisted selection is applied first so the chain matches the probe
      // engine's config.
      final Map<String, String?> probeTags = delayProbeTagsForServers(
        ensureSelectedServer(
          profile.rawConfig,
          selectedServer: profile.selectedServer,
        ),
        servers.map((ProfileServer server) => server.tag),
      );
      await Future.wait(<Future<void>>[
        for (int offset = 0; offset < workers; offset++)
          _measureQueue(
            servers,
            offset,
            client,
            delayTestUrl,
            generation,
            onResult,
            probeTags,
          ),
      ]);
    } finally {
      await _cleanup();
      if (generation == _generation) {
        _busy = false;
      }
    }
  }

  Future<void> _awaitReady(
    ClashApiClient client,
    ServerProbeEngine engine,
    int generation,
  ) async {
    const Duration interval = Duration(milliseconds: 100);
    final DateTime deadline = DateTime.now().add(readinessTimeout);
    Object? lastError;
    while (true) {
      if (generation != _generation) {
        return;
      }
      if (!engine.isRunning) {
        throw StateError(
          'The probe engine exited before its Clash API became ready.',
        );
      }
      try {
        await client.getVersion();
        return;
      } catch (error) {
        lastError = error;
      }
      if (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(interval);
      } else {
        throw TimeoutException(
          'The probe Clash API did not answer /version within '
          '${readinessTimeout.inSeconds}s (last error: $lastError).',
        );
      }
    }
  }

  Future<void> _measureQueue(
    List<ProfileServer> queue,
    int offset,
    ClashApiClient client,
    String delayTestUrl,
    int generation,
    void Function(String tag, DelayResult result) onResult,
    Map<String, String?> probeTags,
  ) async {
    for (int index = offset; index < queue.length; index += concurrency) {
      if (generation != _generation) {
        return;
      }
      final String tag = queue[index].tag;
      final String? probeTag = probeTags[tag];
      try {
        final DelayResult result = probeTag == null
            ? _untestableDelay
            : await client.getProxyDelay(probeTag, url: delayTestUrl);
        if (generation != _generation) {
          return;
        }
        onResult(tag, result);
      } on Exception catch (error) {
        if (generation != _generation) {
          return;
        }
        onResult(tag, DelayResult(success: false, message: '$error'));
      }
    }
  }

  Future<void> _cleanup() async {
    final ClashApiClient? client = _client;
    _client = null;
    await client?.close();
    final ServerProbeEngine? engine = _engine;
    _engine = null;
    if (engine != null) {
      try {
        await engine.stop();
      } catch (_) {
        // Teardown is best-effort; the original probe error is preserved.
      }
    }
  }

  Future<int> _freeLoopbackPort() async {
    final ServerSocket socket = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = socket.port;
    await socket.close();
    return port;
  }

  String _probeSecret() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(
      16,
      (int _) => random.nextInt(256),
      growable: false,
    );
    return base64UrlEncode(bytes);
  }

  static ClashApiClient _defaultClientFactory(String baseUrl, String? secret) {
    return ClashApiClient(baseUrl: baseUrl, secret: secret);
  }
}
