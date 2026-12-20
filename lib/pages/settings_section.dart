// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';

/// The header row of a settings section, also usable standalone for sections
/// whose rows are already a flat list (no grouping wrapper needed).
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(
        title,
        style: textTheme.titleSmall?.copyWith(
          color: colorScheme.secondary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// One settings group in the M3 list style: a compact header tile whose label
/// uses `colorScheme.secondary`, followed by the section's rows.
///
/// This replaces the old "title text above a Card" pattern: settings pages are
/// plain lists now, so the header is a real [ListTile] sitting in the same
/// list rhythm as the rows it introduces instead of a floating caption.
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SettingsSectionHeader(title: title),
        ...children,
      ],
    );
  }
}
