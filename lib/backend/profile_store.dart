// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'subscription_info.dart';

/// A stored sing-box configuration profile.
class Profile {
  const Profile({
    required this.id,
    required this.name,
    required this.rawConfig,
    required this.updatedAt,
    this.remoteUrl,
    this.selectedServer = '',
    this.subscription = SubscriptionInfo.none,
    this.sendHwid = true,
  });

  final String id;
  final String name;
  final String? remoteUrl;
  final String rawConfig;
  final DateTime updatedAt;

  /// Tag of the concrete server the user picked inside this profile's
  /// selector (see lib/backend/server_selection.dart). The empty string -
  /// the constructor default, and what legacy stored profiles carry -
  /// means "no explicit pick": the selector's own default (or the engine
  /// default `route.final`) applies.
  final String selectedServer;

  /// Subscription metadata (traffic counters, expiry, portal/support
  /// pages) captured from the subscription response's headers the last
  /// time this profile's URL was fetched; [SubscriptionInfo.none]
  /// ("nothing known") is the default and what pasted/legacy profiles
  /// carry.
  final SubscriptionInfo subscription;

  /// Whether subscription fetches for this profile present the generated
  /// `X-HWID` device header. Defaults to true so providers that require a
  /// HWID work out of the box; the per-subscription switch exists for
  /// privacy - it turns the header off entirely.
  final bool sendHwid;

  Profile copyWith({
    String? name,
    String? remoteUrl,
    String? rawConfig,
    DateTime? updatedAt,
    String? selectedServer,
    SubscriptionInfo? subscription,
    bool? sendHwid,
  }) {
    return Profile(
      id: id,
      name: name ?? this.name,
      remoteUrl: remoteUrl ?? this.remoteUrl,
      rawConfig: rawConfig ?? this.rawConfig,
      updatedAt: updatedAt ?? this.updatedAt,
      // Passing an empty string explicitly clears the selection, so the
      // `??` fallback only applies when the argument is omitted.
      selectedServer: selectedServer ?? this.selectedServer,
      // Passing SubscriptionInfo.none explicitly clears the metadata, so
      // the `??` fallback only applies when the argument is omitted.
      subscription: subscription ?? this.subscription,
      sendHwid: sendHwid ?? this.sendHwid,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'remoteUrl': remoteUrl,
      'rawConfig': rawConfig,
      'updatedAt': updatedAt.toIso8601String(),
      'selectedServer': selectedServer,
      // Always stored: false is a meaningful value and must survive a
      // round-trip.
      'sendHwid': sendHwid,
      // Stored only when something is known, so pasted profiles keep a
      // legacy-shaped blob.
      if (!subscription.isEmpty) 'subscription': subscription.toJson(),
    };
  }

  static Profile fromJson(Map<String, Object?> json) {
    final updatedAtRaw = json['updatedAt'];
    final selectedServerRaw = json['selectedServer'];
    final Object? subscriptionRaw = json['subscription'];
    final Object? sendHwidRaw = json['sendHwid'];
    return Profile(
      id: json['id']! as String,
      name: json['name']! as String,
      remoteUrl: json['remoteUrl'] as String?,
      rawConfig: json['rawConfig']! as String,
      updatedAt: updatedAtRaw is String
          ? DateTime.tryParse(updatedAtRaw) ?? DateTime.now()
          : DateTime.now(),
      // Profiles stored by older app versions carry no key (and a corrupted
      // blob may carry a non-string): both fall back to "no selection".
      selectedServer: selectedServerRaw is String ? selectedServerRaw : '',
      // Same defensive shape as selectedServer - never `!`: legacy blobs
      // (and corrupt ones) carry nothing usable and fall back to the
      // "nothing known" / "send the HWID" defaults.
      subscription: subscriptionRaw is Map
          ? SubscriptionInfo.fromJson(
              Map<String, Object?>.from(subscriptionRaw),
            )
          : SubscriptionInfo.none,
      sendHwid: sendHwidRaw is bool ? sendHwidRaw : true,
    );
  }
}

/// CRUD storage for [Profile]s plus the id of the currently active profile.
/// Data is persisted via [SharedPreferences]: profiles live under
/// [profilesKey] as a JSON list and the active id under [activeProfileKey].
class ProfileStore {
  ProfileStore({required this.preferences});

  static const String profilesKey = 'ghost_proxy.profiles';
  static const String activeProfileKey = 'ghost_proxy.activeProfileId';

  final SharedPreferences preferences;

  List<Profile> loadProfiles() {
    final raw = preferences.getString(profilesKey);
    if (raw == null || raw.isEmpty) {
      return <Profile>[];
    }
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return <Profile>[];
    }
    final profiles = <Profile>[];
    for (final entry in decoded) {
      if (entry is Map) {
        profiles.add(Profile.fromJson(entry.cast<String, Object?>()));
      }
    }
    return profiles;
  }

  Future<void> saveProfiles(List<Profile> profiles) async {
    await preferences.setString(
      profilesKey,
      jsonEncode(profiles.map((Profile profile) => profile.toJson()).toList()),
    );
  }

  String? loadActiveProfileId() => preferences.getString(activeProfileKey);

  Future<void> saveActiveProfileId(String? id) async {
    if (id == null) {
      await preferences.remove(activeProfileKey);
    } else {
      await preferences.setString(activeProfileKey, id);
    }
  }

  /// Appends a new [profile], replacing nothing, and persists the list.
  Future<void> addProfile(Profile profile) async {
    final profiles = loadProfiles();
    profiles.add(profile);
    await saveProfiles(profiles);
  }

  /// Replaces the stored profile with the same id, persists the list.
  /// Returns false when no profile with that id exists.
  Future<bool> updateProfile(Profile profile) async {
    final profiles = loadProfiles();
    final index = profiles.indexWhere((Profile p) => p.id == profile.id);
    if (index == -1) {
      return false;
    }
    profiles[index] = profile;
    await saveProfiles(profiles);
    return true;
  }

  /// Removes the profile with [id] and persists the list. If the removed
  /// profile was the active one, the active id is cleared as well.
  Future<void> deleteProfile(String id) async {
    final profiles = loadProfiles();
    profiles.removeWhere((Profile profile) => profile.id == id);
    await saveProfiles(profiles);
    if (loadActiveProfileId() == id) {
      await saveActiveProfileId(null);
    }
  }

  /// Returns the profile with [id], or null when it does not exist.
  Profile? getProfile(String id) {
    for (final profile in loadProfiles()) {
      if (profile.id == id) {
        return profile;
      }
    }
    return null;
  }

  /// Returns the currently active profile, or null when none is active or
  /// the stored id no longer points at an existing profile.
  Profile? getActiveProfile() {
    final id = loadActiveProfileId();
    if (id == null) {
      return null;
    }
    return getProfile(id);
  }
}
