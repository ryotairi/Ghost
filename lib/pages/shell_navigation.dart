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

/// Process-wide handle to the one shell drawer.
///
/// Shell destinations get the callback through [ShellNavigationScope], but a
/// page pushed on the root navigator is a SIBLING of that scope's subtree and
/// cannot inherit it. This bridge lets those pushed screens (Logs/Connections
/// opened from the settings menu) keep a working menu button: it first pops
/// back to the shell route, then opens the modal drawer.
class ShellDrawerHost {
  ShellDrawerHost._();

  static bool _showMenuButton = false;
  static VoidCallback? _openDrawer;

  static bool get showMenuButton => _showMenuButton;
  static bool get isAvailable => _showMenuButton && _openDrawer != null;

  static void update({
    required bool showMenuButton,
    required VoidCallback openDrawer,
  }) {
    _showMenuButton = showMenuButton;
    _openDrawer = openDrawer;
  }

  static void clear() {
    _showMenuButton = false;
    _openDrawer = null;
  }

  static void open() {
    _openDrawer?.call();
  }
}

/// Opens the shell drawer from any page, including a pushed route: the route
/// is popped back to the shell first, then the drawer opens on the next frame.
void openShellDrawer(BuildContext context) {
  final ShellNavigationScope? scope = ShellNavigationScope.maybeOf(context);
  final bool canPop = ModalRoute.of(context)?.canPop ?? false;
  if (canPop) {
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
  }
  final VoidCallback open = scope?.openDrawer ?? ShellDrawerHost.open;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    open();
  });
}

/// Returns the Material menu button for a compact shell destination.
///
/// Pushed routes normally keep Flutter's automatic back button. Pages that
/// are also reachable as pushed routes (Logs, Connections) pass
/// [allowPushedRoute] so they get a functional menu button there as well:
/// tapping it pops back to the shell and opens the drawer.
Widget? shellAppBarLeading(
  BuildContext context, {
  bool allowPushedRoute = false,
}) {
  final ShellNavigationScope? scope = ShellNavigationScope.maybeOf(context);
  final bool showMenu = scope?.showMenuButton ?? ShellDrawerHost.showMenuButton;
  final VoidCallback open = scope?.openDrawer ?? ShellDrawerHost.open;
  if (!showMenu) {
    return null;
  }
  final bool canPop = ModalRoute.of(context)?.canPop ?? false;
  if (canPop && !allowPushedRoute) {
    return null;
  }
  return IconButton(
    key: const ValueKey<String>('open-navigation-drawer'),
    tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
    icon: const Icon(Icons.menu),
    onPressed: () {
      if (canPop) {
        openShellDrawer(context);
      } else {
        open();
      }
    },
  );
}

/// Wraps the BODY of a page that may be pushed above the shell with a
/// left-edge swipe that pops back to the shell and opens the drawer.
/// Shell destinations return [child] unchanged: their root Scaffold already
/// owns the standard edge-drag drawer gesture.
Widget shellPushedDrawerSwipe(BuildContext context, Widget child) {
  final bool canPop = ModalRoute.of(context)?.canPop ?? false;
  final bool inShell = ShellNavigationScope.maybeOf(context) != null;
  if (!canPop || inShell || !ShellDrawerHost.isAvailable) {
    return child;
  }
  return _PushedDrawerSwipe(
    onOpen: () => openShellDrawer(context),
    child: child,
  );
}

class _PushedDrawerSwipe extends StatefulWidget {
  const _PushedDrawerSwipe({required this.onOpen, required this.child});

  final VoidCallback onOpen;
  final Widget child;

  @override
  State<_PushedDrawerSwipe> createState() => _PushedDrawerSwipeState();
}

class _PushedDrawerSwipeState extends State<_PushedDrawerSwipe> {
  static const double _edgeWidth = 20;
  static const double _openThreshold = 60;

  double _dragDistance = 0;

  void _start(DragStartDetails details) {
    _dragDistance = 0;
  }

  void _update(DragUpdateDetails details) {
    _dragDistance += details.delta.dx;
  }

  void _end(DragEndDetails details) {
    if (_dragDistance >= _openThreshold) {
      widget.onOpen();
    }
    _dragDistance = 0;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        widget.child,
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: _edgeWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _start,
            onHorizontalDragUpdate: _update,
            onHorizontalDragEnd: _end,
            onHorizontalDragCancel: () => _dragDistance = 0,
          ),
        ),
      ],
    );
  }
}
