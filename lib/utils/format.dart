// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

/// Formatting helpers shared by the ghost GUI pages.

library;

const List<String> _byteUnits = <String>['B', 'kB', 'MB', 'GB', 'TB', 'PB'];

/// Formats a byte count for display, e.g. `1536` -> `1.5 kB`.
String formatBytes(int bytes) {
  double value = bytes.toDouble();
  int unitIndex = 0;
  while (value >= 1024 && unitIndex < _byteUnits.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final String amount = unitIndex == 0
      ? value.round().toString()
      : value.toStringAsFixed(value >= 100 ? 0 : 1);
  return '$amount ${_byteUnits[unitIndex]}';
}

/// Formats a bytes-per-second rate, e.g. `10240` -> `10.0 kB/s`.
String formatRate(int bytesPerSecond) => '${formatBytes(bytesPerSecond)}/s';

String _twoDigits(int value) => value.toString().padLeft(2, '0');

/// Formats [duration] as `H:MM:SS`, e.g. connect uptime.
String formatUptime(Duration duration) {
  final int hours = duration.inHours;
  final int minutes = duration.inMinutes % 60;
  final int seconds = duration.inSeconds % 60;
  return '$hours:${_twoDigits(minutes)}:${_twoDigits(seconds)}';
}

/// Formats a timestamp as `HH:MM:SS` for log lines.
String formatTimestamp(DateTime time) {
  final Duration offset = time.timeZoneOffset;
  final int localMs = time.millisecondsSinceEpoch + offset.inMilliseconds;
  final DateTime local = DateTime.fromMillisecondsSinceEpoch(
    localMs,
    isUtc: true,
  );
  return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}:'
      '${_twoDigits(local.second)}';
}

/// Formats an ISO-8601 date string as a short local date + time,
/// e.g. `2026-01-01 12:34`. Returns `'-'` when unparseable.
String formatDateTime(String? iso8601) {
  final DateTime? parsed = iso8601 == null ? null : DateTime.tryParse(iso8601);
  if (parsed == null) {
    return '-';
  }
  return '${parsed.year}-${_twoDigits(parsed.month)}-'
      '${_twoDigits(parsed.day)} ${_twoDigits(parsed.hour)}:'
      '${_twoDigits(parsed.minute)}';
}
