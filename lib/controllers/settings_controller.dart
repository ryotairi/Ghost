// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/foundation.dart';

import '../backend/app_settings.dart';

/// Reactive wrapper around [AppSettingsStore]: keeps the current
/// [AppSettings] in memory and persists every update immediately.
class SettingsController extends ChangeNotifier {
  SettingsController({required this.store});

  final AppSettingsStore store;

  AppSettings _settings = const AppSettings();

  AppSettings get settings => _settings;

  /// Loads settings from the store. Call once at startup.
  Future<void> load() async {
    _settings = store.load();
    notifyListeners();
  }

  /// Replaces the current settings and persists them.
  Future<void> update(AppSettings next) async {
    _settings = next;
    notifyListeners();
    await store.save(next);
  }
}
