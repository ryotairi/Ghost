// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Function type opening a URL in the system browser; resolves true when
/// the platform accepted the hand-off, false otherwise. Never throws.
typedef UrlOpener = Future<bool> Function(String url);

/// MethodChannel registered by `MainActivity` (Android) handling `openUrl`.
const MethodChannel _channel = MethodChannel('ghost_proxy/systemui');

/// Opens [url] in the system browser. Only http/https URLs with a host are
/// accepted - anything else (and every platform failure) resolves false;
/// the function NEVER throws, so callers can fire it as fire-and-forget.
///
/// Native pipe:
///  - Android: the `ghost_proxy/systemui` MethodChannel's `openUrl` method
///    (MainActivity; ACTION_VIEW with FLAG_ACTIVITY_NEW_TASK, so it works
///    from the VPN service context too).
///  - iOS/macOS: `/usr/bin/env`-style `open <url>`.
///  - Linux: `xdg-open <url>`.
///  - Windows: `cmd /c start "" <url>` (the empty window title keeps the
///    shell from quoting the URL as a title).
Future<bool> defaultUrlOpener(String url) async {
  if (kIsWeb) {
    return false;
  }
  final Uri? uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  try {
    if (defaultTargetPlatform == TargetPlatform.android) {
      final bool? opened = await _channel.invokeMethod<bool>('openUrl',
          <String, Object?>{'url': url});
      return opened ?? false;
    }
    if (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      await Process.start('open', <String>[url]);
      return true;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await Process.start('cmd', <String>['/c', 'start', '', url]);
      return true;
    }
    // Everything else (Linux incl. embedded targets): the xdg-open contract.
    await Process.start('xdg-open', <String>[url]);
    return true;
  } catch (_) {
    // MissingPluginException / ProcessException / platform errors: the
    // caller models every failure as "did not open".
    return false;
  }
}
