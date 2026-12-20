// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';

import '../backend/app_settings.dart';
import '../controllers/settings_controller.dart';

/// The WARP card at the top of the settings Routes tab: the persisted
/// Cloudflare WARP exit ([WarpSettings]) driving the connect-time config
/// merge (ensureWarpConfig, lib/backend/config_merge.dart).
///
/// When enabled AND configured, every proxied connection is re-routed so
/// the chain becomes client -> proxy -> WARP -> internet - including the
/// connections the routing rules (and per-profile rules) send through a
/// proxy; direct and block rules are unchanged. Every mutation persists
/// immediately through [SettingsController] and applies on the next
/// reconnect.
///
/// The Generate button is intentionally engine-native: it only marks the
/// WARP exit configured and bumps [WarpSettings.generation]; there is NO
/// Dart-side network registration here. sing-box generates and caches the
/// Cloudflare credentials on the first connection through the selected
/// proxy (per-transport cache_file flags), so the snackbar after
/// generating only announces that behavior.
///
/// The card is stateful only for the optional endpoint/port/SNI
/// [TextEditingController]s: they are created once in [initState], so
/// provider-driven rebuilds never reset the typed text or the cursor.
/// Everything else (the enable switch, the transport dropdowns) reads the
/// watched settings directly and stays in sync after every update.
class WarpSettingsCard extends StatefulWidget {
  const WarpSettingsCard({super.key});

  @override
  State<WarpSettingsCard> createState() => _WarpSettingsCardState();
}

class _WarpSettingsCardState extends State<WarpSettingsCard> {
  late final TextEditingController _endpointController;
  late final TextEditingController _portController;
  late final TextEditingController _sniController;

  /// Inline validation errors for the optional endpoint/port fields; null
  /// while the field is valid (or blank - blanks are always valid).
  String? _endpointError;
  String? _portError;

  @override
  void initState() {
    super.initState();
    final WarpSettings warp = context.read<SettingsController>().settings.warp;
    _endpointController = TextEditingController(text: warp.endpoint);
    // Port 0 is the persisted "automatic" marker; the field shows blank.
    _portController = TextEditingController(
      text: warp.port == 0 ? '' : warp.port.toString(),
    );
    _sniController = TextEditingController(text: warp.masqueSni);
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _portController.dispose();
    _sniController.dispose();
    super.dispose();
  }

  /// Replaces the persisted [WarpSettings] with [warp], leaving every
  /// other [AppSettings] field untouched.
  Future<void> _saveWarp(WarpSettings warp) async {
    final SettingsController controller = context.read<SettingsController>();
    await controller.update(controller.settings.copyWith(warp: warp));
  }

  /// Persists the enable switch (only reachable once configured).
  Future<void> _saveEnabled(bool value) async {
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(controller.settings.warp.copyWith(enabled: value));
  }

  /// Persists the transport mode dropdown selection.
  Future<void> _saveMode(String mode) async {
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(controller.settings.warp.copyWith(mode: mode));
  }

  /// Persists the MASQUE HTTP transport (h3/h2).
  Future<void> _saveTransport(String httpMode) async {
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(
      controller.settings.warp.copyWith(masqueHttpMode: httpMode),
    );
  }

  /// Endpoint edits: blank or a numeric IPv4/IPv6 address persists
  /// immediately; anything else shows an inline error and is NOT
  /// persisted (the previous value stays in storage until fixed).
  Future<void> _saveEndpoint() async {
    final String text = _endpointController.text.trim();
    if (text.isNotEmpty && InternetAddress.tryParse(text) == null) {
      setState(() => _endpointError = context.l10n.settingsWarpEndpointError);
      return;
    }
    if (_endpointError != null) {
      setState(() => _endpointError = null);
    }
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(controller.settings.warp.copyWith(endpoint: text));
  }

  /// Port edits: blank persists 0 (the automatic marker), 1..65535
  /// persists as-is; anything else shows an inline error and is NOT
  /// persisted.
  Future<void> _savePort() async {
    final String text = _portController.text.trim();
    if (text.isEmpty) {
      if (_portError != null) {
        setState(() => _portError = null);
      }
      final SettingsController controller = context.read<SettingsController>();
      await _saveWarp(controller.settings.warp.copyWith(port: 0));
      return;
    }
    final int? port = int.tryParse(text);
    if (port == null || port < 1 || port > 65535) {
      setState(() => _portError = context.l10n.settingsWarpPortError);
      return;
    }
    if (_portError != null) {
      setState(() => _portError = null);
    }
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(controller.settings.warp.copyWith(port: port));
  }

