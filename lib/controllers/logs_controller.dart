// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../backend/clash_api_client.dart';

/// Severity label used for entries contributed by the app itself (process
/// stdout/stderr, stream errors) as opposed to Clash API log messages.
const String kGhostProcessLogType = 'process';

class LogEntry {
  const LogEntry({
    required this.receivedAt,
    required this.type,
    required this.payload,
  });

  final DateTime receivedAt;

  /// Severity reported by the Clash API (`debug`, `info`, `warning`, `error`)
  /// or [kGhostProcessLogType] for lines coming from the process itself.
  final String type;

  final String payload;
}

/// Collects log lines from both the sing-box process output and the Clash API
/// WebSocket log stream, capped at [maxEntries] entries.
class LogsController extends ChangeNotifier {
  /// Newest entries are appended at the end; the viewer page decides how to
  /// render them.
  static const int maxEntries = 2000;

  final List<LogEntry> _entries = <LogEntry>[];

  /// Unmodifiable chronological view over the buffered entries.
  List<LogEntry> get entries => List<LogEntry>.unmodifiable(_entries);

  String? _streamError;

  /// Last error of the log WebSocket stream, if any (e.g. not connected).
  String? get streamError => _streamError;

  bool _streaming = false;

  /// True while the controller is subscribed to a log stream.
  bool get streaming => _streaming;

  StreamSubscription<ClashLogMessage>? _subscription;

  /// Appends a severity-typed entry, trimming the buffer to [maxEntries].
  void append({
    required String type,
    required String payload,
    DateTime? receivedAt,
  }) {
    if (payload.trim().isEmpty) {
      return;
    }
    _entries.add(
      LogEntry(
        receivedAt: receivedAt ?? DateTime.now(),
        type: type,
        payload: payload.trimRight(),
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    notifyListeners();
  }

  /// Appends a raw line coming from the sing-box process output.
  void appendProcessLine(String line) =>
      append(type: kGhostProcessLogType, payload: line);

  /// Discards all buffered entries.
  void clear() {
    _entries.clear();
    _streamError = null;
    notifyListeners();
  }

  /// Subscribes to the Clash API log stream of [client] at [level].
  /// Any previously attached stream is cancelled first.
  void attachClient(ClashApiClient client, {required String level}) {
    detachClient();
    _streamError = null;
    _streaming = true;
    notifyListeners();
    _subscription = client
        .streamLogs(level: level)
        .listen(
          (ClashLogMessage message) {
            append(type: message.type, payload: message.payload);
          },
          onError: (Object error) {
            _streaming = false;
            _streamError = '$error';
            append(type: 'error', payload: 'log stream error: $error');
          },
          cancelOnError: true,
        );
  }

  /// Cancels the active log stream subscription, if any.
  void detachClient() {
    final StreamSubscription<ClashLogMessage>? subscription = _subscription;
    _subscription = null;
    _streaming = false;
    if (subscription != null) {
      unawaited(subscription.cancel());
      notifyListeners();
    }
  }

  @override
  void dispose() {
    detachClient();
    super.dispose();
  }
}
