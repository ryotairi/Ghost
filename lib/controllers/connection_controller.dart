// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../backend/app_settings.dart';
import '../backend/clash_api_client.dart';
import '../backend/config_merge.dart';
import '../backend/connection_mode.dart';
import '../backend/linux_elevation.dart';
import '../backend/platform_capabilities.dart';
import '../backend/profile_config_trust.dart';
import '../backend/profile_store.dart';
import '../backend/server_probe_runner.dart';
import '../backend/server_selection.dart';
import '../backend/singbox_process.dart';
import '../backend/vpn_service_bridge.dart';
import '../backend/windows_privileges.dart';
import 'logs_controller.dart';
import 'profiles_controller.dart';
import 'settings_controller.dart';

enum ConnectionStatus { disconnected, connecting, connected }

/// Resolves the sing-box executable path, or null when none was found.
typedef SingboxBinaryResolver = String? Function();

/// Chooses whether connect/stop drive the platform VPN bridge (Android) or
/// the desktop sing-box subprocess. Injectable so tests can force a branch.
typedef VpnChannelPredicate = bool Function();

/// Resolves the stable, install-wide qWDTT device id. qWDTT binds a
/// connection password to the first device id the server sees, so both the
/// real tunnel and offline probe configs must present the same value.
typedef QwdttDeviceIDResolver = String Function()?;

/// Default branch: Android drives the tunnel through the `ghost_proxy/vpn`
/// MethodChannel; desktop platforms spawn the sing-box binary.
bool defaultUseVpnChannel() => Platform.isAndroid;

/// Central connection manager: launches the sing-box subprocess with the
/// active profile's config, waits for the Clash API to come up, and exposes
/// live traffic, totals, and uptime to the UI.
class ConnectionController extends ChangeNotifier {
  ConnectionController({
    required this._profiles,
    required this._settings,
    required this._logs,
    this.singboxBinaryResolver = defaultSingboxBinaryPath,
    this.useVpnChannel = defaultUseVpnChannel,
    VpnBridge? vpnBridge,
    PlatformCapabilities? capabilities,
    this.linuxElevation = const LinuxElevationService(),
    this.linuxCleanup = const LinuxSingboxCleanup(),
    this.windowsPrivileges = const WindowsPrivileges(),
    this.apiReadinessTimeout = const Duration(seconds: 15),
    this.vpnStatusPollInterval = const Duration(seconds: 2),
    this.qwdttDeviceID,
  }) : _vpnBridgeOverride = vpnBridge,
       capabilities = capabilities ?? PlatformCapabilities.current {
    // Drain the native libbox log stream from app startup (not only after
    // Connect): early setup lines - config parse, inbound/tun, DNS - are the
    // ones that matter when a tunnel never comes up. Lines emitted before
    // this listener attaches are replayed by the native ring buffer on
    // listen. Off Android [VpnBridge.logStream] is an empty stream. Errors
    // do not cancel the subscription: [onError] reports the error and
    // re-subscribes after a short delay so one platform hiccup (activity or
    // engine teardown, channel error) cannot leave the Logs page blind
    // until app restart.
    _vpnLogSub = _subscribeVpnLogStream();
    // While the VPN bridge owns the tunnel, the platform-side status push is
    // the only signal a tunnel died WITHOUT a local process exit (revoke,
    // system kill, libbox serviceStop): subscribe eagerly so such a drop is
    // handled whenever it arrives, and survives stop()/teardown (only
    // dispose() cancels it). Off the VPN channel the bridge's empty status
    // stream makes the subscription a no-op.
    if (useVpnChannel()) {
      _vpnStatusSub = _subscribeVpnStatusStream();
    }
    // Auto-apply profile switches: an active-profile change while the
    // tunnel is connecting/connected must restart it so the engine picks
    // up the new config (see [_onProfilesChanged]).
    _profiles.addListener(_onProfilesChanged);
    _probeRunner = ServerProbeRunner(
      engineFactory: _createProbeEngine,
      readinessTimeout: apiReadinessTimeout,
      qwdttDeviceID: qwdttDeviceID,
    );
    // Reconciliation covers the opposite desync: the Android foreground
    // service keeps running across an engine restart, so this fresh
    // controller may start from 'disconnected' over a native tunnel that is
    // actually connected and must be ADOPTED instead of started.
    // Fire-and-forget: the method itself no-ops unless the VPN branch is
    // active and this controller is still disconnected.
    unawaited(reconcileVpnStatus());
  }

  final ProfilesController _profiles;
  final SettingsController _settings;
  final LogsController _logs;

  /// Resolver used at start-up to locate the sing-box binary.
  final SingboxBinaryResolver singboxBinaryResolver;

  /// Returns true when connect/stop must go through the platform VPN
  /// bridge (Android) instead of the desktop sing-box subprocess.
  final VpnChannelPredicate useVpnChannel;

  /// Platform capabilities that select the connection shaping (TUN vs proxy)
  /// and the Linux TUN hints. Injectable so tests can force a platform.
  final PlatformCapabilities capabilities;

  /// Resolves how Linux TUN mode spawns sing-box (direct / sudo). Injectable
  /// so tests can script `id`/`getcap`/`sudo` answers.
  final LinuxElevationService linuxElevation;

  /// Stops orphaned sing-box processes from an earlier Linux app run before
  /// a new one is spawned. Injectable for tests.
  final LinuxSingboxCleanup linuxCleanup;

  /// Administrator check for Windows TUN mode. Injectable for tests.
  final WindowsPrivileges windowsPrivileges;

  /// Resolves the stable qWDTT device id for both live connections and
  /// probe engines; null leaves sing-box's random per-process fallback.
  final QwdttDeviceIDResolver qwdttDeviceID;

  /// Password prompt used when Linux TUN mode needs sudo without cached
  /// credentials. Wired by the UI shell (see `GhostShell`); returning null
  /// cancels the connect, because TUN cannot start without root.
  LinuxPasswordPrompt? linuxPasswordPrompt;

  /// Test-injected bridge; null means "create the platform bridge lazily
  /// on Android".
  final VpnBridge? _vpnBridgeOverride;

  /// Bridge used for VPN-channel connects, created on first use.
  VpnBridge? _vpnBridge;

  /// Returns the injected [VpnBridge], or the Android platform bridge.
  /// Throws [UnsupportedError] when no override exists off Android.
  VpnBridge get vpnBridge {
    final VpnBridge? override = _vpnBridgeOverride;
    if (override != null) {
      return override;
    }
    return _vpnBridge ??= const VpnServiceBridge();
  }

  /// How long start() waits for `GET /version` to succeed.
  final Duration apiReadinessTimeout;

  /// How often the Android branch polls the bridge for the `connected`
  /// status while connecting.
  final Duration vpnStatusPollInterval;

  ConnectionStatus _status = ConnectionStatus.disconnected;
  String? _error;
  DateTime? _startedAt;
  int _upRate = 0;
  int _downRate = 0;
  int _uploadTotal = 0;
  int _downloadTotal = 0;
  int _connectionCount = 0;

