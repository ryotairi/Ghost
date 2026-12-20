// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/foundation.dart';

import '../backend/profile_store.dart';

typedef ProfileIdFactory = String Function();

String _defaultNewProfileId() =>
    'profile-${DateTime.now().microsecondsSinceEpoch}';

/// Reactive view over [ProfileStore]: holds the loaded profile list and the
/// active profile id, and forwards every mutation to persistent storage.
class ProfilesController extends ChangeNotifier {
  ProfilesController({required this.store, ProfileIdFactory? newProfileId})
    : _newProfileId = newProfileId ?? _defaultNewProfileId;

  final ProfileStore store;

  final ProfileIdFactory _newProfileId;

  List<Profile> _profiles = <Profile>[];
  String? _activeProfileId;

  List<Profile> get profiles => List<Profile>.unmodifiable(_profiles);

  Profile? get activeProfile {
    for (final Profile profile in _profiles) {
      if (profile.id == _activeProfileId) {
        return profile;
      }
    }
    return null;
  }

  String? get activeProfileId => _activeProfileId;

  /// Loads profiles from the store. Call once at startup.
  Future<void> load() async {
    _profiles = store.loadProfiles();
    _activeProfileId = store.loadActiveProfileId();
    notifyListeners();
  }

  /// Creates a profile from either a fetched remote config or pasted JSON.
  ///
  /// The caller is responsible for validating [rawConfig] as JSON.
  /// [selectedServer] seeds the profile's per-server selection (the empty
  /// default means "no explicit pick", see Profile.selectedServer).
  /// [sendHwid] seeds whether subscription fetches present the generated
  /// `X-HWID` header (true by default; see Profile.sendHwid).
  Future<Profile> addProfile({
    required String name,
    required String rawConfig,
    String? remoteUrl,
    String selectedServer = '',
    bool sendHwid = true,
  }) async {
    final Profile profile = Profile(
      id: _newProfileId(),
      name: name,
      remoteUrl: remoteUrl,
      rawConfig: rawConfig,
      updatedAt: DateTime.now(),
      selectedServer: selectedServer,
      sendHwid: sendHwid,
    );
    await store.addProfile(profile);
    _profiles = store.loadProfiles();
    // First profile becomes active automatically so the dashboard can use it.
    _activeProfileId ??= profile.id;
    await store.saveActiveProfileId(_activeProfileId);
    notifyListeners();
    return profile;
  }

  /// Persists an updated [profile] (name, raw config, remote URL, ...).
  Future<void> updateProfile(Profile profile) async {
    await store.updateProfile(profile);
    _profiles = store.loadProfiles();
    notifyListeners();
  }

  /// Removes the profile with [id]; the store also clears the active id when
  /// it pointed at the removed profile.
  Future<void> deleteProfile(String id) async {
    await store.deleteProfile(id);
    _profiles = store.loadProfiles();
    _activeProfileId = store.loadActiveProfileId();
    notifyListeners();
  }

  /// Sets or clears ([id] == null) the active profile.
  Future<void> setActiveProfile(String? id) async {
    _activeProfileId = id;
    await store.saveActiveProfileId(id);
    notifyListeners();
  }

  /// Offline per-server selection (the profile editor's server picker):
  /// stores [serverTag] (trimmed; a blank tag is ignored) as the
  /// [profileId]-named profile's selectedServer, makes that profile the active
  /// one, persists BOTH the profile list and the active id, and notifies
  /// ONCE after the in-memory state is updated. An unknown profile id is a
  /// no-op (nothing stored, nothing notified). The config itself is never
  /// touched here: the selection is applied at connect time by
  /// ensureSelectedServer (lib/backend/server_selection.dart) via
  /// ConnectionController's config-build paths. Existing
  /// updateProfile/setActiveProfile behavior is unchanged.
  Future<void> selectServer(String profileId, String serverTag) async {
    final String tag = serverTag.trim();
    if (tag.isEmpty) {
      return;
    }
    final int index = _profiles.indexWhere(
      (Profile profile) => profile.id == profileId,
    );
    if (index == -1) {
      return;
    }
    final Profile updated = _profiles[index].copyWith(selectedServer: tag);
    await store.updateProfile(updated);
    _profiles = store.loadProfiles();
    _activeProfileId = profileId;
    await store.saveActiveProfileId(profileId);
    notifyListeners();
  }
}
