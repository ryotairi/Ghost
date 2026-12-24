// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';

import '../backend/app_settings.dart';
import '../backend/vpn_service_bridge.dart';
import '../controllers/settings_controller.dart';
import '../theme.dart';
import 'settings_section.dart';
import 'shell_navigation.dart';

/// The Apps tab of the settings page: Android split tunneling - the mode
/// plus the package list the mode applies to.
///
/// Everything merges into the config at CONNECT time (the split-tunnel
/// step of ensureAndroidVpnConfig, lib/backend/config_merge.dart), so
/// every edit applies on the next reconnect. Every mutation persists
/// immediately through [SettingsController] (`copyWith` + update).
class SettingsAppsTab extends StatefulWidget {
  const SettingsAppsTab({super.key});

  @override
  State<SettingsAppsTab> createState() => _SettingsAppsTabState();
}

class _SettingsAppsTabState extends State<SettingsAppsTab> {
  /// Shape of a valid Android package id - the same pattern the persisted
  /// list loader applies (AppSettings._splitTunnelPackagesFromJson). The
  /// clipboard import and the manual-entry dialog both check against it.
  static final RegExp _packageNamePattern = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$',
  );

  /// One-line description shown under the mode selector: what [mode] does
  /// with the selected package list.
  String _modeDescription(String mode) {
    switch (mode) {
      case 'proxy':
        return context.l10n.settingsAppsModeProxyDesc;
      case 'bypass':
        return context.l10n.settingsAppsModeBypassDesc;
      default:
        return context.l10n.settingsAppsModeOffDesc;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final AppSettings settings = context.watch<SettingsController>().settings;
    final List<String> packages = settings.splitTunnelPackages;
    final String mode = settings.splitTunnelMode;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        shellFloatingPanelClearance,
      ),
      children: <Widget>[
        SettingsSection(
          title: context.l10n.settingsAppsSectionTitle,
          children: <Widget>[
            SegmentedButton<String>(
              segments: <ButtonSegment<String>>[
                ButtonSegment<String>(
                  value: 'off',
                  icon: const Icon(Icons.block),
                  label: Text(context.l10n.settingsAppsModeOffLabel),
                ),
                ButtonSegment<String>(
                  value: 'proxy',
                  icon: const Icon(Icons.shield_outlined),
                  label: Text(context.l10n.settingsAppsModeProxyLabel),
                ),
                ButtonSegment<String>(
                  value: 'bypass',
                  icon: const Icon(Icons.alt_route),
                  label: Text(context.l10n.settingsAppsModeBypassLabel),
                ),
              ],
              selected: <String>{mode},
              onSelectionChanged: (Set<String> selection) {
                _saveMode(selection.first);
              },
            ),
            const SizedBox(height: 12),
            Text(
              _modeDescription(mode),
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (mode != 'off') ...<Widget>[
              const Divider(),
              if (packages.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    context.l10n.settingsAppsEmptyList,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (int i = 0; i < packages.length; i++) ...<Widget>[
                  if (i > 0) const Divider(),
                  _buildPackageRow(packages, i),
                ],
              const Divider(),
              OverflowBar(
                alignment: MainAxisAlignment.start,
                spacing: 8,
                overflowAlignment: OverflowBarAlignment.start,
                overflowSpacing: 8,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: _openPicker,
                    icon: const Icon(Icons.apps),
                    label: Text(context.l10n.settingsAppsAddButton),
                  ),
                  TextButton.icon(
                    onPressed: _exportPackages,
                    icon: const Icon(Icons.copy_outlined),
                    label: Text(context.l10n.settingsAppsExportButton),
                  ),
                  TextButton.icon(
                    onPressed: _importPackages,
                    icon: const Icon(Icons.content_paste),
                    label: Text(context.l10n.settingsAppsImportButton),
                  ),
                ],
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// One selected-package row: the package id plus a delete button.
  Widget _buildPackageRow(List<String> packages, int index) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(
        packages[index],
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        tooltip: context.l10n.settingsAppsRemoveTooltip,
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _removePackage(index),
      ),
    );
  }

  /// Persists the split-tunnel mode immediately.
  Future<void> _saveMode(String mode) async {
    final SettingsController controller = context.read<SettingsController>();
    await controller.update(
      controller.settings.copyWith(splitTunnelMode: mode),
    );
  }

  /// Removes the package at [index] from the persisted list.
  Future<void> _removePackage(int index) async {
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    final List<String> packages = <String>[...current.splitTunnelPackages];
    if (index < 0 || index >= packages.length) {
      return; // Settings changed elsewhere; the row is stale.
    }
    packages.removeAt(index);
    await controller.update(current.copyWith(splitTunnelPackages: packages));
  }

  /// Exports the package ids as newline-separated text on the clipboard
  /// (importable again through the Import button).
  Future<void> _exportPackages() async {
    final List<String> packages = context
        .read<SettingsController>()
        .settings
        .splitTunnelPackages;
    await Clipboard.setData(ClipboardData(text: packages.join('\n')));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.settingsAppsCopiedSnackbar(packages.length),
          ),
        ),
      );
  }

  /// Imports package ids from the clipboard: the text is split on any
  /// whitespace, commas and semicolons; `com.example.app`-shaped entries
  /// are kept and merged with the existing list (dedup preserving order).
  /// The snackbar reports how many were imported and how many tokens were
  /// ignored (invalid shapes, duplicates); an empty clipboard shows a
  /// quiet hint instead.
  Future<void> _importPackages() async {
    final ClipboardData? data = await Clipboard.getData('text/plain');
    if (!mounted) {
      return;
    }
    final String text = data?.text ?? '';
    if (text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.settingsAppsClipboardEmpty)),
      );
      return;
    }
    final SettingsController controller = context.read<SettingsController>();
    final AppSettings current = controller.settings;
    final List<String> merged = <String>[...current.splitTunnelPackages];
    final Set<String> seen = <String>{...merged};
    final List<String> tokens = <String>[
      for (final String token in text.split(RegExp(r'[\s,;]+')))
        if (token.trim().isNotEmpty) token.trim(),
    ];
    for (final String token in tokens) {
      if (!_packageNamePattern.hasMatch(token) || !seen.add(token)) {
        continue;
      }
      merged.add(token);
    }
    final int added = merged.length - current.splitTunnelPackages.length;
    final int ignored = tokens.length - added;
    await controller.update(current.copyWith(splitTunnelPackages: merged));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.settingsAppsImportedSnackbar(added, ignored),
          ),
        ),
      );
  }

  /// Opens the installed-apps picker; on Done the checked ids are merged
  /// into the split-tunnel list and persisted.
  Future<void> _openPicker() async {
    final List<String> initiallySelected = context
        .read<SettingsController>()
        .settings
        .splitTunnelPackages;
    final List<String>? merged = await showDialog<List<String>>(
      context: context,
      builder: (BuildContext context) =>
          _AppPickerDialog(initiallySelected: initiallySelected),
    );
    if (!mounted || merged == null) {
      return;
    }
    final SettingsController controller = context.read<SettingsController>();
    await controller.update(
      controller.settings.copyWith(splitTunnelPackages: merged),
    );
  }
}

