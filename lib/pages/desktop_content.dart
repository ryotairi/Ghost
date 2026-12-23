// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';

/// Keeps wide desktop pages readable by centering their content in a bounded
/// column. This is Ghost's small equivalent of Extera Next's `MaxWidthBody`:
/// unlike that widget it adds no extra card, border or nested scroll view.
///
/// Mobile platforms return [child] unchanged, including on wide tablets.
/// On desktop the child still fills narrow windows; only the space above
/// [maxWidth] becomes symmetric empty space around it.
class DesktopContent extends StatelessWidget {
  const DesktopContent({
    super.key,
    required this.child,
    this.maxWidth = maxContentWidth,
  });

  static const double maxContentWidth = 720;

  final Widget child;
  final double maxWidth;

  static bool _isDesktop(TargetPlatform platform) {
    return switch (platform) {
      TargetPlatform.linux ||
      TargetPlatform.windows ||
      TargetPlatform.macOS => true,
      _ => false,
    };
  }

  @override
  Widget build(BuildContext context) {
    if (!_isDesktop(Theme.of(context).platform)) {
      return child;
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
