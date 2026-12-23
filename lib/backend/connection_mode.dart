// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

/// How the app captures traffic from other applications.
///
/// The mode is persisted in `AppSettings.connectionMode` under its [id] and
/// is applied when the connect-time config is built:
///
/// - [tun] (the default): the app routes every connection through a sing-box
///   `tun` inbound. On Android that inbound is opened by the VpnService
///   bridge; on Linux the sing-box subprocess opens it itself (which needs
///   root or `CAP_NET_ADMIN` on the binary).
/// - [proxy]: no virtual interface is created. Only the local proxy inbounds
///   from `AppSettings.localInbounds` run, and other applications use those
///   ports explicitly.
///
/// Platforms without a tun implementation (Windows, macOS, iOS) always run
/// in [proxy] mode - see `PlatformCapabilities.effectiveMode`.
enum ConnectionMode {
  /// Route every connection through a virtual tun interface.
  tun('tun'),

  /// Run only the local proxy inbounds; no virtual interface.
  proxy('proxy');

  const ConnectionMode(this.id);

  /// Stable identifier persisted in `AppSettings.connectionMode`.
  final String id;

  /// Mode used when a persisted value is missing or unrecognized.
  static const ConnectionMode defaultMode = ConnectionMode.tun;

  /// Normalizes a persisted value: a known [id] maps to its mode, anything
  /// else (including null/non-strings/unknown ids) falls back to
  /// [defaultMode] - tun stays the default when an older settings blob
  /// predates the field.
  static ConnectionMode fromId(Object? raw) {
    if (raw is String) {
      for (final ConnectionMode mode in values) {
        if (mode.id == raw) {
          return mode;
        }
      }
    }
    return defaultMode;
  }
}