/// Installed-apps picker: an AlertDialog that loads the installed app list
/// exactly once when the dialog opens (`const VpnServiceBridge()
/// .listInstalledApps()` - empty off Android, no throw), filters it with
/// a search field, and merges the checked package ids with the existing
/// split-tunnel list on Done. Unchecking drops an id; Cancel discards.
///
/// Ids that are selected but not installed on this device (uninstalled
/// since selection, or typed in by hand) always stay visible and
/// toggleable at the top of the list while the search field is empty.
class _AppPickerDialog extends StatefulWidget {
  const _AppPickerDialog({required this.initiallySelected});

  /// Package ids already in the split-tunnel list (kept checked).
  final List<String> initiallySelected;

  @override
  State<_AppPickerDialog> createState() => _AppPickerDialogState();
}

class _AppPickerDialogState extends State<_AppPickerDialog> {
  /// Loaded once on the first build ("dialog opens"); never re-fetched.
  late final Future<List<InstalledAppInfo>> _appsFuture = _load();

  /// The loaded list, kept on the state so the Done merge can order newly
  /// checked installed apps by the platform's non-system-first order.
  List<InstalledAppInfo> _apps = const <InstalledAppInfo>[];

  final TextEditingController _search = TextEditingController();

  /// Currently checked ids (starts with the already-selected ones).
  final Set<String> _checked = <String>{};