  Timer? _uptimeTimer;
  Timer? _pollTimer;
  StreamSubscription<ClashTraffic>? _trafficSub;
  SingboxProcess? _process;
  ClashApiClient? _client;
  late final ServerProbeRunner _probeRunner;
  StreamSubscription<String>? _vpnLogSub;

  /// Native tunnel status subscription (Android): the tunnel-death signal.
  /// It must survive stop()/_teardown - future drops are heard only through
  /// this subscription - and is therefore cancelled only in dispose().
  StreamSubscription<String>? _vpnStatusSub;

  /// True while a log-stream re-subscribe is queued after an error; guards
  /// against stacking multiple reconnect timers when errors repeat.
  bool _vpnLogReconnectQueued = false;

  /// Incremented on every start/stop/unexpected-exit. In-flight async work
  /// captured the value and aborts when it no longer matches.
  int _generation = 0;
  bool _disposed = false;

  /// True while the current connection attempt is owned by the VPN bridge
  /// and the bridge `stop()` still has to be called during teardown.
  bool _vpnStoppedHere = false;

  /// True while a LOCAL tunnel teardown is in progress (user [stop], an
  /// active-profile restart, or a platform-drop teardown already being
  /// handled). The native stop handler posts its `stopping`/`disconnected`
  /// status events on the platform main thread, so they trail the
  /// MethodChannel stop reply and can arrive after a follow-up start() has
  /// already flipped [_status] back to connecting/connected. Native
  /// `disconnected` pushes landing in this window are echoes of that
  /// teardown, not new drops, and must not trigger drop handling.
  bool _tunnelTeardownInFlight = false;

  /// Profile the running tunnel was started with; cleared when the tunnel
  /// goes down. [_onProfilesChanged] compares this against the CURRENT
  /// [ProfilesController.activeProfileId] to detect an active-profile
  /// change while the tunnel is connecting/connected.
  String? _activeProfileIdInUse;

  ConnectionStatus get status => _status;

  String? get error => _error;

  /// Whether the user pressed connect (or a connection is being established).
  bool get isBusy => _status != ConnectionStatus.disconnected;

  /// Elapsed time since the connection became active, or null.
  Duration? get uptime =>
      _startedAt == null ? null : DateTime.now().difference(_startedAt!);

  /// Live upload rate in bytes/s from the Clash `WS /traffic` stream.
  int get upRate => _upRate;

  /// Live download rate in bytes/s from the Clash `WS /traffic` stream.
  int get downRate => _downRate;

  /// Cumulative upload bytes reported by `GET /connections`.
  int get uploadTotal => _uploadTotal;

  /// Cumulative download bytes reported by `GET /connections`.
  int get downloadTotal => _downloadTotal;

  /// Number of currently tracked connections from the last totals poll.
  int get connectionCount => _connectionCount;

  /// Client bound to the running sing-box, or null while disconnected.
  /// Pages (groups, connections) use this for their own API calls.
  ClashApiClient? get client => _client;

  /// True while an OFFLINE subscription server test owns a temporary probe
  /// engine. The connection status stays `disconnected` throughout.
  bool get isProbing => _probeRunner.isProbing;

  /// Creates the platform engine for one offline probe. Desktop uses a
  /// private sing-box subprocess (no tun, no elevation); Android hosts the
  /// probe config through the existing bridge in proxy mode (no VPN consent).
  ServerProbeEngine _createProbeEngine() {
    if (useVpnChannel()) {
      return AndroidServerProbeEngine(bridge: vpnBridge);
    }
    final String? binaryPath = singboxBinaryResolver();
    if (binaryPath == null) {
      throw StateError(
        'sing-box binary not found. Run tool/build_singbox_desktop.sh and '
        'place the binary under assets/singbox/, or next to the app '
        'executable.',
      );
    }
    return DesktopServerProbeEngine(
      binaryPath: binaryPath,
      onLog: (String line) {
        _logs.append(type: kGhostProcessLogType, payload: line);
      },
    );
  }

  Profile? get activeProfile => _profiles.activeProfile;

  AppSettings get settings => _settings.settings;

  /// The connection mode the next connect will use: the persisted setting
  /// normalized against [capabilities] (platforms without a tun path always
  /// run proxy mode).
  ConnectionMode get connectionMode =>
      capabilities.effectiveMode(_settings.settings.mode);

  /// Whether the next connect captures traffic through a tun inbound.
  /// False in proxy mode (and on platforms without tun support): only the
  /// local proxy inbounds run.
  bool get usesTun => connectionMode == ConnectionMode.tun;

  // Connection lifecycle -------------------------------------------------

  /// Measures a subscription's servers through a temporary, isolated
  /// sing-box engine while the app itself is disconnected.
  ///
  /// The engine runs in proxy mode with no inbounds (see
  /// [ServerProbeRunner]); results stream through [onResult] exactly like
  /// the connected path. The caller is responsible for its own in-flight
  /// markers and for clearing them in a `finally`. Throws when the tunnel
  /// is not disconnected or another probe is already running.
  Future<void> probeSubscriptionServers(
    Profile profile,
    List<ProfileServer> servers, {
    required String delayTestUrl,
    required void Function(String tag, DelayResult result) onResult,
  }) async {
    if (_disposed) {
      return;
    }
    if (_status != ConnectionStatus.disconnected) {
      throw StateError('Disconnect the tunnel before testing servers.');
    }
    final Future<void> run = _probeRunner.run(
      profile: profile,
      servers: servers,
      delayTestUrl: delayTestUrl,
      onResult: onResult,
    );
    _notifySafely();
    try {
      await run;
    } finally {
      _notifySafely();
    }
  }

  /// Cancels an offline server probe and waits for its engine to stop.
  Future<void> cancelServerProbe() async {
    await _probeRunner.cancel();
    _notifySafely();
  }

