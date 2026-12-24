// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/pages/desktop_content.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const Key contentKey = ValueKey<String>('desktop-content-child');

  Future<void> pumpContent(
    WidgetTester tester,
    TargetPlatform platform,
    double width,
  ) async {
    await tester.binding.setSurfaceSize(Size(width, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: const Scaffold(
          body: DesktopContent(child: SizedBox.expand(key: contentKey)),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('wide desktop content is capped and centered', (
    WidgetTester tester,
  ) async {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      await pumpContent(tester, platform, 1400);
      final Rect rect = tester.getRect(find.byKey(contentKey));
      expect(
        rect.width,
        moreOrLessEquals(DesktopContent.maxContentWidth, epsilon: 0.1),
        reason: '$platform must use the desktop content column',
      );
      expect(
        rect.left,
        moreOrLessEquals((1400 - rect.width) / 2, epsilon: 0.1),
        reason: '$platform must center the column',
      );
    }
  });

  testWidgets('narrow desktop windows still use their full width', (
    WidgetTester tester,
  ) async {
    await pumpContent(tester, TargetPlatform.linux, 600);
    final Rect rect = tester.getRect(find.byKey(contentKey));
    expect(rect.width, moreOrLessEquals(600, epsilon: 0.1));
    expect(rect.left, moreOrLessEquals(0, epsilon: 0.1));
  });

  testWidgets('wide tablets also use a centered readable content column', (
    WidgetTester tester,
  ) async {
    await pumpContent(tester, TargetPlatform.android, 1400);
    final Rect rect = tester.getRect(find.byKey(contentKey));
    expect(
      rect.width,
      moreOrLessEquals(DesktopContent.maxContentWidth, epsilon: 0.1),
    );
    expect(rect.left, moreOrLessEquals((1400 - rect.width) / 2, epsilon: 0.1));
  });
}
