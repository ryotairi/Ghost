// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/foundation.dart';

import 'connection_mode.dart';

/// Static per-platform capabilities that shape the settings UI and the
/// connect-time config.
///
/// The settings page asks these flags instead of scattering
/// `Platform.isAndroid` checks, so platform-specific rows (split tunneling,
/// the TUN stack, the TUN/proxy selector) disappear on platforms where they
/// do nothing:
///
/// - Android: TUN through the VpnService bridge plus Android-only per-app
///   split tunneling. Local proxy inbounds work as well (proxy mode).
/// - Linux: TUN through the sing-box subprocess (root / `CAP_NET_ADMIN`) and
///   local proxy inbounds. No per-app split tunneling.
/// - Windows: TUN through sing-box when Ghost runs as administrator, and
///   local proxy inbounds without any privileges. No per-app split
///   tunneling.
/// - Everything else (macOS, iOS, web): no TUN path in this app, so only
///   proxy mode is available and every TUN-specific row is hidden.
@immutable
class PlatformCapabilities {
  const PlatformCapabilities({
    required this.platform,
    required this.supportsTun,
    required this.supportsSplitTunnel,
    required this.usesVpnService,
    required this.supportsConnectionProbe,
    required this.supportsQrScanner,
  });

  /// Capabilities of [platform]; unknown/unsupported targets get proxy mode
  /// only.
  factory PlatformCapabilities.forPlatform(TargetPlatform platform) {
    switch (platform) {
      case TargetPlatform.android:
        return const PlatformCapabilities(
          platform: TargetPlatform.android,
          supportsTun: true,
          supportsSplitTunnel: true,
          usesVpnService: true,
          supportsConnectionProbe: true,
          supportsQrScanner: true,
        );
      case TargetPlatform.linux:
        return const PlatformCapabilities(
          platform: TargetPlatform.linux,
          supportsTun: true,
          supportsSplitTunnel: false,
          usesVpnService: false,
          supportsConnectionProbe: false,
          supportsQrScanner: false,
        );
      case TargetPlatform.windows:
        return const PlatformCapabilities(
          platform: TargetPlatform.windows,
          supportsTun: true,
          supportsSplitTunnel: false,
          usesVpnService: false,
          supportsConnectionProbe: false,
          supportsQrScanner: false,
        );
      default:
        return PlatformCapabilities(
          platform: platform,
          supportsTun: false,
          supportsSplitTunnel: false,
          usesVpnService: false,
          supportsConnectionProbe: false,
          supportsQrScanner: false,
        );
    }
  }

  /// Capabilities of the platform this build is running on. Uses
  /// [defaultTargetPlatform] (not `dart:io` Platform) so widget tests can
  /// override it with `debugDefaultTargetPlatformOverride`.
  static PlatformCapabilities get current =>
      PlatformCapabilities.forPlatform(defaultTargetPlatform);

  /// The platform these capabilities describe.
  final TargetPlatform platform;

  /// Whether this app has a working TUN connection mode on [platform].
  final bool supportsTun;

  /// Whether per-application split tunneling can be configured (Android
  /// only: it is enforced through the VpnService package filters).
  final bool supportsSplitTunnel;

  /// Whether tunneling goes through the Android VpnService/libbox bridge
  /// instead of a sing-box subprocess.
  final bool usesVpnService;

  /// Whether the dashboard's public-egress probe is available. It is a
  /// native (`ghost_proxy/sharing`) method today, so only Android has it;
  /// elsewhere the probe button is hidden instead of failing with a
  /// MissingPluginException.
  final bool supportsConnectionProbe;

  /// Whether the in-app camera QR scanner can run. The scanner page only
  /// supports Android, so on desktop the scan button is hidden instead of
  /// opening a page that cannot use the camera.
  final bool supportsQrScanner;

  /// Local proxy inbounds run on every platform, so proxy mode is always
  /// available.
  bool get supportsProxyMode => true;

  /// Whether the settings page should offer the TUN/proxy selector. With a
  /// single supported mode the selector would be a no-op and is hidden.
  bool get supportsModeChoice => supportsTun && supportsProxyMode;

  /// The modes the settings page offers, in display order.
  List<ConnectionMode> get supportedModes => supportsTun
      ? const <ConnectionMode>[ConnectionMode.tun, ConnectionMode.proxy]
      : const <ConnectionMode>[ConnectionMode.proxy];

  /// The mode the connect-time config actually uses: a TUN selection is
  /// honored only where this app implements TUN, otherwise proxy mode is
  /// used so the app still connects.
  ConnectionMode effectiveMode(ConnectionMode stored) =>
      supportsTun ? stored : ConnectionMode.proxy;

  /// The requested mode normalized against [supportedModes].
  bool supportsMode(ConnectionMode mode) => supportedModes.contains(mode);

  bool get isAndroid => platform == TargetPlatform.android;

  bool get isLinux => platform == TargetPlatform.linux;

  bool get isWindows => platform == TargetPlatform.windows;
}
