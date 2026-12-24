// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';

import '../backend/device_identity.dart';
import 'desktop_content.dart';
import 'settings_section.dart';
import 'shell_navigation.dart';

/// Device identity page (settings menu "Device identity"): shows the
/// generated HWID with copy/reset, the model/OS/OS-version overrides
/// (empty field = the real device value) and the subscription User-Agent
/// override with quick templates.
///
/// Everything is read from and persisted through the watched
/// [DeviceIdentityController]. The [TextEditingController]s are created
/// ONCE in [initState] from [DeviceIdentityController.identity] (the same
/// pattern as lib/pages/settings_warp_card.dart), so provider-driven
/// rebuilds after every persisted change never re-seed the fields - the
/// typed text and cursor survive, and `onChanged` persists each keystroke
/// immediately.
class SettingsDeviceIdentityPage extends StatefulWidget {
  const SettingsDeviceIdentityPage({super.key});

  @override
  State<SettingsDeviceIdentityPage> createState() =>
      _SettingsDeviceIdentityPageState();
}

class _SettingsDeviceIdentityPageState
    extends State<SettingsDeviceIdentityPage> {
  late final TextEditingController _modelController;
  late final TextEditingController _osController;
  late final TextEditingController _osVersionController;
  late final TextEditingController _userAgentController;

  /// The literals rendered by the User-Agent template chips; tapping one
  /// fills the field and persists it verbatim as the override.
  static const List<String> _userAgentTemplates = <String>[
    'Ghost/<version>',
    'Happ/4.13.0',
  ];

  @override
  void initState() {
    super.initState();
    // Controllers are seeded exactly once from the persisted identity;
    // a rebuild (e.g. after every `update`) must not clobber typing.
    final DeviceIdentity identity = context
        .read<DeviceIdentityController>()
        .identity;
    _modelController = TextEditingController(
      text: identity.modelOverride ?? '',
    );
    _osController = TextEditingController(text: identity.osOverride ?? '');
    _osVersionController = TextEditingController(
      text: identity.osVersionOverride ?? '',
    );
    _userAgentController = TextEditingController(
      text: identity.userAgentOverride ?? '',
    );
  }

  @override
  void dispose() {
    _modelController.dispose();
    _osController.dispose();
    _osVersionController.dispose();
    _userAgentController.dispose();
    super.dispose();
  }

  /// Copies the generated HWID to the platform clipboard and confirms it
  /// with a snackbar.
  Future<void> _copyHwid(BuildContext context) async {
    final DeviceIdentityController controller = context
        .read<DeviceIdentityController>();
    final String hwid = controller.identity.hwid;
    await Clipboard.setData(ClipboardData(text: hwid));
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.settingsDeviceHwidCopied)),
      );
  }

  /// Confirm dialog + reset: draws a brand-new random HWID (overrides are
  /// untouched) through the controller, which persists it. Warns first,
  /// because subscription providers that bind accounts to the old HWID
  /// may treat the reset device as unknown.
  Future<void> _resetHwid(BuildContext context) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.settingsDeviceHwidResetTitle),
        content: Text(dialogContext.l10n.settingsDeviceHwidResetBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.settingsDeviceHwidReset),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    final DeviceIdentityController controller = context
        .read<DeviceIdentityController>();
    await controller.resetHwid();
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.settingsDeviceHwidResetDone)),
      );
  }

  /// One override-line edit: a blank/whitespace text persists the clear
  /// flag (the override is removed so the real device value wins again),
  /// anything else persists as the trimmed override.
  Future<void> _saveOverride(
    DeviceIdentity identity, {
    String? modelOverride,
    String? osOverride,
    String? osVersionOverride,
    String? userAgentOverride,
  }) async {
    final DeviceIdentityController controller = context
        .read<DeviceIdentityController>();
    await controller.update(
      identity.copyWith(
        modelOverride: modelOverride,
        clearModelOverride:
            modelOverride != null && modelOverride.trim().isEmpty,
        osOverride: osOverride,
        clearOsOverride: osOverride != null && osOverride.trim().isEmpty,
        osVersionOverride: osVersionOverride,
        clearOsVersionOverride:
            osVersionOverride != null && osVersionOverride.trim().isEmpty,
        userAgentOverride: userAgentOverride,
        clearUserAgentOverride:
            userAgentOverride != null && userAgentOverride.trim().isEmpty,
      ),
    );
  }

  /// Fills the User-Agent field with [template] and persists it as the
  /// override. Called from the template chips' `onPressed` - the field's
  /// own text change does not reach [onChanged] (the change is
  /// programmatic), so the persistence below is what stores the template.
  Future<void> _applyTemplate(DeviceIdentity identity, String template) async {
    setState(() {
      _userAgentController.text = template;
    });
    await _saveOverride(identity, userAgentOverride: template);
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final DeviceIdentityController controller = context
        .watch<DeviceIdentityController>();
    final DeviceIdentity identity = controller.identity;
    final String hwid = identity.hwid;
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context),
        title: Text(context.l10n.settingsDeviceIdentity),
      ),
      body: DesktopContent(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            16,
            16,
            16,
            shellFloatingPanelClearance,
          ),
          children: <Widget>[
            // Hardware ID section: the generated HWID with copy and reset.
            SettingsSection(
              title: context.l10n.settingsDeviceHwidSection,
              children: <Widget>[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.l10n.settingsDeviceHwid),
                  subtitle: Text(
                    hwid,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  trailing: IconButton(
                    tooltip: context.l10n.settingsDeviceHwidCopy,
                    icon: const Icon(Icons.copy),
                    onPressed: () => _copyHwid(context),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    context.l10n.settingsDeviceHwidSubtitle,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: FilledButton.tonalIcon(
                      onPressed: () => _resetHwid(context),
                      icon: const Icon(Icons.restart_alt),
                      label: Text(context.l10n.settingsDeviceHwidReset),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: settingsSectionGap),
            // Device values section: the model/OS/OS-version overrides.
            SettingsSection(
              title: context.l10n.settingsDeviceSection,
              children: <Widget>[
                TextField(
                  controller: _modelController,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsDeviceModel,
                    hintText: controller.realDevice?.model ?? '',
                    helperText: context.l10n.settingsDeviceOverrideHint,
                  ),
                  onChanged: (String value) =>
                      _saveOverride(identity, modelOverride: value.trim()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _osController,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsDeviceOs,
                    hintText: controller.realDevice?.os ?? '',
                    helperText: context.l10n.settingsDeviceOverrideHint,
                  ),
                  onChanged: (String value) =>
                      _saveOverride(identity, osOverride: value.trim()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _osVersionController,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsDeviceOsVersion,
                    hintText: controller.realDevice?.osVersion ?? '',
                    helperText: context.l10n.settingsDeviceOverrideHint,
                  ),
                  onChanged: (String value) =>
                      _saveOverride(identity, osVersionOverride: value.trim()),
                ),
              ],
            ),
            const SizedBox(height: settingsSectionGap),
            // User-Agent section: override (or default), quick templates and
            // the actually-sent value.
            SettingsSection(
              title: context.l10n.settingsDeviceUserAgentSection,
              children: <Widget>[
                TextField(
                  controller: _userAgentController,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsDeviceUserAgent,
                    hintText: controller.effectiveUserAgent,
                    helperText: context.l10n.settingsDeviceUserAgentHelper,
                  ),
                  onChanged: (String value) =>
                      _saveOverride(identity, userAgentOverride: value.trim()),
                ),
                const SizedBox(height: 12),
                Text(
                  context.l10n.settingsDeviceUserAgentTemplates,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final String template in _userAgentTemplates)
                        ActionChip(
                          label: Text(template),
                          onPressed: () => _applyTemplate(identity, template),
                        ),
                    ],
                  ),
                ),
                if (identity.userAgentOverride != null &&
                    identity.userAgentOverride!.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.settingsDeviceUserAgentResolved(
                      controller.effectiveUserAgent,
                    ),
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
