// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';

/// Keeps wide desktop pages readable by centering their content in a bounded
/// column. This is Ghost's small equivalent of Extera Next's `MaxWidthBody`:
/// unlike that widget it adds no extra card, border or nested scroll view.
///
/// The child fills compact and medium-width windows. On any large screen,
/// including tablets, only the space above [maxWidth] becomes symmetric empty
/// space around the content, following Material 3's readable-column guidance.
class DesktopContent extends StatelessWidget {
  const DesktopContent({
    super.key,
    required this.child,
    this.maxWidth = maxContentWidth,
  });

  static const double maxContentWidth = 720;

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth <= maxWidth) {
          return child;
        }
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: child,
          ),
        );
      },
    );
  }
}
