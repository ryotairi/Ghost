// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';

import '../backend/routing_rule.dart';
import '../backend/routing_rules_codec.dart';
import '../controllers/settings_controller.dart';
import '../theme.dart';
import 'settings_section.dart';
import 'settings_warp_card.dart';
import 'shell_navigation.dart';

/// The Routes tab of the settings page: the WARP exit card ([WarpSettingsCard])
/// at the top, then the user routing rules (Exclave style), listed in
/// priority order - the first entry matches first.
///
/// Enabled rules are inserted above the profile's own rules at connect
/// time on BOTH platforms (ensureUserRouteRules, lib/backend/
/// config_merge.dart): every edit applies on the next reconnect. Every
/// mutation persists immediately through [SettingsController] (`copyWith`
/// + update).
class SettingsRoutesTab extends StatefulWidget {
  const SettingsRoutesTab({super.key});

  @override
  State<SettingsRoutesTab> createState() => _SettingsRoutesTabState();
}

class _SettingsRoutesTabState extends State<SettingsRoutesTab> {
  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final List<RoutingRule> rules = context
        .watch<SettingsController>()
        .settings
        .routingRules;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        shellFloatingPanelClearance,
      ),
      children: <Widget>[
        const WarpSettingsCard(),
        const SizedBox(height: settingsSectionGap),
        Text(
          context.l10n.settingsRoutesDescription,
          style: textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        OverflowBar(
          alignment: MainAxisAlignment.start,
          spacing: 8,
          overflowAlignment: OverflowBarAlignment.start,
          overflowSpacing: 8,
          children: <Widget>[
            TextButton.icon(
              onPressed: _openEditor,
              icon: const Icon(Icons.add),
              label: Text(context.l10n.settingsRoutesAddRule),
            ),
            TextButton.icon(
              onPressed: _exportRules,
              icon: const Icon(Icons.file_upload_outlined),
              label: Text(context.l10n.settingsAppsExportButton),
            ),
            TextButton.icon(
              onPressed: _importRules,
              icon: const Icon(Icons.file_download_outlined),
              label: Text(context.l10n.settingsAppsImportButton),
            ),
          ],
        ),
        for (int i = 0; i < rules.length; i++)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _buildRuleCard(rules[i], i, rules.length, colorScheme),
          ),
      ],
    );
  }

  /// One rule card: title (name or auto-summary), the action chip, a
  /// compact matcher summary and the row controls (enabled switch, edit,
  /// delete, up/down reorder).
  Widget _buildRuleCard(
    RoutingRule rule,
    int index,
    int count,
    ColorScheme colorScheme,
  ) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _ruleTitle(rule),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: rule.enabled
                        ? null
                        : TextStyle(color: colorScheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 8),
                _ActionChip(action: rule.action),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _ruleSummary(rule),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            Row(
              children: <Widget>[
                Tooltip(
                  message: context.l10n.settingsRoutesEnabledTooltip,
                  child: Switch(
                    value: rule.enabled,
                    onChanged: (bool value) => _toggleRule(index, value),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.settingsRoutesEditRule,
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _editRule(rule, index),
                ),
                IconButton(
                  tooltip: context.l10n.settingsRoutesDeleteRule,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _removeRule(index),
                ),
                IconButton(
                  tooltip: context.l10n.settingsRoutesMoveUp,
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: index > 0 ? () => _moveRule(index, -1) : null,
                ),
                IconButton(
                  tooltip: context.l10n.settingsRoutesMoveDown,
                  icon: const Icon(Icons.arrow_downward),
                  onPressed: index < count - 1
                      ? () => _moveRule(index, 1)
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The row title: the name, falling back to the first domain/cidr
  /// matcher, else 'match all'.
  String _ruleTitle(RoutingRule rule) {
    final String name = rule.name.trim();
    if (name.isNotEmpty) {
      return name;
    }
    if (rule.domains.isNotEmpty) {
      return rule.domains.first;
    }
    if (rule.ipCidrs.isNotEmpty) {
      return rule.ipCidrs.first;
    }
    return context.l10n.settingsRoutesMatchAll;
  }

  /// Compact matcher summary: the non-empty matcher fields joined;
  /// 'match all' when every matcher field is empty.
  String _ruleSummary(RoutingRule rule) {
    final List<String> parts = <String>[
      if (rule.domains.isNotEmpty)
        context.l10n.settingsRoutesSummaryDomains(rule.domains.join(', ')),
      if (rule.ipCidrs.isNotEmpty)
        context.l10n.settingsRoutesSummaryIp(rule.ipCidrs.join(', ')),
      if (rule.ports.trim().isNotEmpty)
        context.l10n.settingsRoutesSummaryPorts(rule.ports.trim()),
      if (rule.network.isNotEmpty)
        context.l10n.settingsRoutesSummaryNet(rule.network),
      if (rule.protocol.isNotEmpty)
        context.l10n.settingsRoutesSummaryProto(rule.protocol),
      if (rule.packages.isNotEmpty)
        context.l10n.settingsRoutesSummaryApps(rule.packages.join(', ')),
    ];
    return parts.isEmpty
        ? context.l10n.settingsRoutesMatchAll
        : parts.join(' | ');
  }

  /// Persists [rules] through the settings controller.
  Future<void> _persistRules(List<RoutingRule> rules) async {
    final SettingsController controller = context.read<SettingsController>();
    await controller.update(controller.settings.copyWith(routingRules: rules));
  }

  /// Flips a rule's enabled flag and persists immediately.
  Future<void> _toggleRule(int index, bool enabled) async {
    final SettingsController controller = context.read<SettingsController>();
    final List<RoutingRule> current = controller.settings.routingRules;
    if (index < 0 || index >= current.length) {
      return; // Settings changed elsewhere; the row is stale.
    }
    final List<RoutingRule> rules = <RoutingRule>[
      for (int i = 0; i < current.length; i++)
        i == index ? current[i].copyWith(enabled: enabled) : current[i],
    ];
    await _persistRules(rules);
  }

  /// Removes the rule at [index] and persists.
  Future<void> _removeRule(int index) async {
    final SettingsController controller = context.read<SettingsController>();
    final List<RoutingRule> rules = <RoutingRule>[
      ...controller.settings.routingRules,
    ];
    if (index < 0 || index >= rules.length) {
      return; // Settings changed elsewhere; the row is stale.
    }
    rules.removeAt(index);
    await _persistRules(rules);
  }

  /// Moves [index] by [delta] (-1 up, +1 down) within the priority list
  /// (the swap IS the new priority) and persists.
  Future<void> _moveRule(int index, int delta) async {
    final SettingsController controller = context.read<SettingsController>();
    final List<RoutingRule> rules = <RoutingRule>[
      ...controller.settings.routingRules,
    ];
    final int target = index + delta;
    if (index < 0 || target < 0 || target >= rules.length) {
      return;
    }
    final RoutingRule moved = rules.removeAt(index);
    rules.insert(target, moved);
    await _persistRules(rules);
  }

  /// Exports every current rule as `ghost_routing_rules.json` through the
  /// native save dialog (encodeRoutingRules). A null destination URI means
  /// the user cancelled: no snackbar, no error; picker/codec failures show
  /// the error snackbar instead of crashing.
  Future<void> _exportRules() async {
    // Captured before the picker await: the snackbar is shown even after
    // the async gap via the state object, not through the build context.
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final List<RoutingRule> rules = context
        .read<SettingsController>()
        .settings
        .routingRules;
    final Uint8List bytes = Uint8List.fromList(
      utf8.encode(encodeRoutingRules(rules)),
    );
    try {
      final Uri? destination = await FilePicker.saveFile(
        fileName: 'ghost_routing_rules.json',
        bytes: bytes,
        mimeType: 'application/json',
      );
      if (destination == null) {
        // Cancelled in the save dialog: no snackbar, no error.
        return;
      }
      if (!mounted) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.settingsRoutesExported)),
        );
    } catch (error) {
      if (!mounted) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.settingsRoutesExportFailed('$error')),
          ),
        );
    }
  }

  /// Imports rules from a picker-selected JSON file (decodeRoutingRules):
  /// only rules not already present (structural equality) are appended,
  /// duplicates within the imported list collapse too, and the merged list
  /// persists once. A null picked file means cancelled; picker/file/codec
  /// failures show the error snackbar instead of crashing.
  Future<void> _importRules() async {
    // Captured before the async gaps (see _exportRules); the controller is
    // the provider singleton, so its `.settings` read below after the gaps
    // sees the latest list without touching the build context.
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final SettingsController controller = context.read<SettingsController>();
    List<RoutingRule> imported;
    try {
      final PlatformFile? picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: <String>['json'],
      );
      if (picked == null) {
        // Cancelled in the picker: no snackbar, no error.
        return;
      }
      imported = decodeRoutingRules(utf8.decode(await picked.readAsBytes()));
    } catch (error) {
      if (!mounted) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.settingsRoutesImportFailed('$error')),
          ),
        );
      return;
    }
    // Merge against the controller's LATEST rules (read after the async
    // gaps): append only rules not already present, collapsing duplicates
    // within the imported list as well.
    final List<RoutingRule> merged = <RoutingRule>[
      ...controller.settings.routingRules,
    ];
    final Set<RoutingRule> seen = <RoutingRule>{...merged};
    int added = 0;
    for (final RoutingRule rule in imported) {
      if (seen.add(rule)) {
        merged.add(rule);
        added++;
      }
    }
    if (!mounted) {
      return;
    }
    await _persistRules(merged);
    if (!mounted) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.settingsRoutesImported(added))),
      );
  }

  /// Opens the shared rule editor for a NEW rule (the result is appended
  /// at the end of the list, i.e. lowest priority).
  Future<void> _openEditor() async {
    await _openRuleEditor(initial: null, index: null);
  }

  /// Opens the shared rule editor for an EXISTING rule (the result
  /// replaces it at [index]). Cancel keeps the list untouched.
  Future<void> _editRule(RoutingRule initial, int index) async {
    await _openRuleEditor(initial: initial, index: index);
  }

  /// Shows the shared editor; a non-null result is put back in the
  /// persisted list (replacing the edited rule or appended) atomically.
  Future<void> _openRuleEditor({
    required RoutingRule? initial,
    required int? index,
  }) async {
    final RoutingRule? result = await showDialog<RoutingRule>(
      context: context,
      builder: (BuildContext dialogContext) =>
          _RuleEditorDialog(initial: initial),
    );
    if (!mounted || result == null) {
      return;
    }
    final SettingsController controller = context.read<SettingsController>();
    final List<RoutingRule> rules = <RoutingRule>[
      ...controller.settings.routingRules,
    ];
    if (index != null && index >= 0 && index < rules.length) {
      rules[index] = result;
    } else {
      rules.add(result);
    }
    await controller.update(controller.settings.copyWith(routingRules: rules));
  }
}

