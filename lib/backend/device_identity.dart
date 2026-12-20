// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Function type resolving the real device's model/os/osVersion, or null
/// when the platform cannot provide one.
typedef DeviceInfoResolver = Future<RealDeviceInfo?> Function();

/// Function type resolving the app's own version string, or null when
/// unavailable.
typedef AppVersionResolver = Future<String?> Function();

/// A generated, per-install random device identity the app presents to
/// subscription providers.
///
/// This is NOT a hardware fingerprint: [DeviceIdentity.hwid] is a random
/// 32-hex-char id drawn once per install from a secure RNG (16 bytes).
/// It is never editable by hand - the only supported mutation is
/// [DeviceIdentityController.resetHwid], which draws a brand-new random
/// id. The `modelOverride` / `osOverride` / `osVersionOverride` /
/// `userAgentOverride` fields default to the real device values resolved
/// by [DeviceIdentityController]: an override is only presented when set
/// (and non-blank). The User-Agent override additionally supports the
/// literal placeholder `"<version>"`, which [DeviceIdentity.userAgent]
/// replaces with the real app version.
class DeviceIdentity {
  const DeviceIdentity({
    required this.hwid,
    this.modelOverride,
    this.osOverride,
    this.osVersionOverride,
    this.userAgentOverride,
  });

  /// The generated random identity: 32 lowercase hex chars.
  final String hwid;

  /// Device model override, or null to present the real device's model.
  final String? modelOverride;

  /// OS family override (e.g. "Android"), or null for the real one.
  final String? osOverride;

  /// OS version override (e.g. "14"), or null for the real one.
  final String? osVersionOverride;

  /// User-Agent override, or null for the default `Ghost/<appVersion>`;
  /// the literal placeholder `"<version>"` inside it is replaced by the
  /// app version (see [DeviceIdentity.userAgent]).
  final String? userAgentOverride;

  /// Draws a fresh random HWID: 16 secure-random bytes as 32 lowercase
  /// hex chars. Consecutive calls return different ids.
  static String generateHwid() {
    final Random secure = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => secure.nextInt(256));
    final StringBuffer hex = StringBuffer();
    for (final int byte in bytes) {
      hex.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return hex.toString();
  }

  /// A brand-new identity with a freshly generated [hwid].
  factory DeviceIdentity.fresh() =>
      DeviceIdentity(hwid: DeviceIdentity.generateHwid());

  /// Restores the value encoded by [toJson]; missing keys or wrong types
  /// degrade (a non-string/absent [hwid] becomes an empty string, which
  /// the store treats as corrupt and regenerates).
  factory DeviceIdentity.fromJson(Map<String, Object?> json) {
    return DeviceIdentity(
      hwid: json['hwid'] is String ? json['hwid']! as String : '',
      modelOverride: json['modelOverride'] is String
          ? json['modelOverride']! as String
          : null,
      osOverride:
          json['osOverride'] is String ? json['osOverride']! as String : null,
      osVersionOverride: json['osVersionOverride'] is String
          ? json['osVersionOverride']! as String
          : null,
      userAgentOverride: json['userAgentOverride'] is String
          ? json['userAgentOverride']! as String
          : null,
    );
  }

  /// Encodes the value for [DeviceIdentityStore.save]; nulls are omitted.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'hwid': hwid,
      if (modelOverride != null) 'modelOverride': modelOverride,
      if (osOverride != null) 'osOverride': osOverride,
      if (osVersionOverride != null) 'osVersionOverride': osVersionOverride,
      if (userAgentOverride != null) 'userAgentOverride': userAgentOverride,
    };
  }

  /// True when every override is null (the identity is just its [hwid]).
  bool get isEmpty =>
      modelOverride == null &&
      osOverride == null &&
      osVersionOverride == null &&
      userAgentOverride == null;

  /// Rebuilds the identity: non-null arguments replace their field, the
  /// `clearX` flags explicitly null their override out (a plain nullable
  /// `copyWith` cannot express "set back to null").
  DeviceIdentity copyWith({
    String? hwid,
    String? modelOverride,
    String? osOverride,
    String? osVersionOverride,
    String? userAgentOverride,
    bool clearModelOverride = false,
    bool clearOsOverride = false,
    bool clearOsVersionOverride = false,
    bool clearUserAgentOverride = false,
  }) {
    return DeviceIdentity(
      hwid: hwid ?? this.hwid,
      modelOverride: clearModelOverride
          ? null
          : (modelOverride ?? this.modelOverride),
      osOverride: clearOsOverride ? null : (osOverride ?? this.osOverride),
      osVersionOverride: clearOsVersionOverride
          ? null
          : (osVersionOverride ?? this.osVersionOverride),
      userAgentOverride: clearUserAgentOverride
          ? null
          : (userAgentOverride ?? this.userAgentOverride),
    );
  }

  /// Resolves the User-Agent string for a request: a non-blank
  /// [DeviceIdentity.userAgentOverride] is used after trimming, with its
  /// `"<version>"` placeholder replaced by [appVersion]; otherwise the
  /// default `Ghost/<appVersion>` is returned.
  String userAgent(String appVersion) {
    final String? override = userAgentOverride;
    if (override != null && override.trim().isNotEmpty) {
      return override.trim().replaceAll('<version>', appVersion);
    }
    return 'Ghost/$appVersion';
  }
}

