// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:flutter/services.dart';

/// MethodChannel registered by `MainActivity` on Android. Methods:
/// `start(config, debug)` -> "ok", `stop()`, `getStatus()` -> status string,
/// `listInstalledApps()` -> list of installed-app maps
/// (`packageName`/`label`/`isSystem`).
const MethodChannel vpnChannel = MethodChannel('ghost_proxy/vpn');

/// EventChannel registered by `MainActivity` on Android, streaming
/// sing-box/libbox log lines as plain strings. Native pipe: an in-process
/// libbox `CommandClient` subscribed to the command server's gRPC log
/// stream (`SubscribeLog` over `<basePath>/command.sock`), publishing
/// `[level] message` lines through a static sink in `LibboxCore`. On listen
/// the native side replays the last ~200 buffered lines, so lines emitted
/// before the Dart listener attached (early setup logs, and everything
/// emitted while no engine is attached) are still delivered.
const EventChannel vpnLogEventsChannel = EventChannel('ghost_proxy/logevents');

/// EventChannel registered by `MainActivity` on Android, streaming the
/// native tunnel status mirror (values are [VpnStatus] strings) as plain
/// strings. Native pipe: `TunVpnService.setStatus` posts every status
/// change to a static sink on the platform main thread - the teardown
/// paths (`onRevoke`, `stopEngine`, `onDestroy`) included - so a tunnel
/// that dies on its own (revoke, system kill, libbox `serviceStop`) still
/// reaches Dart even with no method call in flight. The current mirror is
/// replayed on listen, so a late listener immediately learns whether a
/// tunnel outlived the app's Flutter-engine restart.
const EventChannel vpnStatusEventsChannel = EventChannel(
  'ghost_proxy/statusevents',
);

/// One installed application as listed by the `listInstalledApps` channel
/// method: the package id the split-tunnel list stores, the user-facing
/// label a picker displays, and the system-app flag (Android's
/// `ApplicationInfo.FLAG_SYSTEM`; pickers typically put user apps first).
class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageName,
    required this.label,
    required this.isSystem,
  });

  /// Android package id, e.g. `com.example.app`.
  final String packageName;

  /// User-facing label (`ApplicationInfo.loadLabel`), the package name
  /// itself when the app ships no label.
  final String label;

  /// Whether the app is a system app (sorted after user apps by the
  /// platform side).
  final bool isSystem;

  @override
  bool operator ==(Object other) {
    return other is InstalledAppInfo &&
        other.packageName == packageName &&
        other.label == label &&
        other.isSystem == isSystem;
  }

  @override
  int get hashCode => Object.hash(packageName, label, isSystem);
}

/// Native tunnel status strings returned by `TunVpnService.getStatus()`
/// (and therefore by the `getStatus` channel method).
class VpnStatus {
  const VpnStatus._();

  static const String disconnected = 'disconnected';
  static const String connecting = 'connecting';
  static const String connected = 'connected';
  static const String stopping = 'stopping';
}

/// Driver for the platform VPN tunnel.
///
/// The production implementation is [VpnServiceBridge] (Android
/// MethodChannel); tests inject fakes through
/// `ConnectionController(vpnBridge: ...)`.
abstract class VpnBridge {
  /// Starts the tunnel with [config], a sing-box JSON config string.
  /// When [debugLog] is true the native side enables libbox's process debug
  /// flag (SetupOptions.Debug; it only lands on the first setup per process
  /// and never gates the log stream itself).
  /// When [useTun] is false the box is started in PROXY mode: the config
  /// carries no tun inbound, so libbox never requests the platform tun and
  /// no VPN consent is needed - the service simply hosts the local proxy
  /// inbounds. It defaults to true so existing callers keep the VPN path.
  /// Throws on failure, e.g. a [PlatformException] carrying the native
  /// error codes (`invalid_args`, `vpn_denied`, libbox errors).
  Future<void> start(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  });

  /// Stops the running tunnel. A no-op when it is not running.
  Future<void> stop();

  /// Native tunnel status: one of the [VpnStatus] strings.
  Future<String> status();

  /// Stream of native sing-box/libbox log lines (`[level] message`),
  /// replayed from a native ring buffer on listen. [Stream.empty] off
  /// Android: there is no tunnel process, desktop output comes from the
  /// sing-box subprocess instead (see [SingboxProcess] / `onLog`).
  Stream<String> get logStream;

  /// Stream of native tunnel status changes, one of the [VpnStatus]
  /// strings: the Android `ghost_proxy/statusevents` EventChannel mirrors
  /// `TunVpnService.status` (the current status is replayed on listen, and
  /// every change - a self-dying tunnel's teardown included - is pushed
  /// live). [Stream.empty] off Android: there is no platform tunnel to die
  /// on its own, and the desktop path notices exits through the sing-box
  /// process (see `SingboxProcess` / `onExit`).
  Stream<String> get statusStream;

  /// Lists installed applications for the Android split-tunnel picker
  /// (enabled apps, non-system first, then by lowercased label). Off
  /// Android: resolves to an empty list (no throw) - there is no package
  /// manager to drive the channel with.
  Future<List<InstalledAppInfo>> listInstalledApps();
}