/// A small action chip with a distinct color per action: proxy (primary),
/// direct (tertiary), block (error).
class _ActionChip extends StatelessWidget {
  const _ActionChip({required this.action});

  final String action;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    Color background;
    Color foreground;
    switch (action) {
      case 'direct':
        background = colorScheme.tertiaryContainer;
        foreground = colorScheme.onTertiaryContainer;
      case 'block':
        background = colorScheme.errorContainer;
        foreground = colorScheme.onErrorContainer;
      default:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
    }
    return Chip(
      label: Text(
        action,
        style: TextStyle(
          color: foreground,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: 8),
      visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: background,
      side: BorderSide.none,
    );
  }
}

/// Shared rule editor dialog for ADD and EDIT: name (optional), action,
/// the proxy-profile picker and the per-rule WARP policy dropdown
/// (both proxy-action only; direct/block rules reset both to their
/// defaults, like the outbound they resolve to ignores them), and the
/// matcher fields
/// (domains, IP CIDRs, ports, network, protocol, packages). Save trims,
/// splits the comma fields into lists (dropping
/// blanks) and pops the built [RoutingRule]; Cancel discards. No other
/// validation - the shape of every field is checked by sing-box's own
/// config check at connect time.
class _RuleEditorDialog extends StatefulWidget {
  const _RuleEditorDialog({required this.initial});

