// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';

import '../theme.dart';

/// Consistent vertical rhythm between top-level settings cards.
const double settingsSectionGap = 16;

/// ExteraNext-style group surface, stepped one tonal level lower in dark mode
/// so settings containers stay clearly darker than fields and controls.
Color settingsContainerColor(BuildContext context) {
  final ColorScheme colors = Theme.of(context).colorScheme;
  return colors.brightness == Brightness.dark
      ? colors.surfaceContainer
      : colors.surfaceContainerHigh;
}

/// The header row of a settings section, also usable standalone for sections
/// whose rows are already a flat list (no grouping wrapper needed).
///
/// Same pattern as ExteraNext's settings sections: a compact [ListTile]
/// whose label is the section name in `colorScheme.secondary`, semibold.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      title: Text(
        title,
        style: textTheme.titleSmall?.copyWith(
          color: colorScheme.secondary,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

/// Separator between rows of a [SettingsTileGroup].
///
/// Copied from ExteraNext's `ListDivider`: a 2dp divider in the scaffold
/// background color, so the gap reads as a cut in the group card rather than
/// as a line drawn on top of it.
class ListDivider extends StatelessWidget {
  const ListDivider({super.key, this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Divider(
      color: color ?? theme.scaffoldBackgroundColor,
      thickness: 2,
      height: 2,
    );
  }
}

/// The circular colored icon ExteraNext puts in front of its settings rows:
/// a [CircleAvatar] in the secondary (or a custom) color with the glyph in
/// the matching on-color.
class SettingsIconAvatar extends StatelessWidget {
  const SettingsIconAvatar({
    super.key,
    required this.icon,
    this.backgroundColor,
    this.iconColor,
    this.radius = 20,
  });

  final IconData icon;

  /// Avatar fill; defaults to `colorScheme.secondaryContainer`.
  final Color? backgroundColor;

  /// Glyph color; defaults to `colorScheme.onSecondaryContainer`.
  final Color? iconColor;

  final double radius;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor ?? colorScheme.secondaryContainer,
      child: Icon(icon, color: iconColor ?? colorScheme.onSecondaryContainer),
    );
  }
}

/// One settings group: the ExteraNext `Material` card with an 18 dp radius,
/// hard clipping and its [SettingsSectionHeader] inside the same surface.
///
/// Used for FORM content (text fields, dropdowns, segmented buttons and
/// switches): the children get a symmetric padding so they never touch the
/// card's edges. For pure lists of tiles use [SettingsTileGroup], which
/// separates the rows with [ListDivider]s instead.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
  });

  /// Localized section name (Inbound, VPN, Appearance, ...).
  final String title;

  /// The section's rows (ListTiles, switches, fields, ...).
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: settingsContainerColor(context),
      borderRadius: GhostShape.groupRadius,
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SettingsSectionHeader(title: title),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

/// A list of settings rows rendered as ONE tonal card, separated by
/// [ListDivider]s exactly like ExteraNext's grouped lists.
///
/// Keeping every row in the same surface (instead of giving each row its own
/// card and spacing) makes the settings column read as consistent groups.
class SettingsTileGroup extends StatelessWidget {
  const SettingsTileGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: settingsContainerColor(context),
      borderRadius: GhostShape.groupRadius,
      clipBehavior: Clip.hardEdge,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < children.length; i++) ...<Widget>[
            if (i > 0) const ListDivider(),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// One row of a [SettingsTileGroup]: a [ListTile] with an optional
/// [SettingsIconAvatar] in front, ExteraNext-style.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.icon,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.iconColor,
    this.enabled = true,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? iconColor;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final String? subtitle = this.subtitle;
    return ListTile(
      enabled: enabled,
      leading: icon == null
          ? null
          : SettingsIconAvatar(icon: icon!, backgroundColor: iconColor),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: trailing,
      onTap: onTap,
    );
  }
}

/// A switch row with the same icon avatar as [SettingsTile].
///
/// [contentPadding] defaults to zero because most switches live inside the
/// already-padded [SettingsSection] card; pass null (or an explicit padding)
/// when the row sits directly in a [SettingsTileGroup].
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.contentPadding = EdgeInsets.zero,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    final String? subtitle = this.subtitle;
    return SwitchListTile(
      contentPadding: contentPadding,
      secondary: icon == null ? null : SettingsIconAvatar(icon: icon!),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      value: value,
      onChanged: onChanged,
    );
  }
}