  /// SNI edits persist the trimmed text (no validation here - the MASQUE
  /// TLS server_name is checked by the engine's config step at connect
  /// time).
  Future<void> _saveSni() async {
    final SettingsController controller = context.read<SettingsController>();
    await _saveWarp(
      controller.settings.warp.copyWith(masqueSni: _sniController.text.trim()),
    );
  }

  /// Marks the WARP exit configured and bumps the generation for a fresh
  /// engine-side registration/cache identity, keeping every other setting
  /// (including the enabled flag) untouched. Deliberately no network
  /// here: sing-box generates and caches the Cloudflare credentials on
  /// the first connection, which the snackbar announces.
  Future<void> _generate() async {
    final SettingsController controller = context.read<SettingsController>();
    final WarpSettings warp = controller.settings.warp;
    await _saveWarp(
      warp.copyWith(configured: true, generation: warp.generation + 1),
    );
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.settingsWarpGenerated)),
      );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final WarpSettings warp = context.watch<SettingsController>().settings.warp;
    final bool masque = warp.isMasque;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(context.l10n.settingsWarpTitle, style: textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(
              context.l10n.settingsWarpDescription,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.l10n.settingsWarpEnable),
              subtitle: warp.configured
                  ? null
                  : Text(context.l10n.settingsWarpGenerateFirst),
              value: warp.enabled,
              // WARP cannot be enabled before a config exists: the
              // settings loader would discard enabled-without-configured.
              onChanged: warp.configured
                  ? (bool value) => _saveEnabled(value)
                  : null,
            ),
            DropdownButtonFormField<String>(
              initialValue: warp.mode,
              decoration: InputDecoration(
                labelText: context.l10n.settingsWarpMode,
              ),
              items: <DropdownMenuItem<String>>[
                for (final String mode in WarpSettings.modes)
                  DropdownMenuItem<String>(
                    value: mode,
                    child: Text(_modeLabel(mode)),
                  ),
              ],
              onChanged: (String? mode) {
                if (mode == null) {
                  return;
                }
                _saveMode(mode);
              },
            ),
            if (masque) ...<Widget>[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: warp.masqueHttpMode,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsWarpTransport,
                ),
                items: <DropdownMenuItem<String>>[
                  for (final String httpMode in WarpSettings.masqueHttpModes)
                    DropdownMenuItem<String>(
                      value: httpMode,
                      child: Text(_transportLabel(httpMode)),
                    ),
                ],
                onChanged: (String? httpMode) {
                  if (httpMode == null) {
                    return;
                  }
                  _saveTransport(httpMode);
                },
              ),
            ],
            const SizedBox(height: 8),
            Text(
              context.l10n.settingsWarpUpstreamNote,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _endpointController,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.l10n.settingsWarpEndpoint,
                helperText: context.l10n.settingsWarpEndpointHelper,
                errorText: _endpointError,
              ),
              onChanged: (String value) => _saveEndpoint(),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _portController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: context.l10n.settingsWarpPort,
                helperText: context.l10n.settingsWarpPortHelper,
                errorText: _portError,
              ),
              onChanged: (String value) => _savePort(),
            ),
            if (masque) ...<Widget>[
              const SizedBox(height: 16),
              TextField(
                controller: _sniController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsWarpSni,
                ),
                onChanged: (String value) => _saveSni(),
              ),
            ],
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _generate,
                icon: const Icon(Icons.refresh),
                label: Text(
                  warp.configured
                      ? context.l10n.settingsWarpRegenerate
                      : context.l10n.settingsWarpGenerate,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.settingsWarpApplyNote,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Dropdown label for one of [WarpSettings.modes] (the transport names
  /// stay protocol literals).
  String _modeLabel(String mode) {
    switch (mode) {
      case 'masque':
        return 'MASQUE';
      default:
        return 'WireGuard';
    }
  }

  /// Dropdown label for one of [WarpSettings.masqueHttpModes].
  String _transportLabel(String httpMode) {
    switch (httpMode) {
      case 'h2':
        return 'HTTP/2 (TCP)';
      default:
        return 'HTTP/3 (QUIC/UDP)';
    }
  }
}
