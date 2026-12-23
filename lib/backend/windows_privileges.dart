// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

/// Runs a short-lived Windows helper and returns its result. Injectable so
/// tests can script the administrator check without a Windows host.
typedef WindowsProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Default [WindowsProcessRunner] backed by `dart:io` [Process.run].
Future<ProcessResult> defaultWindowsProcessRunner(
  String executable,
  List<String> arguments,
) {
  return Process.run(
    executable,
    arguments,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

/// Windows TUN cannot start without an elevated Ghost process. The message is
/// safe to show verbatim in the UI/Logs page.
class WindowsTunException implements Exception {
  const WindowsTunException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Administrator/elevation checks for the Windows TUN mode.
///
/// sing-box needs an elevated process to open wintun and install routes.
/// This deliberately does NOT auto-elevate through `Start-Process -Verb
/// RunAs`: an unprivileged app cannot reliably stop the resulting elevated
/// child again, and UAC behaviour cannot be validated from the current test
/// hosts. Instead the app must be restarted as administrator; proxy mode
/// needs no elevation at all.
class WindowsPrivileges {
  const WindowsPrivileges({this.runner = defaultWindowsProcessRunner});

  final WindowsProcessRunner runner;

  static const String _powerShellCheck =
      '[Security.Principal.WindowsPrincipal]::new('
      '[Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('
      '[Security.Principal.WindowsBuiltInRole]::Administrator)';

  /// Whether the CURRENT Ghost process runs elevated.
  ///
  /// PowerShell's WindowsPrincipal is the primary check: under UAC a
  /// non-elevated admin user's token has the Administrators group as
  /// deny-only, so IsInRole correctly answers false. `net session` is the
  /// fallback for a missing/broken PowerShell; it requires elevation itself.
  Future<bool> isAdministrator() async {
    try {
      final ProcessResult result = await runner('powershell.exe', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        _powerShellCheck,
      ]);
      if (result.exitCode == 0) {
        return '${result.stdout}'.trim().toLowerCase() == 'true';
      }
    } catch (_) {
      // Fall through to net session.
    }
    try {
      final ProcessResult result = await runner('net', const <String>[
        'session',
      ]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Throws [WindowsTunException] unless Ghost is elevated. Called BEFORE
  /// spawning sing-box, so a non-admin TUN attempt never starts a process
  /// that would only fail on wintun/route creation.
  Future<void> ensureAdministrator() async {
    if (await isAdministrator()) {
      return;
    }
    throw const WindowsTunException(
      'TUN mode on Windows needs an elevated Ghost process. Close Ghost, '
      'choose "Run as administrator" and reconnect, or switch to Proxy mode '
      '(no administrator rights needed).',
    );
  }
}
