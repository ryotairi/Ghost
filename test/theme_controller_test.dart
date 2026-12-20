// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Lets the mock store and plain async closures resolve while keeping the
  // test deterministic (no real timers involved).
  Future<void> flushQueuedWork() => Future<void>.delayed(Duration.zero);

  test('defaults: system accent, amoled off, brand seed fallback', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ThemeController controller = ThemeController(
      preferences: await SharedPreferences.getInstance(),
      systemAccentResolver: () async => null,
    )..load();

    expect(controller.accent, AccentColor.system);
    expect(controller.amoled, isFalse);
    expect(controller.systemAccent, isNull);
    expect(controller.seedColor, kGhostSeedColor);
  });

  test('refreshSystemAccent adopts resolver color and notifies once', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ThemeController controller = ThemeController(
      preferences: await SharedPreferences.getInstance(),
      systemAccentResolver: () async => const Color(0xFF00C853),
    );
    int notifications = 0;
    controller.addListener(() => notifications++);

    await controller.refreshSystemAccent();
    expect(controller.systemAccent, const Color(0xFF00C853));
    expect(controller.seedColor, const Color(0xFF00C853));
    expect(notifications, 1);

    // Idempotent: unchanged value must not notify again.
    await controller.refreshSystemAccent();
    expect(notifications, 1);
  });

  test('throwing resolver keeps systemAccent null and does not throw', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ThemeController controller = ThemeController(
      preferences: await SharedPreferences.getInstance(),
      systemAccentResolver: () async => throw StateError('no accent'),
    );

    await controller.refreshSystemAccent();

    expect(controller.systemAccent, isNull);
    expect(controller.seedColor, kGhostSeedColor);
  });

  test('setAccent(blue) updates, notifies, persists and reloads', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final ThemeController controller = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => const Color(0xFF00C853),
    )..load();
    int notifications = 0;
    controller.addListener(() => notifications++);

    await controller.setAccent(AccentColor.blue);
    expect(controller.accent, AccentColor.blue);
    expect(controller.seedColor, AccentColor.blue.seed);
    expect(notifications, 1);
    expect(
      preferences.getString(ThemeController.accentStorageKey),
      AccentColor.blue.id,
    );

    // No-op when the accent is already selected.
    await controller.setAccent(AccentColor.blue);
    expect(notifications, 1);

    final ThemeController reloaded = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => const Color(0xFF00C853),
    )..load();
    expect(reloaded.accent, AccentColor.blue);
  });

  test('setAccent(system) uses the resolver-provided color', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ThemeController controller = ThemeController(
      preferences: await SharedPreferences.getInstance(),
      systemAccentResolver: () async => const Color(0xFF00C853),
    )..load();

    await controller.setAccent(AccentColor.blue);
    await controller.setAccent(AccentColor.system);
    await flushQueuedWork(); // the fire-and-forget refresh inside setAccent

    expect(controller.accent, AccentColor.system);
    expect(controller.systemAccent, const Color(0xFF00C853));
    expect(controller.seedColor, const Color(0xFF00C853));
  });

  test('setAccent(system) falls back to the brand seed without resolver color', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ThemeController controller = ThemeController(
      preferences: await SharedPreferences.getInstance(),
      systemAccentResolver: () async => null,
    )..load();

    await controller.setAccent(AccentColor.blue);
    await controller.setAccent(AccentColor.system);
    await flushQueuedWork();

    expect(controller.accent, AccentColor.system);
    expect(controller.systemAccent, isNull);
    expect(controller.seedColor, kGhostSeedColor);
  });

  test('setAmoled(true) persists true and reloads as true', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final ThemeController controller = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => null,
    )..load();
    int notifications = 0;
    controller.addListener(() => notifications++);

    await controller.setAmoled(true);
    expect(controller.amoled, isTrue);
    expect(notifications, 1);
    expect(preferences.getBool(ThemeController.amoledStorageKey), isTrue);

    final ThemeController reloaded = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => null,
    )..load();
    expect(reloaded.amoled, isTrue);
  });

  test('setAmoled(false) persists false and reloads as false', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final ThemeController controller = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => null,
    )..load();
    int notifications = 0;
    controller.addListener(() => notifications++);

    // No-op: already false by default.
    await controller.setAmoled(false);
    expect(controller.amoled, isFalse);
    expect(notifications, 0);

    await controller.setAmoled(true);
    await controller.setAmoled(false);
    expect(controller.amoled, isFalse);
    expect(notifications, 2);
    expect(preferences.getBool(ThemeController.amoledStorageKey), isFalse);

    final ThemeController reloaded = ThemeController(
      preferences: preferences,
      systemAccentResolver: () async => null,
    )..load();
    expect(reloaded.amoled, isFalse);
  });

  test('AccentColor.fromId resolves known ids and defaults to system', () {
    expect(AccentColor.fromId('teal'), AccentColor.teal);
    expect(AccentColor.fromId('blue'), AccentColor.blue);
    expect(AccentColor.fromId('system'), AccentColor.system);
    expect(AccentColor.fromId(null), AccentColor.system);
    expect(AccentColor.fromId('nope'), AccentColor.system);
    expect(AccentColor.fromId(''), AccentColor.system);
  });
}
