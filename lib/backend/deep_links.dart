// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:flutter/services.dart';

import 'ghost_crypt.dart';

/// Native Android deep-link surface (`ghost_proxy/deeplinks`): MainActivity
/// buffers a `ghost://add/...` launch intent and replays it when Dart
/// starts listening, then pushes later intents from onNewIntent.
const EventChannel _deepLinkChannel = EventChannel('ghost_proxy/deeplinks');

/// Stream of raw `ghost://add/...` URIs (Android only; missing on desktop).
Stream<String> ghostDeepLinks() {
  return _deepLinkChannel.receiveBroadcastStream().map(
    (Object? event) => '$event',
  );
}

/// Unwraps one `ghost://add/<link or base64/base64url>` deep link into the
/// importable payload, or returns null when [raw] is not an add link.
///
/// The payload may be:
///  - a direct subscription/proxy link (`https://...`, `ghost://crypt1/...`);
///  - its standard base64 or base64url encoding (padding optional).
String? decodeGhostAddDeepLink(String raw) {
  final String value = raw.trim();
  const String prefix = 'ghost://add/';
  if (!value.toLowerCase().startsWith(prefix)) {
    return null;
  }
  String payload = value.substring(prefix.length);
  if (payload.isEmpty) {
    return null;
  }
  // Android may percent-encode reserved characters in the path.
  try {
    payload = Uri.decodeFull(payload);
  } on Object {
    // Keep the raw payload; base64/link validation reports the real error.
  }
  if (_looksLikeImportInput(payload)) {
    return payload;
  }
  try {
    final String decoded = utf8.decode(decodeGhostCryptBase64(payload)).trim();
    if (decoded.isNotEmpty) {
      return decoded;
    }
  } on Object {
    // Not base64: let the add dialog validate the literal payload.
  }
  return payload;
}

bool _looksLikeImportInput(String value) {
  final String lower = value.toLowerCase();
  return lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('ghost://');
}