  /// Brings the tunnel up: writes the active profile config to disk, spawns
  /// sing-box, polls `GET /version` until the Clash API is ready, and starts
  /// the traffic/uptime timers. A no-op unless disconnected.
  Future<void> start() async {
    // A probe engine and the real tunnel cannot share the platform service
    // or the app's engine resources: let the probe finish its cleanup before
    // the connect path starts.
    if (_probeRunner.isProbing) {
      await _probeRunner.cancel();
    }
    if (_status != ConnectionStatus.disconnected) {
      return;
    }
    final Profile? profile = _profiles.activeProfile;
    if (profile == null) {
      _error = 'No active profile. Add a profile and set it active first.';
      notifyListeners();
      return;
    }
    // Stamp which profile this run launched with: _onProfilesChanged
    // detects a later active-profile change against this id.
    _activeProfileIdInUse = profile.id;
    final int generation = ++_generation;
    _error = null;
    _status = ConnectionStatus.connecting;
    _upRate = 0;
    _downRate = 0;
    notifyListeners();

    if (useVpnChannel()) {
      await _startViaVpnBridge(profile, generation);
      return;
    }

    final String? binaryPath = singboxBinaryResolver();
    if (binaryPath == null) {
      await _fail(
        generation,
        'sing-box binary not found. Run tool/build_singbox_desktop.sh and '
        'place the binary under assets/singbox/, or next to the app '
        'executable.',
      );
      return;
    }

    try {
      final String configPath = await _writeActiveConfig(profile);
      _logs.append(
        type: 'info',
        payload: 'starting sing-box ($binaryPath) with $configPath',
      );
      if (generation != _generation) {
        return; // Stopped while preparing; stop() already cleaned up.
      }
      final String workDir = await defaultWorkDirectory();
      if (generation != _generation) {
        return;
      }
      // Linux TUN needs root (or CAP_NET_ADMIN on the binary): resolve how
      // sing-box must be spawned. When sudo has no cached credentials the
      // user's password is requested through [linuxPasswordPrompt]; a
      // cancelled prompt throws and NOTHING is spawned.
      LinuxElevationPlan? elevation;
      if (capabilities.isLinux && usesTun) {
        elevation = await linuxElevation.plan(
          binaryPath: binaryPath,
          passwordPrompt: _requestLinuxPassword,
        );
        if (generation != _generation) {
          return;
        }
        _logs.append(
          type: 'info',
          payload: 'Linux TUN privileges: ${elevation.reason}',
        );
      }
      // Kill an orphaned sing-box from a previous app run BEFORE spawning a
      // new one. Otherwise the old process can keep the Clash API port alive
      // without a tun interface, and the readiness poll below would happily
      // adopt that stale API while the new (elevated) engine never starts.
      if (capabilities.isLinux) {
        final List<int> stale = await linuxCleanup.stopStale(
          configPath: configPath,
          elevation: elevation,
        );
        if (generation != _generation) {
          return;
        }
        if (stale.isNotEmpty) {
          _logs.append(
            type: 'info',
            payload: 'stopped stale sing-box processes: ${stale.join(', ')}',
          );
          await _waitForStaleClashApi();
          if (generation != _generation) {
            return;
          }
        }
      }
      // Windows TUN likewise needs privileges, but the elevation boundary is
      // the Ghost process itself: sing-box is spawned directly only after an
      // administrator check. Proxy mode never reaches this check.
      if (capabilities.isWindows && usesTun) {
        await windowsPrivileges.ensureAdministrator();
        if (generation != _generation) {
          return;
        }
        _logs.append(
          type: 'info',
          payload: 'Windows TUN privileges: running as administrator',
        );
      }
      final SingboxProcess process = SingboxProcess(
        binaryPath: binaryPath,
        configPath: configPath,
        // Keep an elevated engine's cache/state out of the unprivileged
        // workDir: a root-owned cache.db would otherwise break a later
        // direct (proxy-mode or CAP_NET_ADMIN) start.
        workDir: elevation?.elevated == true ? '$workDir-root' : workDir,
        onLog: _logs.appendProcessLine,
        onExit: _handleProcessExit,
        launcherExecutable: elevation?.executable,
        launcherArguments: elevation?.arguments ?? const <String>[],
        stdinSecret: elevation?.stdinSecret,
      );
      _process = process;
      await process.start();
      if (generation != _generation) {
        return;
      }

      final AppSettings appSettings = _settings.settings;
      final String secret = appSettings.clashSecret;
      final ClashApiClient client = ClashApiClient(
        baseUrl: appSettings.clashApiUrl,
        secret: secret.isEmpty ? null : secret,
      );
      await _pollUntilReady(client, generation);
      if (generation != _generation) {
        await client.close();
        return;
      }

      // Startup reconciliation: the running engine may have loaded the
      // selector's PREVIOUS selection from sing-box's cache_file even
      // though the merged config's `default` already names the profile's
      // explicit pick - cache wins over default on the engine side. Reapply
      // the persisted selection through the Clash API so live selector
      // state AND the cache_file agree with the pre-start choice. The
      // default injection above stays as the no-cache/fallback behavior.
      await _applySelectedServer(client);
      if (generation != _generation) {
        // A stop() raced the reconciliation; stop() already cleaned up.
        await client.close();
        return;
      }

      _client = client;
      _logs.attachClient(client, level: appSettings.logLevel);
      _trafficSub = client.streamTraffic().listen(
        (ClashTraffic traffic) {
          _upRate = traffic.up;
          _downRate = traffic.down;
          _notifySafely();
        },
        onError: (Object error) {
          _logs.append(type: 'error', payload: 'traffic stream error: $error');
          unawaited(_trafficSub?.cancel());
          _trafficSub = null;
        },
      );
      _status = ConnectionStatus.connected;
      _startedAt = DateTime.now();
      _uptimeTimer = Timer.periodic(
        const Duration(seconds: 1),
        (Timer _) => _notifySafely(),
      );
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (Timer _) => unawaited(_pollTotals()),
      );
      _logs.append(
        type: 'info',
        payload: 'sing-box ready - Clash API at ${appSettings.clashApiUrl}',
      );
      _notifySafely();
    } catch (error) {
      await _fail(generation, _withTunHint('$error'));
    }
  }

  /// Tears the tunnel down and returns to the disconnected state.
  Future<void> stop() async {
    if (_status == ConnectionStatus.disconnected) {
      return;
    }
    // Mark the local teardown before anything async can observe it: the
    // native stop handler posts `disconnected` asynchronously (platform
    // main thread), so that echo - and echoes of any start() that follows
    // immediately (active-profile restart) - must be recognized as OURS.
    _tunnelTeardownInFlight = true;
    try {
      _generation++;
      await _teardown();
      if (_disposed) {
        return;
      }
      _status = ConnectionStatus.disconnected;
      _activeProfileIdInUse = null;
      _startedAt = null;
      _error = null;
      _resetCounters();
      notifyListeners();
    } finally {
      _tunnelTeardownInFlight = false;
    }
  }

  // Internals -----------------------------------------------------------

  /// Appends the Linux TUN permission hint to [message] when a desktop
  /// connect failed in tun mode on Linux.
  ///
  /// Creating a tun interface and installing routes needs CAP_NET_ADMIN,
  /// which a regular user process does not have. The hint names the exact
  /// one-time command that grants the capability to the binary, so the
  /// Logs page/error card carries the fix instead of a bare
  /// "operation not permitted".
  String _withTunHint(String message) {
    if (!capabilities.isLinux || !usesTun) {
      return message;
    }
    final String binary = singboxBinaryResolver() ?? 'sing-box';
    return '$message\n'
        'TUN mode on Linux needs root: allow the sudo prompt when '
        'connecting, run the app as root, or grant the binary CAP_NET_ADMIN '
        'once (sudo setcap cap_net_admin,cap_net_raw+ep $binary).';
  }

  /// Invokes the UI-wired [linuxPasswordPrompt]; a missing prompt behaves
  /// like a cancellation (null), so a Linux TUN connect without any UI
  /// wiring fails with the elevation error instead of hanging on sudo.
  Future<String?> _requestLinuxPassword() {
    final LinuxPasswordPrompt? prompt = linuxPasswordPrompt;
    if (prompt == null) {
      return Future<String?>.value();
    }
    return prompt();
  }

  Future<void> _fail(int generation, String message) async {
    if (generation != _generation) {
      return; // A newer start/stop superseded this attempt.
    }
    _error = message;
    _logs.append(type: 'error', payload: message);
    await _teardown();
    if (_disposed) {
      return;
    }
    _status = ConnectionStatus.disconnected;
    _activeProfileIdInUse = null;
    _startedAt = null;
    _resetCounters();
    notifyListeners();
  }

  Future<void> _teardown() async {
    _uptimeTimer?.cancel();
    _uptimeTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _trafficSub?.cancel();
    _trafficSub = null;
    _logs.detachClient();
    final ClashApiClient? client = _client;
    _client = null;
    client?.close();
    final SingboxProcess? process = _process;
    _process = null;
    if (process != null) {
      try {
        await process.stop();
      } catch (error) {
        _logs.append(type: 'error', payload: 'failed to stop sing-box: $error');
      }
    }
    if (_vpnStoppedHere) {
      _vpnStoppedHere = false;
      await _stopVpnBridge();
    }
  }

  /// Platform-side tunnel status push (Android only): a native
  /// 'disconnected' while this controller still believes the tunnel is
  /// connected may mean the service died on its own (revoke, system kill,
  /// libbox serviceStop) - run the same teardown [_handleUnexpectedExit]
  /// does for the desktop process. But the stream carries no session
  /// identity and the platform posts its status events asynchronously, so
  /// the push can also trail a LOCAL teardown (see
  /// [_tunnelTeardownInFlight]) or land on an already-restarted tunnel -
  /// those echoes are ignored, and the live-tunnel case is confirmed
  /// against the platform status mirror in [_confirmNativeTunnelDrop].
  /// During 'connecting' the connect poll ([_awaitVpnConnected]) polls the
  /// same mirror and is the sole judge of drops, so a push must not
  /// preempt it either.
  void _handleNativeVpnStatus(String status) {
    if (status != VpnStatus.disconnected) {
      return;
    }
    if (_tunnelTeardownInFlight) {
      // Echo of our own stop/teardown, still in flight.
      return;
    }
    if (_status != ConnectionStatus.connected) {
      // A user stop already handled the tunnel, and during 'connecting'
      // the connect poll is the authoritative drop detector: this event
      // is not a live-tunnel drop.
      return;
    }
    unawaited(_confirmNativeTunnelDrop());
  }

  /// Confirms a suspicious native 'disconnected' push against the
  /// authoritative platform status mirror before treating it as a tunnel
  /// death. The status stream has no session identity, so the mirror is
  /// the only way to tell a delayed echo of an earlier stop (the platform
  /// posts its status events asynchronously; the echo can arrive after a
  /// start() re-attached, e.g. an active-profile restart) from a real
  /// death of the CURRENT tunnel.
  Future<void> _confirmNativeTunnelDrop() async {
    String status;
    try {
      status = await vpnBridge.status();
    } catch (_) {
      // Channel already gone (engine torn down mid-handshake): the push
      // cannot be an echo of a newer tunnel, so preserve the old
      // assume-dead semantics.
      status = VpnStatus.disconnected;
    }
    if (_disposed ||
        _tunnelTeardownInFlight ||
        _status != ConnectionStatus.connected) {
      // A local stop/restart owns the state machine now; the push is its
      // echo.
      return;
    }
    if (status != VpnStatus.disconnected) {
      // Stale echo: the mirror already reflects a newer tunnel
      // ('connecting'/'connected'), so there is no drop to handle.
      return;
    }
    await _handleNativeTunnelDrop();
  }

  /// Teardown for a platform-reported tunnel death, shaped like
  /// [_handleUnexpectedExit]: bump the generation so in-flight
  /// start/connect-poll work aborts, log, tear down, and end disconnected
  /// with the drop as the surfaced error.
  Future<void> _handleNativeTunnelDrop() async {
    // The teardown below stops the platform tunnel, which makes the native
    // side post another `disconnected` pair asynchronously; that echo lands
    // while [_status] is still 'connected' and must not re-enter this
    // handler as a second drop.
    _tunnelTeardownInFlight = true;
    try {
      _generation++;
      _logs.append(
        type: 'error',
        payload: 'VPN tunnel stopped on the platform side',
      );
      await _teardown();
      if (_disposed) {
        return;
      }
      _status = ConnectionStatus.disconnected;
      _activeProfileIdInUse = null;
      _startedAt = null;
      _error = 'VPN tunnel stopped on the platform side';
      _resetCounters();
      notifyListeners();
    } finally {
      _tunnelTeardownInFlight = false;
    }
  }

  /// Adopts a platform tunnel that outlived this controller (the Android
  /// foreground service keeps running across an engine restart): when the
  /// native side reports an already-connected tunnel while this fresh
  /// controller starts from 'disconnected', move straight to connected.
  Future<void> reconcileVpnStatus() async {
    if (!useVpnChannel() || _status != ConnectionStatus.disconnected) {
      return;
    }
    final String status;
    try {
      status = await vpnBridge.status();
    } catch (_) {
      // Channel not up yet (or the engine died mid-handshake): nothing to
      // adopt, and the failure must never surface to the user. The status
      // push subscription keeps working regardless.
      return;
    }
    // Re-check after the await: a user start() racing this query owns the
    // state machine from here on.
    if (_status != ConnectionStatus.disconnected ||
        status != VpnStatus.connected) {
      return;
    }
    final int generation = ++_generation;
    // The adopted tunnel is THIS controller's to stop: stop() must reach
    // the bridge exactly like after a regular connect.
    _vpnStoppedHere = true;
    _status = ConnectionStatus.connected;
    // The adopted tunnel predates this controller, so the profile it was
    // started with is unknowable; stamp the CURRENTLY active id as the
    // best-known "in use" value. Without it, any profile mutation would
    // compare against null in [_onProfilesChanged] and bounce an adopted
    // tunnel even though the active profile did not change.
    _activeProfileIdInUse = _profiles.activeProfileId;
    _startedAt = DateTime.now();
    _uptimeTimer = Timer.periodic(
      const Duration(seconds: 1),
      (Timer _) => _notifySafely(),
    );
    // Same fire-and-forget attach as _startViaVpnBridge: the tunnel is
    // already up, a silent Clash API must never fail the adoption.
    unawaited(_attachClashApi(generation));
    _logs.append(
      type: 'info',
      payload: 'adopted an already-running VPN tunnel',
    );
    notifyListeners();
  }

  /// Profiles-list listener (auto-apply): when the ACTIVE profile changes
  /// while a tunnel is connecting/connected, the running engine still
  /// serves the OLD profile's config - restart the tunnel on the new
  /// active profile so routing/groups actually switch. Renames and other
  /// profile updates keep the same id and are ignored.
  void _onProfilesChanged() {
    if (_status == ConnectionStatus.disconnected) {
      return; // Next manual start() picks the new profile up anyway.
    }
    if (_profiles.activeProfileId == _activeProfileIdInUse) {
      return; // Same profile (or none -> none): nothing to reapply.
    }
    unawaited(_restartForActiveProfileChange());
  }

  /// Stops the current tunnel and starts it again on the now-active
  /// profile (launched fire-and-forget by [_onProfilesChanged], which has
  /// already compared the ids). Runs from the connecting state too: the
  /// [stop] bumps the generation so the aborted attempt's in-flight work
  /// gives up, and the fresh [start] launches the new profile from a clean
  /// disconnected state. Leaves the tunnel down when disposal raced the
  /// restart or when the profile list no longer names an active profile
  /// (the next manual start() surfaces the usual error).
  Future<void> _restartForActiveProfileChange() async {
    final String? activeId = _profiles.activeProfileId;
    _logs.append(
      type: 'info',
      payload: 'active profile changed; restarting the tunnel',
    );
    await stop();
    if (_disposed || activeId == null) {
      return; // Profile list is empty now; leave the tunnel down.
    }
    await start();
  }

  // Android VPN bridge path ------------------------------------------------

  /// (Re)subscribes to the native `ghost_proxy/logevents` stream. Extracted
  /// so [_onVpnLogStreamError] can attach a fresh subscription without any
  /// interface change ([VpnBridge] stays untouched, test fakes included).
  StreamSubscription<String> _subscribeVpnLogStream() {
    final VpnBridge bridge = _vpnBridgeOverride ?? const VpnServiceBridge();
    return bridge.logStream.listen(
      _logs.appendProcessLine,
      onError: _onVpnLogStreamError,
      // Errors must not kill the subscription forever: a single platform
      // error used to leave the Logs page blind until app restart.
      cancelOnError: false,
    );
  }

  /// Reports one log-stream error and re-subscribes after a short delay:
  /// the old (likely broken) subscription is cancelled first, then a fresh
  /// one is attached, guarded against disposal and against stacking
  /// reconnects while several errors arrive in a burst.
  void _onVpnLogStreamError(Object error) {
    _logs.append(type: 'error', payload: 'VPN log stream error: $error');
    if (_disposed || _vpnLogReconnectQueued) {
      return;
    }
    _vpnLogReconnectQueued = true;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 2)).then<void>((_) {
        _vpnLogReconnectQueued = false;
        if (_disposed) {
          return;
        }
        final StreamSubscription<String>? stale = _vpnLogSub;
        _vpnLogSub = null;
        if (stale != null) {
          unawaited(stale.cancel());
        }
        _vpnLogSub = _subscribeVpnLogStream();
      }),
    );
  }

  /// (Re)subscribes to the native `ghost_proxy/statusevents` stream.
  /// Extracted so the constructor can attach it eagerly, resolving the
  /// bridge exactly like the [vpnBridge] getter does (the constructor
  /// parameter `vpnBridge` would shadow the getter inside the ctor body,
  /// and the getter is nullable there).
  StreamSubscription<String> _subscribeVpnStatusStream() {
    final VpnBridge bridge = _vpnBridgeOverride ?? const VpnServiceBridge();
    return bridge.statusStream.listen(_handleNativeVpnStatus);
  }

  /// Android connect: skips binary resolution and [SingboxProcess] entirely.
  /// The ACTIVE profile config is merged/normalized exactly like the desktop
  /// flow, but the resulting config string goes to the platform
  /// `ghost_proxy/vpn` channel instead of a spawned subprocess.
  Future<void> _startViaVpnBridge(Profile profile, int generation) async {
    try {
      final String config = _buildActiveConfig(profile);
      if (generation != _generation) {
        return; // Stopped while preparing; stop() already cleaned up.
      }
      _logs.append(
        type: 'info',
        payload: usesTun
            ? 'starting VPN service tunnel'
            : 'starting local proxy service (proxy mode)',
      );
      // Mark bridge ownership BEFORE the native start resolves: a stop()
      // racing the in-flight start must still tear the tunnel down.
      _vpnStoppedHere = true;
      // libbox's process debug flag mirrors the requested verbosity. It only
      // lands on libbox's first setup per process; the streamed log events
      // carried by [logStream] are leveled and always delivered.
      final bool debugLog = _settings.settings.logLevel == 'debug';
      // Proxy mode sends a config without a tun inbound: the native side
      // skips the VPN consent flow and the box only opens the local proxy
      // inbounds. TUN mode keeps the consent + openTun path.
      await vpnBridge.start(config, debugLog: debugLog, useTun: usesTun);
      if (generation != _generation) {
        // Stopped while the native side was starting; stop() already
        // asked the bridge to stop via _teardown.
        return;
      }
      _logs.append(type: 'info', payload: 'VPN service start accepted');
      await _awaitVpnConnected(generation);
      if (generation != _generation) {
        return;
      }
      _status = ConnectionStatus.connected;
      _startedAt = DateTime.now();
      _uptimeTimer = Timer.periodic(
        const Duration(seconds: 1),
        (Timer _) => _notifySafely(),
      );
      // The merged config carries `experimental.clash_api`, and libbox
      // starts that HTTP/WS surface with the box, so the Clash API is
      // reachable on the device loopback even though the tunnel itself is
      // driven by the VPN bridge. Attaching the client is fire-and-forget
      // and non-fatal: the connected transition must not wait on the API,
      // and a silent API must never fail the connect (the tunnel is
      // already up) - totals/rates simply stay at 0 and Groups/Connections
      // keep their "not connected" placeholders.
      unawaited(_attachClashApi(generation));
      _logs.append(
        type: 'info',
        payload: usesTun ? 'VPN tunnel connected' : 'proxy service connected',
      );
      _notifySafely();
    } on PlatformException catch (error) {
      await _fail(
        generation,
        error.message ?? '${error.code}: ${error.details}',
      );
    } catch (error) {
      await _fail(generation, '$error');
    }
  }

  /// Polls the bridge status under [apiReadinessTimeout] budget until it
  /// reports `connected`, waiting [vpnStatusPollInterval] between polls.
  Future<void> _awaitVpnConnected(int generation) async {
    final Duration interval = vpnStatusPollInterval;
    final DateTime deadline = DateTime.now().add(apiReadinessTimeout);
    while (true) {
      if (generation != _generation) {
        return;
      }
      final String status = await vpnBridge.status();
      if (generation != _generation) {
        return;
      }
      if (status == VpnStatus.connected) {
        return;
      }
      if (status == VpnStatus.disconnected) {
        throw StateError(
          'VPN tunnel dropped before it became ready '
          '(status: $status)',
        );
      }
      if (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(interval);
      } else {
        break;
      }
    }
    throw TimeoutException(
      'VPN tunnel did not report connected within '
      '${apiReadinessTimeout.inSeconds}s',
    );
  }

  /// Android-only Clash API attach: launched (not awaited) right after the
  /// VPN tunnel reports connected. The merged config carries
  /// `experimental.clash_api` and libbox starts that HTTP/WS surface with
  /// the box, so the Dart side only has to find it on the device loopback:
  /// a client identical to the desktop one is built from the app settings,
  /// then `/version` is polled at a 300ms interval with a hard 5s deadline
  /// (desktop's [_pollUntilReady] cannot be reused here because it
  /// requires a running [SingboxProcess], which the VPN path never has).
  ///
  /// Non-fatal by design: the tunnel is already up by the time this runs,
  /// so a silent Clash API must never fail the connect or flip the status
  /// back. On deadline/failure the client is closed, a 'warn' line records
  /// the last error and `_client` stays null (Groups/Connections keep
  /// their "not connected" placeholders); the method always returns
  /// normally. Every iteration re-checks the generation/disposal state and
  /// closes its own client on the way out, so a stop() or dispose() racing
  /// the poll never leaks a client.
  ///
  /// Deliberately skips [LogsController.attachClient]: on Android the
  /// native `ghost_proxy/logevents` EventChannel already feeds the Logs
  /// page, and a second subscription on the Clash log websocket would
  /// duplicate every line.
  Future<void> _attachClashApi(int generation) async {
    final AppSettings appSettings = _settings.settings;
    final String url = appSettings.clashApiUrl;
    final String secret = appSettings.clashSecret;
    final ClashApiClient client = ClashApiClient(
      baseUrl: url,
      secret: secret.isEmpty ? null : secret,
    );
    const Duration interval = Duration(milliseconds: 300);
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    Object? lastError;
    bool ready = false;
    while (true) {
      if (generation != _generation || _disposed) {
        await client.close();
        return;
      }
      try {
        await client.getVersion();
        ready = true;
        break;
      } catch (error) {
        lastError = error;
      }
      if (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(interval);
      } else {
        break; // Deadline expired; the API stays unavailable, non-fatally.
      }
    }
    if (generation != _generation || _disposed) {
      await client.close();
      return;
    }
    if (!ready) {
      await client.close();
      _logs.append(
        type: 'warn',
        payload:
            'the Clash API at $url did not answer, groups/connections '
            'stay unavailable (last error: $lastError)',
      );
      return;
    }
    // Startup reconciliation (mirrors the desktop path): cache_file's
    // previous selector selection beats the merged config's `default` on
    // the engine side, so the persisted selection is reapplied via the
    // Clash API before this client is handed to the app. Best-effort and
    // already error-swallowed inside [_applySelectedServer].
    await _applySelectedServer(client);
    if (generation != _generation || _disposed) {
      // A stop()/dispose() raced the reconciliation; it cleaned up or
      // will.
      await client.close();
      return;
    }
    _client = client;
    _trafficSub = client.streamTraffic().listen(
      (ClashTraffic traffic) {
        _upRate = traffic.up;
        _downRate = traffic.down;
        _notifySafely();
      },
      onError: (Object error) {
        _logs.append(type: 'error', payload: 'traffic stream error: $error');
        unawaited(_trafficSub?.cancel());
        _trafficSub = null;
      },
    );
    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (Timer _) => unawaited(_pollTotals()),
    );
    _logs.append(type: 'info', payload: 'clash api ready at $url');
    _notifySafely();
  }

  /// Startup reconciliation shared by the desktop start path and the
  /// Android `_attachClashApi` path: makes the RUNNING engine's selector
  /// state agree with the profile's persisted per-server selection.
  ///
  /// Why this exists: the merged config carries the selection as the
  /// target selector's `default` (ensureSelectedServer at config-build
  /// time), but sing-box's selector `outboundSelect()` loads the selection
  /// it kept in `cache_file` - the PREVIOUS run's pick - and that cached
  /// selection wins over `options.Default`, so a pre-start Profile
  /// selection otherwise loses to a stale cache after a restart. The
  /// `PUT /proxies/:selector {'name': <member>}` call here (via
  /// [ClashApiClient.selectProxy]) performs a real SelectOutbound, which
  /// updates the live selector AND the cache_file, so from now on the
  /// cached value is the explicit choice itself.
  ///
  /// The target selector and member are resolved with
  /// [selectorTagForSelected] from the profile this tunnel was started
  /// with ([_activeProfileIdInUse], resolved against the profiles list at
  /// the time of the call; an adopted tunnel stamps the currently active
  /// id, which is the best-known owner). Null resolution (no selection, a
  /// stale one, or a custom config whose `route.final` already points at
  /// the leaf) means sing-box's live state needs no correction.
  ///
  /// Best-effort by design, on both paths: every error is swallowed into a
  /// 'warn' log line, and the method returns normally in all cases - a
  /// failed reconciliation (engine restarting, API hiccup, ...) must never
  /// fail or tear down an established connection. The caller re-checks the
  /// generation (and disposal) after awaiting this.
  Future<void> _applySelectedServer(ClashApiClient client) async {
    final String? profileId = _activeProfileIdInUse;
    Profile? profile;
    for (final Profile candidate in _profiles.profiles) {
      if (candidate.id == profileId) {
        profile = candidate;
        break;
      }
    }
    if (profile == null) {
      return;
    }
    final String? selectorTag = selectorTagForSelected(
      profile.rawConfig,
      profile.selectedServer,
    );
    if (selectorTag == null) {
      return;
    }
    try {
      await client.selectProxy(selectorTag, profile.selectedServer.trim());
    } catch (error) {
      _logs.append(
        type: 'warn',
        payload:
            'could not reapply the selected server on the running engine '
            '(selector $selectorTag): $error',
      );
    }
  }

  /// Asks the platform bridge to stop the tunnel. Fire-and-forget errors are
  /// only logged: the Dart-side state tears down regardless.
  Future<void> _stopVpnBridge() async {
    try {
      await vpnBridge.stop();
      _logs.append(type: 'info', payload: 'VPN service tunnel stopped');
    } on PlatformException catch (error) {
      _logs.append(
        type: 'error',
        payload:
            'failed to stop VPN tunnel: '
            '${error.message ?? error.code}',
      );
    } catch (error) {
      _logs.append(type: 'error', payload: 'failed to stop VPN tunnel: $error');
    }
  }

  /// Waits until a just-killed stale engine stops answering the configured
  /// Clash API. If it keeps answering, the cleanup failed (for example the
  /// process belongs to root) and starting another engine would either fight
  /// over the port or make the UI attach to the wrong process, so the
  /// connect is aborted with an explicit error instead.
  Future<void> _waitForStaleClashApi() async {
    final AppSettings appSettings = _settings.settings;
    final String secret = appSettings.clashSecret;
    final ClashApiClient probe = ClashApiClient(
      baseUrl: appSettings.clashApiUrl,
      secret: secret.isEmpty ? null : secret,
    );
    try {
      final DateTime deadline = DateTime.now().add(const Duration(seconds: 3));
      while (true) {
        bool answered = false;
        try {
          await probe.getVersion().timeout(const Duration(milliseconds: 500));
          answered = true;
        } catch (_) {
          // Connection refused/reset/timeout: the old API is gone.
          return;
        }
        if (answered && DateTime.now().isAfter(deadline)) {
          throw StateError(
            'An older sing-box process is still answering at '
            '${appSettings.clashApiUrl}. Stop it and reconnect.',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } finally {
      await probe.close();
    }
  }

  Future<void> _pollUntilReady(ClashApiClient client, int generation) async {
    const Duration interval = Duration(milliseconds: 300);
    final DateTime deadline = DateTime.now().add(apiReadinessTimeout);
    Object? lastError;
    while (true) {
      if (generation != _generation) {
        return;
      }
      final SingboxProcess? process = _process;
      if (process == null || !process.isRunning) {
        throw StateError(
          'sing-box exited before the Clash API became ready '
          '(check the Logs page for details)',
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
        break;
      }
    }
    throw TimeoutException(
      'Clash API did not answer /version within '
      '${apiReadinessTimeout.inSeconds}s '
      '(last error: $lastError)',
    );
  }

  Future<void> _pollTotals() async {
    final ClashApiClient? client = _client;
    if (client == null) {
      return;
    }
    try {
      final ConnectionsSnapshot snapshot = await client.getConnections();
      _uploadTotal = snapshot.uploadTotal;
      _downloadTotal = snapshot.downloadTotal;
      _connectionCount = snapshot.connections.length;
      _notifySafely();
    } on Exception {
      // Transient API hiccups keep the last known totals.
    }
  }

  /// Called by [SingboxProcess] for exits not initiated by [stop].
  void _handleProcessExit(int exitCode) {
    unawaited(_handleUnexpectedExit(exitCode));
  }

  Future<void> _handleUnexpectedExit(int exitCode) async {
    _logs.append(
      type: 'error',
      payload: 'sing-box exited unexpectedly (exit code $exitCode)',
    );
    if (_status == ConnectionStatus.disconnected) {
      return;
    }
    _generation++;
    await _teardown();
    if (_disposed) {
      return;
    }
    _status = ConnectionStatus.disconnected;
    _activeProfileIdInUse = null;
    _startedAt = null;
    _error = 'sing-box exited unexpectedly (exit code $exitCode)';
    _resetCounters();
    notifyListeners();
  }

  /// Builds the effective sing-box config for [profile]: the profile's
  /// persisted per-server selection applied FIRST (ensureSelectedServer:
  /// Profile.selectedServer is emitted as the merged config's `proxy`
  /// selector `default`, the `route.final`-named selector's default, or
  /// plain `route.final` - the generated selector shape needs no
  /// `route.final` rewrite), then Clash API settings merged in, local
  /// inbounds normalized, the outbounds of OTHER saved
  /// profiles referenced by 'proxy' routing rules injected behind retagged
  /// `ghost-prof-...` tags (injectRouteProfileOutbounds), the user's dns
  /// servers/strategy injected when the profile has no `dns` section of its
  /// own, and the
  /// connection-mode shaping applied via [ensureConnectionConfig]. In TUN
  /// mode that is a tun inbound plus `route.auto_detect_interface: true`
  /// (on Android with the split-tunnel package filters ALWAYS written into
  /// the injected tun entry - the app's own package is always excluded from
  /// the tunnel, with the user's mode and package list adding their filter
  /// on top); in proxy mode no tun is injected and only the local inbounds
  /// run. Both modes get the user's routing rules prepended to
  /// `route.rules` and the sniffer setting applied as a `{"action":
  /// "sniff"}` route rule above them (the 1.12+ replacement for the legacy
  /// inbound `sniff` field removed in sing-box 1.13). As the FINAL pure
  /// config transformation the persisted WARP exit setting is applied
  /// (ensureWarpConfig): when warp.enabled && warp.configured, every
  /// proxied target - including the route rules just emitted above - is
  /// re-routed through a native WARP wrapper so the chain becomes
  /// client -> chosen proxy -> WARP -> internet, EXCEPT the emitted rules
  /// whose per-rule warpMode is 'off' (they keep their original outbound;
  /// with WARP itself off or unconfigured nothing wraps at all). The
  /// injected tun uses the user's tun stack setting (AppSettings.tunStack,
  /// gvisor default);
  /// libbox's gvisor userspace stack registers TCP streams from the tun,
  /// which the historical fixed `mixed` stack never did on the device. The
  /// Android VPN bridge consumes the returned string directly; libbox only
  /// opens the VPN interface when the config contains a tun inbound, so
  /// profiles without one would start with no tunnel, and
  /// `auto_detect_interface` wires the socket-protect callback that keeps
  /// outbound dials from looping back into the tun.
  String _buildActiveConfig(Profile profile) {
    final AppSettings appSettings = _settings.settings;
    final (
      String config,
      Map<String, String> routeProfileTags,
    ) = injectRouteProfileOutbounds(
      normalizeInbounds(
        ensureSelectedServer(
          mergeClashApiIntoConfig(trustedConfigForConnection(profile)),
          selectedServer: profile.selectedServer,
        ),
        inbounds: appSettings.localInbounds,
      ),
      profiles: _profiles.profiles,
      activeProfileId: profile.id,
      rules: appSettings.routingRules,
    );
    return ensureWarpConfig(
      ensureConnectionConfig(
        config,
        dnsServers: appSettings.dnsServers,
        dnsStrategy: appSettings.dnsStrategy,
        tun: usesTun,
        android: capabilities.supportsSplitTunnel,
        tunStack: appSettings.tunStack,
        splitTunnelMode: appSettings.splitTunnelMode,
        splitTunnelPackages: appSettings.splitTunnelPackages,
        routingRules: appSettings.routingRules,
        routeProfileTags: routeProfileTags,
        sniff: appSettings.sniffEnabled,
        dnsHijack: appSettings.dnsHijack,
        qwdttDeviceID: qwdttDeviceID?.call() ?? '',
      ),
      warp: appSettings.warp,
      routingRules: appSettings.routingRules,
    );
  }

  Future<String> _writeActiveConfig(Profile profile) async {
    final Directory support = await getApplicationSupportDirectory();
    final File file = File(
      '${support.path}${Platform.pathSeparator}active_profile.json',
    );
    final AppSettings appSettings = _settings.settings;
    // Desktop write path: the shared ensureConnectionConfig shaping is
    // applied here too. In proxy mode it adds the settings-driven dns
    // section and the routing/sniff/hijack rules without a tun inbound; in
    // tun mode (Linux only - windows/macOS fall back to proxy via
    // capabilities) it additionally injects the tun inbound and
    // `route.auto_detect_interface`. The user's dns settings ALWAYS REPLACE
    // the profile-carried `dns` section in full (servers, rules and
    // strategy alike) - not only when the profile has none; a bare implicit
    // Go resolver is exactly what the DNS card exists to replace with
    // specific servers/strategy. The profile's persisted per-server
    // selection (ensureSelectedServer) runs on the merged raw config FIRST
    // - before normalizeInbounds and the injection below, and long before
    // the final WARP transform - mirroring the Android VPN path: the
    // `proxy` selector's `default` (or the `route.final` of a custom config)
    // carries the picked server. The xhttp/splithttp padding repair
    // (ensureXhttpPadding) is the FIRST chain step on the merged raw config
    // - rawConfig is a one-time snapshot and profiles imported before the
    // transport default existed fail sing-box's config parse otherwise.
    // Then the user's routing rules are prepended to `route.rules` the same
    // way (their `package_name` matchers only take effect on Android;
    // domain/ip/port rules apply identically here). The sniffer setting is
    // applied on top as a prepended `{"action": "sniff"}` route rule
    // (ensureSniffRule) - applied LAST so it lands at index 0 above the
    // hijack rule, which is fine because `sniff` action rules are
    // non-terminating. Rules naming another saved profile
    // additionally get that profile's outbounds injected behind retagged
    // `ghost-prof-...` tags first (injectRouteProfileOutbounds). As the
    // FINAL transform (after the dns section) the persisted WARP exit is
    // applied (ensureWarpConfig): the wrapped result is what gets written,
    // so every proxied target - including the rules emitted above - is
    // re-routed through native WARP when the setting is enabled, EXCEPT
    // the emitted rules whose per-rule warpMode is 'off' (they keep their
    // original outbound; with WARP itself off or unconfigured nothing
    // wraps at all).
    final (
      String injected,
      Map<String, String> routeProfileTags,
    ) = injectRouteProfileOutbounds(
      normalizeInbounds(
        ensureXhttpPadding(
          ensureSelectedServer(
            mergeClashApiIntoConfig(trustedConfigForConnection(profile)),
            selectedServer: profile.selectedServer,
          ),
        ),
        inbounds: appSettings.localInbounds,
      ),
      profiles: _profiles.profiles,
      activeProfileId: profile.id,
      rules: appSettings.routingRules,
    );
    final String config = ensureWarpConfig(
      ensureConnectionConfig(
        injected,
        dnsServers: appSettings.dnsServers,
        dnsStrategy: appSettings.dnsStrategy,
        tun: usesTun,
        // Desktop/Linux: no Android package filters even in tun mode.
        android: false,
        tunStack: appSettings.tunStack,
        routingRules: appSettings.routingRules,
        routeProfileTags: routeProfileTags,
        sniff: appSettings.sniffEnabled,
        dnsHijack: appSettings.dnsHijack,
        qwdttDeviceID: qwdttDeviceID?.call() ?? '',
      ),
      warp: appSettings.warp,
      routingRules: appSettings.routingRules,
    );
    await file.writeAsString(config, flush: true);
    return file.path;
  }

  void _resetCounters() {
    _upRate = 0;
    _downRate = 0;
    _uploadTotal = 0;
    _downloadTotal = 0;
    _connectionCount = 0;
  }

  void _notifySafely() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  /// Immediately stops the desktop sing-box subprocess when the app itself
  /// shuts down. Unlike [stop] this deliberately does no async work before
  /// the kill: the Flutter engine may exit right after the lifecycle event.
  /// Android does NOT use this - its foreground tunnel is meant to outlive
  /// the UI.
  void shutdown() {
    final SingboxProcess? process = _process;
    if (process != null) {
      unawaited(process.stop());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _uptimeTimer?.cancel();
    _pollTimer?.cancel();
    unawaited(_trafficSub?.cancel());
    // The native log pipe itself stays attached while the engine lives;
    // only this controller's subscription goes away with it.
    unawaited(_vpnLogSub?.cancel());
    _vpnLogSub = null;
    // Same for the status push; unlike the log stream it is the
    // tunnel-death signal, so it deliberately survives stop()/teardown and
    // is cancelled only here.
    unawaited(_vpnStatusSub?.cancel());
    _vpnStatusSub = null;
    // The profiles listener installed in the constructor goes away with
    // the controller as well.
    _profiles.removeListener(_onProfilesChanged);
    // Never orphan a probe engine when the UI goes away. The runner stops the
    // temporary process/service and deletes its config in the background.
    unawaited(_probeRunner.cancel());
    _logs.detachClient();
    _client?.close();
    // A desktop sing-box is a CHILD of this app: never orphan it when the
    // UI goes away. stop() sends SIGTERM before its first await, so even an
    // engine shutdown right after dispose still kills the process (and sudo
    // relays the signal to an elevated sing-box).
    final SingboxProcess? process = _process;
    _process = null;
    if (process != null) {
      unawaited(process.stop());
    }
    super.dispose();
  }
}

/// Locates a sing-box binary next to the app or repository without any
/// runtime dependency on tooling. Checks, in order:
/// - `$GHOST_SINGBOX`, when set to an existing file (handy for local
///   builds and for pointing at a binary with `CAP_NET_ADMIN`);
/// - `assets/singbox/sing-box-<os>-<arch>` under the current working
///   directory and the executable directory (repository/dev runs);
/// - the Flutter asset bundle directory of a packaged desktop build
///   (`data/flutter_assets` on Linux/Windows, the App.framework resources on
///   macOS).
String? defaultSingboxBinaryPath() {
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final String os = Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
        ? 'macos'
        : 'linux';
    final String suffix = Platform.isWindows ? '.exe' : '';
    final String? override = Platform.environment['GHOST_SINGBOX']?.trim();
    if (override != null &&
        override.isNotEmpty &&
        File(override).existsSync()) {
      return override;
    }
    final String executableDir = File(Platform.resolvedExecutable).parent.path;
    final List<String> baseDirectories = <String>[
      Directory.current.path,
      executableDir,
      // Packaged desktop builds ship the Flutter assets inside the bundle.
      if (!Platform.isMacOS)
        <String>[
          executableDir,
          'data',
          'flutter_assets',
        ].join(Platform.pathSeparator),
      if (Platform.isMacOS)
        <String>[
          executableDir,
          '..',
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
        ].join(Platform.pathSeparator),
    ];
    for (final String base in baseDirectories) {
      for (final String arch in const <String>['amd64', 'arm64']) {
        final String candidate = <String>[
          base,
          'assets',
          'singbox',
          'sing-box-$os-$arch$suffix',
        ].join(Platform.pathSeparator);
        if (File(candidate).existsSync()) {
          return candidate;
        }
      }
    }
  }
  return null;
}
