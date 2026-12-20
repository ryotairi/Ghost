// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Function type resolving the platform accent color ([Color] or null).
///
/// Tests inject fakes here; production code uses
/// [defaultSystemAccentResolver].
typedef SystemAccentResolver = Future<Color?> Function();

/// MethodChannel registered by `MainActivity` on Android. Methods:
/// `getAccentColor()` -> ARGB int of the Material You accent
/// (`android.R.color.system_accent1_500`, Android 12+) or null.
const MethodChannel _channel = MethodChannel('ghost_proxy/systemui');

/// Reads the platform accent color (Android 12+ Material You
/// `system_accent1_500`).
///
/// Native pipe: the `ghost_proxy/systemui` MethodChannel that
/// `MainActivity` registers; its `getAccentColor` method answers with the
/// ARGB int of `android.R.color.system_accent1_500` on Android 12+ and null
/// on older Android versions.
///
/// Silent-fallback contract: this returns null on every other platform
/// (the guard skips the channel entirely), on older Android versions, and
/// whenever the call fails - including a missing plugin registration
/// ([MissingPluginException], e.g. in tests or early startup), a
/// [PlatformException] from the platform side, or any other throwable from
/// the messenger. Callers therefore treat null as "no platform accent, use
/// the built-in fallback seed" and never need a try/catch around it.
Future<Color?> defaultSystemAccentResolver() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return null;
  }
  try {
    final int? argb = await _channel.invokeMethod<int>('getAccentColor');
    return argb == null ? null : Color(argb);
  } catch (_) {
    // MissingPluginException, PlatformException, messenger failures: all
    // mean "no system accent", which the caller models as null.
    return null;
  }
}