/// Loads and saves the [DeviceIdentity] under [DeviceIdentityStore.storageKey]
/// in [SharedPreferences].
///
/// On first run (or after a corrupted blob, or a stored blob without a
/// usable hwid) [load] draws a fresh identity and immediately persists it,
/// so the same HWID keeps coming back for the whole install.
class DeviceIdentityStore {
  DeviceIdentityStore({required this.preferences});

  /// SharedPreferences key the identity is stored under.
  static const String storageKey = 'ghost_proxy.deviceIdentity';

  final SharedPreferences preferences;

  /// Loads the stored identity, or - when the blob is missing, corrupt,
  /// or carries no usable hwid (missing/empty/non-string) - a
  /// [DeviceIdentity.fresh] identity that is ALSO saved immediately so
  /// the drawn HWID is stable across restarts.
  DeviceIdentity load() {
    DeviceIdentity identity = DeviceIdentity.fresh();
    bool regenerated = true;
    try {
      final String? raw = preferences.getString(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          final DeviceIdentity stored = DeviceIdentity.fromJson(
            Map<String, Object?>.from(decoded),
          );
          if (stored.hwid.trim().isNotEmpty) {
            identity = stored;
            regenerated = false;
          }
        }
      }
    } catch (_) {
      // Corrupt blob: identity stays fresh().
    }
    // Persist a freshly drawn identity immediately (fire-and-forget: the
    // contract keeps load() synchronous), so the same HWID comes back for
    // the whole install; a corrupt blob also heals itself on disk.
    if (regenerated) {
      save(identity);
    }
    return identity;
  }

  /// Saves [identity] under [storageKey] (JSON blob).
  Future<void> save(DeviceIdentity identity) async {
    await preferences.setString(
      storageKey,
      jsonEncode(identity.toJson()),
    );
  }
}


/// The real device's model/OS/OS version as the platform reports them -
/// the values the identity's overrides fall back to.
class RealDeviceInfo {
  const RealDeviceInfo({
    required this.model,
    required this.os,
    required this.osVersion,
  });

  /// e.g. "Pixel 8" on Android, the hostname elsewhere.
  final String model;

  /// e.g. "Android", "Linux", "Mac OS", "Windows".
  final String os;

  /// e.g. "14" on Android, the full platform version string elsewhere.
  final String osVersion;
}

/// Default [DeviceInfoResolver].
///
/// Android: asks the `ghost_proxy/systemui` MethodChannel's `getDeviceInfo`
/// (registered by MainActivity) for `{model, os, osVersion}`.
/// Non-Android (including desktop targets; still guarded against the web
/// where `dart:io` does not exist): the hostname stands in as the model,
/// the capitalized operating-system name as the OS ("Linux", "Mac OS",
/// "Windows"), and the full operating-system version as the version.
/// Any failure - missing plugin registration, platform error, missing
/// stdio - resolves null ("no real device info available").
Future<RealDeviceInfo?> defaultDeviceInfoResolver() async {
  if (kIsWeb) {
    return null;
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    try {
      final Map<Object?, Object?>? answer = await const MethodChannel(
        'ghost_proxy/systemui',
      ).invokeMapMethod<Object?, Object?>('getDeviceInfo');
      if (answer == null) {
        return null;
      }
      final Object? model = answer['model'];
      final Object? os = answer['os'];
      final Object? version = answer['osVersion'];
      if (model is String && os is String && version is String) {
        return RealDeviceInfo(model: model, os: os, osVersion: version);
      }
      return null;
    } catch (_) {
      // MissingPluginException / PlatformException / messenger failures:
      // "no real device info".
      return null;
    }
  }
  try {
    final String model = Platform.localHostname;
    final String os = _capitalizedOs(Platform.operatingSystem);
    final String version = Platform.operatingSystemVersion;
    return RealDeviceInfo(model: model, os: os, osVersion: version);
  } catch (_) {
    return null;
  }
}

/// "linux" -> "Linux", "macos" -> "Mac OS", "windows" -> "Windows"; other
/// values get a first-letter capital as a safe fallback.
String _capitalizedOs(String operatingSystem) {
  switch (operatingSystem) {
    case 'linux':
      return 'Linux';
    case 'macos':
      return 'Mac OS';
    case 'windows':
      return 'Windows';
    case 'android':
      return 'Android';
    case 'ios':
      return 'iOS';
    case 'fuchsia':
      return 'Fuchsia';
  }
  if (operatingSystem.isEmpty) {
    return operatingSystem;
  }
  return operatingSystem[0].toUpperCase() + operatingSystem.substring(1);
}