/// Android [VpnBridge] backed by the `ghost_proxy/vpn` MethodChannel
/// handled by `MainActivity` / `TunVpnService`; the libbox log lines and
/// the tunnel status mirror stream in over the companion
/// `ghost_proxy/logevents` and `ghost_proxy/statusevents` EventChannels.
class VpnServiceBridge implements VpnBridge {
  const VpnServiceBridge({
    this.channel = vpnChannel,
    this.logChannel = vpnLogEventsChannel,
    this.statusChannel = vpnStatusEventsChannel,
  });

  /// Channel the methods are invoked on.
  final MethodChannel channel;

  /// EventChannel the libbox log lines stream on.
  final EventChannel logChannel;

  /// EventChannel the tunnel status mirror streams on.
  final EventChannel statusChannel;

  @override
  Future<void> start(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  }) async {
    await startVpn(config, debugLog: debugLog, useTun: useTun);
  }

  @override
  Future<void> stop() => stopVpn();

  @override
  Future<String> status() => getVpnStatus();

  @override
  Stream<String> get logStream {
    if (!Platform.isAndroid) {
      return const Stream<String>.empty();
    }
    return logChannel.receiveBroadcastStream().map<String>(
      (Object? line) => '$line',
    );
  }

  @override
  Stream<String> get statusStream {
    if (!Platform.isAndroid) {
      return const Stream<String>.empty();
    }
    return statusChannel.receiveBroadcastStream().map<String>(
      (Object? event) => '$event',
    );
  }

  @override
  Future<List<InstalledAppInfo>> listInstalledApps() async {
    // Unlike start/stop/status the picker has a meaningful off-Android
    // answer: no apps to list (no throw).
    if (!Platform.isAndroid) {
      return const <InstalledAppInfo>[];
    }
    // The platform answers an ArrayList of maps as a list of Object?; map
    // it defensively - entries without a usable package name are skipped.
    final Object? raw = await channel.invokeMethod<Object?>(
      'listInstalledApps',
    );
    if (raw is! List) {
      return const <InstalledAppInfo>[];
    }
    final List<InstalledAppInfo> apps = <InstalledAppInfo>[];
    for (final Object? entry in raw) {
      if (entry is! Map) {
        continue;
      }
      final Object? packageName = entry['packageName'];
      if (packageName is! String || packageName.isEmpty) {
        continue;
      }
      apps.add(
        InstalledAppInfo(
          packageName: packageName,
          label: entry['label'] is String
              ? entry['label']! as String
              : packageName,
          isSystem: entry['isSystem'] is bool
              ? entry['isSystem']! as bool
              : false,
        ),
      );
    }
    return apps;
  }

  /// Invokes `start(config, debug, tun)` and resolves to the native result
  /// ("ok"), or null when the handler answers nothing.
  ///
  /// The native side writes [config] to an app-private per-session file and
  /// puts ONLY its path into the service Intent: large subscriptions must
  /// never cross Binder as Intent extras (TransactionTooLargeException and
  /// foreground-service start timeouts otherwise).
  ///
  /// When [useTun] is false the native side skips the VPN consent flow
  /// (`VpnService.prepare`) because no tun interface will be established -
  /// proxy mode only hosts the local inbounds. [debugLog] toggles libbox's
  /// process debug flag.
  ///
  /// Throws [UnsupportedError] on non-Android platforms and
  /// [PlatformException] for native failures (`invalid_args`,
  /// `vpn_denied`, `start_failed`, libbox errors).
  Future<String?> startVpn(
    String config, {
    bool debugLog = false,
    bool useTun = true,
  }) async {
    _ensureAndroid();
    return channel.invokeMethod<String>('start', <String, Object?>{
      'config': config,
      'debug': debugLog,
      'tun': useTun,
    });
  }

  /// Invokes `stop()`. Throws [UnsupportedError] off Android and
  /// [PlatformException] (`stop_failed`) when the engine refuses to die.
  Future<void> stopVpn() async {
    _ensureAndroid();
    await channel.invokeMethod<void>('stop');
  }

  /// Invokes `getStatus()`; falls back to 'disconnected' if the platform
  /// answers null.
  Future<String> getVpnStatus() async {
    _ensureAndroid();
    return await channel.invokeMethod<String>('getStatus') ??
        VpnStatus.disconnected;
  }

  void _ensureAndroid() {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
        'ghost_proxy VPN control is only available on Android',
      );
    }
  }
}

/// Top-level helpers over the default `ghost_proxy/vpn` channel.
Future<String?> startVpn(String configJson, {bool useTun = true}) =>
    const VpnServiceBridge().startVpn(configJson, useTun: useTun);

Future<void> stopVpn() => const VpnServiceBridge().stopVpn();

Future<String> getVpnStatus() => const VpnServiceBridge().getVpnStatus();
