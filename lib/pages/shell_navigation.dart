// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';

/// Scrollable content clearance for the shell's floating connection panel.
/// Applied to every long page so its final controls can scroll above the dock.
const double shellFloatingPanelClearance = 152;

/// Shares the compact shell's drawer callback with the app bars of the page
/// currently visible inside the shell's IndexedStack.
///
/// Pages keep their own Material Scaffolds and app bars. An explicit leading
/// button is therefore needed on compact screens: the nearest Scaffold is the
/// page's, while the modal NavigationDrawer belongs to the root shell.
class ShellNavigationScope extends InheritedWidget {
  const ShellNavigationScope({
    super.key,
    required super.child,
    required this.showMenuButton,
    required this.openDrawer,
  });

  final bool showMenuButton;
  final VoidCallback openDrawer;

  static ShellNavigationScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ShellNavigationScope>();
  }

  @override
  bool updateShouldNotify(ShellNavigationScope oldWidget) {
    return showMenuButton != oldWidget.showMenuButton ||
        openDrawer != oldWidget.openDrawer;
  }
}

/// Returns the Material menu button for a top-level compact destination.
///
/// Pushed routes keep Flutter's automatic back button, wide layouts with the
/// permanent drawer need no leading button, and standalone pages used in tests
/// or without [ShellNavigationScope] retain their usual AppBar behavior.
Widget? shellAppBarLeading(BuildContext context) {
  final ShellNavigationScope? scope = ShellNavigationScope.maybeOf(context);
  if (scope == null ||
      !scope.showMenuButton ||
      (ModalRoute.of(context)?.canPop ?? false)) {
    return null;
  }
  return IconButton(
    key: const ValueKey<String>('open-navigation-drawer'),
    tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
    icon: const Icon(Icons.menu),
    onPressed: scope.openDrawer,
  );
}