/// Default [AppVersionResolver]: the app's own version from
/// `package_info_plus` (e.g. "1.2.3"); any failure resolves null.
Future<String?> defaultAppVersionResolver() async {
  try {
    final PackageInfo info = await PackageInfo.fromPlatform();
    return info.version;
  } catch (_) {
    // MissingPluginException (tests, early startup), platform errors.
    return null;
  }
}

/// Reactive holder of the [DeviceIdentity]: loads it, resolves the real
/// device attributes + app version used as fallbacks, and persists every
/// mutation.
class DeviceIdentityController extends ChangeNotifier {
  DeviceIdentityController({
    required this.store,
    this.deviceInfoResolver = defaultDeviceInfoResolver,
    this.appVersionResolver = defaultAppVersionResolver,
    this.fallbackAppVersion = '1.0.0',
  });

  /// The backing store ([DeviceIdentityStore.storageKey]).
  final DeviceIdentityStore store;

  /// Resolves real device attributes; injectable for tests.
  final DeviceInfoResolver deviceInfoResolver;

  /// Resolves the app version; injectable for tests.
  final AppVersionResolver appVersionResolver;

  /// Version used when [appVersionResolver] fails or resolves null.
  final String fallbackAppVersion;

  DeviceIdentity _identity = const DeviceIdentity(hwid: '');
  RealDeviceInfo? _realDevice;
  String _appVersion = '';

  /// The current (possibly not-yet-loaded) identity.
  DeviceIdentity get identity => _identity;

  /// The resolved real-device attributes, or null before [load] / on
  /// resolver failure.
  RealDeviceInfo? get realDevice => _realDevice;

  /// The resolved app version, or [fallbackAppVersion] when unavailable.
  String get appVersion =>
      _appVersion.trim().isEmpty ? fallbackAppVersion : _appVersion;

  /// Loads the stored identity, then resolves the real-device attributes
  /// and the app version (each resolution in its own try/catch so one
  /// failure cannot break the other), notifying exactly once at the end.
  Future<void> load() async {
    _identity = store.load();
    RealDeviceInfo? device;
    try {
      device = await deviceInfoResolver();
    } catch (_) {
      device = null;
    }
    _realDevice = device;
    String? version;
    try {
      version = await appVersionResolver();
    } catch (_) {
      version = null;
    }
    _appVersion = version ?? '';
    notifyListeners();
  }

  /// Persists [identity] and publishes it.
  Future<void> update(DeviceIdentity identity) async {
    _identity = identity;
    await store.save(identity);
    notifyListeners();
  }

  /// Draws a new random HWID (overrides untouched), persists it, and
  /// notifies.
  Future<void> resetHwid() async {
    final DeviceIdentity reset = _identity.copyWith(
      hwid: DeviceIdentity.generateHwid(),
    );
    _identity = reset;
    await store.save(reset);
    notifyListeners();
  }

  /// [DeviceIdentity.modelOverride] when set and non-blank after trimming,
  /// otherwise the real device's model (empty when unknown).
  String get effectiveModel {
    final String? override = _identity.modelOverride;
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    return _realDevice?.model ?? '';
  }

  /// [DeviceIdentity.osOverride] when set and non-blank, otherwise the
  /// real device's OS family.
  String get effectiveOs {
    final String? override = _identity.osOverride;
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    return _realDevice?.os ?? '';
  }

  /// [DeviceIdentity.osVersionOverride] when set and non-blank, otherwise
  /// the real device's OS version.
  String get effectiveOsVersion {
    final String? override = _identity.osVersionOverride;
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    return _realDevice?.osVersion ?? '';
  }

  /// The resolved User-Agent (see [DeviceIdentity.userAgent]).
  String get effectiveUserAgent => _identity.userAgent(appVersion);

  /// Headers for a subscription fetch. Always carries `User-Agent`;
  /// `X-HWID` only when [sendHwid]; `X-Device-Model` / `X-Device-OS` /
  /// `x-ver-os` only when the corresponding effective value is non-empty
  /// (an empty value would leak "nothing resolved" to the provider, so it
  /// is omitted instead). The overrides win over the real device values.
  Map<String, String> requestHeaders({required bool sendHwid}) {
    final Map<String, String> headers = <String, String>{
      'User-Agent': effectiveUserAgent,
    };
    if (sendHwid) {
      headers['X-HWID'] = _identity.hwid;
    }
    final String model = effectiveModel;
    if (model.isNotEmpty) {
      headers['X-Device-Model'] = model;
    }
    final String os = effectiveOs;
    if (os.isNotEmpty) {
      headers['X-Device-OS'] = os;
    }
    final String osVersion = effectiveOsVersion;
    if (osVersion.isNotEmpty) {
      headers['x-ver-os'] = osVersion;
    }
    return headers;
  }
}