  /// The rule being edited, or null when adding a new one.
  final RoutingRule? initial;

  @override
  State<_RuleEditorDialog> createState() => _RuleEditorDialogState();
}

class _RuleEditorDialogState extends State<_RuleEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _domainsController;
  late final TextEditingController _cidrsController;
  late final TextEditingController _portsController;
  late final TextEditingController _packagesController;
  late String _action;
  late String _network;
  late String _protocol;
  late String _profileId;
  late String _warpMode;

  @override
  void initState() {
    super.initState();
    final RoutingRule initial = widget.initial ?? const RoutingRule();
    _nameController = TextEditingController(text: initial.name);
    _domainsController = TextEditingController(
      text: initial.domains.join(', '),
    );
    _cidrsController = TextEditingController(text: initial.ipCidrs.join(', '));
    _portsController = TextEditingController(text: initial.ports);
    _packagesController = TextEditingController(
      text: initial.packages.join(', '),
    );
    _action = RoutingRule.actions.contains(initial.action)
        ? initial.action
        : RoutingRule.defaultAction;
    _network = RoutingRule.networks.contains(initial.network)
        ? initial.network
        : '';
    _protocol = RoutingRule.protocols.contains(initial.protocol)
        ? initial.protocol
        : '';
    _profileId = initial.profileId;
    _warpMode = RoutingRule.warpModes.contains(initial.warpMode)
        ? initial.warpMode
        : RoutingRule.defaultWarpMode;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _domainsController.dispose();
    _cidrsController.dispose();
    _portsController.dispose();
    _packagesController.dispose();
    super.dispose();
  }

  /// Splits a comma-separated field into a trimmed, order-preserving
  /// deduped entry list, dropping blanks.
  static List<String> _listFromCommas(String text) {
    final List<String> entries = <String>[];
    for (final String part in text.split(',')) {
      final String entry = part.trim();
      if (entry.isEmpty || entries.contains(entry)) {
        continue;
      }
      entries.add(entry);
    }
    return entries;
  }

  /// The dropdown label of a per-rule WARP policy value (the raw values
  /// are the RoutingRule.warpModes entries, never displayed verbatim).
  String _warpModeLabel(String mode) {
    switch (mode) {
      case 'off':
        return context.l10n.settingsRoutesWarpOff;
      case 'on':
        return context.l10n.settingsRoutesWarpOn;
      default:
        return context.l10n.settingsRoutesWarpDefault;
    }
  }

  /// Closes with the built rule: trims every text field, splits the comma
  /// fields into lists (dropping blanks) and copies the edited rule with
  /// the fields replaced (a new rule starts enabled). 'direct'/'block'
  /// rules reset the profile target AND the per-rule WARP policy (only
  /// 'proxy'-routed rules can be WARP-wrapped), like the outbound they
  /// resolve to ignores both.
  void _save() {
    final RoutingRule base = widget.initial ?? const RoutingRule();
    final RoutingRule rule = base.copyWith(
      name: _nameController.text.trim(),
      action: _action,
      domains: _listFromCommas(_domainsController.text),
      ipCidrs: _listFromCommas(_cidrsController.text),
      ports: _portsController.text.trim(),
      network: _network,
      protocol: _protocol,
      packages: _listFromCommas(_packagesController.text),
      profileId: _action == 'proxy' ? _profileId : '',
      warpMode: _action == 'proxy' ? _warpMode : RoutingRule.defaultWarpMode,
    );
    Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.initial == null
            ? context.l10n.settingsRoutesAddRule
            : context.l10n.settingsRoutesEditRule,
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsRoutesNameLabel,
                  prefixIcon: const Icon(Icons.label_outline),
                ),
              ),
              const SizedBox(height: 16),
              SegmentedButton<String>(
                segments: <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: 'proxy',
                    icon: const Icon(Icons.public),
                    label: Text(context.l10n.settingsRoutesActionProxy),
                  ),
                  ButtonSegment<String>(
                    value: 'direct',
                    icon: const Icon(Icons.arrow_outward),
                    label: Text(context.l10n.settingsRoutesActionDirect),
                  ),
                  ButtonSegment<String>(
                    value: 'block',
                    icon: const Icon(Icons.block),
                    label: Text(context.l10n.settingsRoutesActionBlock),
                  ),
                ],
                selected: <String>{_action},
                onSelectionChanged: (Set<String> selection) {
                  setState(() => _action = selection.first);
                },
              ),
              const SizedBox(height: 16),
              if (_action == 'proxy') ...<Widget>[
                DropdownButtonFormField<String>(
                  initialValue: _profileId,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsRoutesProfileLabel,
                  ),
                  items: <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(
                      value: '',
                      child: Text(context.l10n.settingsRoutesProfileActive),
                    ),
                    for (final Profile profile
                        in context.read<ProfilesController>().profiles)
                      DropdownMenuItem<String>(
                        value: profile.id,
                        child: Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    // A persisted profile id that no longer exists keeps
                    // its raw value selectable (stale rule stays honest).
                    if (_profileId.isNotEmpty &&
                        !context.read<ProfilesController>().profiles.any(
                          (Profile profile) => profile.id == _profileId,
                        ))
                      DropdownMenuItem<String>(
                        value: _profileId,
                        child: Text(_profileId),
                      ),
                  ],
                  onChanged: (String? value) {
                    if (value == null) {
                      return;
                    }
                    setState(() => _profileId = value);
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _warpMode,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsRoutesWarpLabel,
                  ),
                  items: <DropdownMenuItem<String>>[
                    for (final String mode in RoutingRule.warpModes)
                      DropdownMenuItem<String>(
                        value: mode,
                        child: Text(_warpModeLabel(mode)),
                      ),
                  ],
                  onChanged: (String? value) {
                    if (value == null) {
                      return;
                    }
                    setState(() => _warpMode = value);
                  },
                ),
                const SizedBox(height: 16),
              ],
              TextField(
                controller: _domainsController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsRoutesDomainsLabel,
                  hintText: context.l10n.settingsRoutesDomainsHint,
                  helperText: context.l10n.settingsRoutesDomainsHelper,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _cidrsController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsRoutesIpCidrsLabel,
                  hintText: context.l10n.settingsRoutesIpCidrsHint,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _portsController,
                decoration: InputDecoration(
                  labelText: context.l10n.settingsRoutesPortsLabel,
                  hintText: context.l10n.settingsRoutesPortsHint,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _network,
                      decoration: InputDecoration(
                        labelText: context.l10n.settingsRoutesNetworkLabel,
                      ),
                      items: <DropdownMenuItem<String>>[
                        DropdownMenuItem<String>(
                          value: '',
                          child: Text(context.l10n.settingsRoutesAny),
                        ),
                        DropdownMenuItem<String>(
                          value: 'tcp',
                          child: Text(context.l10n.settingsRoutesTcp),
                        ),
                        DropdownMenuItem<String>(
                          value: 'udp',
                          child: Text(context.l10n.settingsRoutesUdp),
                        ),
                      ],
                      onChanged: (String? value) {
                        if (value == null) {
                          return;
                        }
                        setState(() => _network = value);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _protocol,
                      decoration: InputDecoration(
                        labelText: context.l10n.settingsRoutesProtocolLabel,
                      ),
                      items: <DropdownMenuItem<String>>[
                        DropdownMenuItem<String>(
                          value: '',
                          child: Text(context.l10n.settingsRoutesAny),
                        ),
                        DropdownMenuItem<String>(
                          value: 'http',
                          child: Text(context.l10n.settingsRoutesHttp),
                        ),
                        DropdownMenuItem<String>(
                          value: 'tls',
                          child: Text(context.l10n.settingsRoutesTls),
                        ),
                        DropdownMenuItem<String>(
                          value: 'quic',
                          child: Text(context.l10n.settingsRoutesQuic),
                        ),
                        DropdownMenuItem<String>(
                          value: 'dns',
                          child: Text(context.l10n.settingsRoutesDns),
                        ),
                      ],
                      onChanged: (String? value) {
                        if (value == null) {
                          return;
                        }
                        setState(() => _protocol = value);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (Theme.of(context).platform == TargetPlatform.android)
                TextField(
                  controller: _packagesController,
                  decoration: InputDecoration(
                    labelText: context.l10n.settingsRoutesPackagesLabel,
                    hintText: context.l10n.settingsRoutesPackagesHint,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
        FilledButton(
          style: dialogFilledButtonStyle,
          onPressed: _save,
          child: Text(context.l10n.commonSave),
        ),
      ],
    );
  }
}