  /// Manually entered ids (may not exist on this device), in entry order.
  final List<String> _manual = <String>[];

  @override
  void initState() {
    super.initState();
    _checked.addAll(widget.initiallySelected);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Calls the bridge exactly once for the dialog's lifetime.
  Future<List<InstalledAppInfo>> _load() async {
    final List<InstalledAppInfo> apps = await const VpnServiceBridge()
        .listInstalledApps();
    if (mounted) {
      setState(() => _apps = apps);
    }
    return apps;
  }

  /// The picker rows for [apps]: with an empty [query] the extra ids
  /// (selected or manually entered, not installed) first, then the
  /// installed apps in platform order; with a query only the matching
  /// installed apps.
  List<Widget> _pickerRows(List<InstalledAppInfo> apps, String query) {
    final Set<String> installedIds = <String>{
      for (final InstalledAppInfo app in apps) app.packageName,
    };
    final List<Widget> rows = <Widget>[];
    if (query.isEmpty) {
      final List<String> extraIds = <String>[
        for (final String id in widget.initiallySelected)
          if (!installedIds.contains(id) && !_manual.contains(id)) id,
        ..._manual,
      ];
      for (final String id in extraIds) {
        rows.add(
          _row(
            id,
            Text(id, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(context.l10n.settingsAppsNotInstalled),
          ),
        );
      }
    }
    for (final InstalledAppInfo app in apps) {
      final bool matches =
          query.isEmpty ||
          app.label.toLowerCase().contains(query) ||
          app.packageName.toLowerCase().contains(query);
      if (!matches) {
        continue;
      }
      rows.add(
        _row(
          app.packageName,
          Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(app.packageName),
        ),
      );
    }
    return rows;
  }

  /// One checkbox row per package id: [title] is the display label,
  /// [subtitle] the package id line.
  Widget _row(String packageName, Widget title, Widget subtitle) {
    return CheckboxListTile(
      dense: true,
      title: title,
      subtitle: subtitle,
      value: _checked.contains(packageName),
      onChanged: (bool? value) => _toggle(packageName, value ?? false),
    );
  }

  void _toggle(String packageName, bool checked) {
    setState(() {
      if (checked) {
        _checked.add(packageName);
      } else {
        _checked.remove(packageName);
      }
    });
  }

  /// The merged list Done commits: ids already in the list keep their
  /// original order when still checked (unchecking drops them), then new
  /// ids follow - manual entries in entry order, then the installed apps
  /// in the picker's displayed order. Dedup is inherent by construction.
  List<String> _merged() {
    final List<String> initial = widget.initiallySelected;
    final List<String> result = <String>[
      for (final String id in initial)
        if (_checked.contains(id)) id,
    ];
    final Set<String> seen = <String>{...result};
    for (final String id in _manual) {
      if (_checked.contains(id) && seen.add(id)) {
        result.add(id);
      }
    }
    for (final InstalledAppInfo app in _apps) {
      final String id = app.packageName;
      if (_checked.contains(id) && seen.add(id)) {
        result.add(id);
      }
    }
    return result;
  }

  /// Opens the tiny manual-entry dialog; a valid id is added to the
  /// checked set (and the manual list) and shows up as a selected extra
  /// row; Done commits everything at once.
  Future<void> _openManualEntry() async {
    final String? id = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _ManualPackageDialog(),
    );
    if (!mounted || id == null) {
      return;
    }
    setState(() {
      if (!_manual.contains(id)) {
        _manual.add(id);
      }
      _checked.add(id);
      // Clear the search so the new row is visible in the list.
      _search.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return AlertDialog(
      title: Text(context.l10n.settingsAppsAddButton),
      // maxWidth/maxHeight caps keep the dialog reasonably sized on large
      // windows; on small windows the Flexible list region shrinks so the
      // dialog never overflows.
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _search,
              autofocus: true,
              decoration: InputDecoration(
                labelText: context.l10n.settingsAppsSearchLabel,
                prefixIcon: const Icon(Icons.search),
              ),
              onChanged: (String value) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: FutureBuilder<List<InstalledAppInfo>>(
                future: _appsFuture,
                builder:
                    (
                      BuildContext context,
                      AsyncSnapshot<List<InstalledAppInfo>> snapshot,
                    ) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            context.l10n.settingsAppsLoadFailed(
                              '${snapshot.error}',
                            ),
                            style: TextStyle(color: colorScheme.error),
                          ),
                        );
                      }
                      final List<InstalledAppInfo> apps =
                          snapshot.data ?? const <InstalledAppInfo>[];
                      final String query = _search.text.trim().toLowerCase();
                      final Widget? emptyState = _emptyState(
                        apps.length,
                        _pickerRows(apps, query).length,
                        textTheme,
                        colorScheme,
                      );
                      if (emptyState != null) {
                        return emptyState;
                      }
                      // SingleChildScrollView + Column (not a ListView):
                      // AlertDialog computes intrinsic dimensions for its
                      // content, and a lazy RenderViewport cannot.
                      return SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: _pickerRows(apps, query),
                        ),
                      );
                    },
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _openManualEntry,
                icon: const Icon(Icons.keyboard),
                label: Text(context.l10n.settingsAppsManualButton),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
        FilledButton(
          style: dialogFilledButtonStyle,
          onPressed: () => Navigator.of(context).pop(_merged()),
          child: Text(context.l10n.settingsAppsDoneButton),
        ),
      ],
    );
  }

  /// The picker list's empty state: no rows at all with an empty
  /// installed list (e.g. on desktop), or a search query that filters
  /// everything out with apps present. Null when the list has rows to
  /// render. Keyed off the rendered row count so manually entered ids
  /// (which are not in the installed list) still get their rows.
  Widget? _emptyState(
    int total,
    int rows,
    TextTheme textTheme,
    ColorScheme colorScheme,
  ) {
    if (total == 0 && rows == 0) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          context.l10n.settingsAppsNoAppsFound,
          style: textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (rows == 0) {
      return Center(
        child: Text(
          context.l10n.settingsAppsNoMatch(_search.text.trim()),
          style: textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return null;
  }
}

/// Tiny manual-entry dialog: one package-id TextField, validated against
/// the package-id shape on Add - an invalid id shows inline error text and
/// keeps the dialog open; a valid id is popped back to the picker.
class _ManualPackageDialog extends StatefulWidget {
  const _ManualPackageDialog();

  @override
  State<_ManualPackageDialog> createState() => _ManualPackageDialogState();
}

class _ManualPackageDialogState extends State<_ManualPackageDialog> {
  static final RegExp _packageNamePattern = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$',
  );

  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Validates the entered id and pops it back to the picker; an invalid
  /// id shows inline error text and keeps the dialog open.
  void _add() {
    final String id = _controller.text.trim();
    if (!_packageNamePattern.hasMatch(id)) {
      setState(() => _error = context.l10n.settingsAppsPackageIdError);
      return;
    }
    Navigator.of(context).pop(id);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.l10n.settingsAppsAddPackageTitle),
      content: SizedBox(
        width: 360,
        child: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.l10n.settingsAppsPackageIdLabel,
            hintText: context.l10n.settingsAppsPackageIdHint,
            errorText: _error,
          ),
          onChanged: (String value) {
            if (_error != null) {
              setState(() => _error = null);
            }
          },
          onSubmitted: (_) => _add(),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
        FilledButton(
          style: dialogFilledButtonStyle,
          onPressed: _add,
          child: Text(context.l10n.commonAdd),
        ),
      ],
    );
  }
}
