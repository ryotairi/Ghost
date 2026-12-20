// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

/// App-owned outbound links shared by the UI pages.

library;

/// The app's Telegram channel: shown once on first launch (the invitation
/// dialog) and pinned permanently as a centered footer link at the bottom
/// of the settings page.
const String ghostTelegramUrl = 'https://t.me/ghostproxyapp';

/// SharedPreferences flag: the one-time Telegram invitation has been
/// shown. Persisted (to `true`) BEFORE the invitation dialog opens so a
/// crash or kill mid-dialog can never re-prompt on the next launch.
const String telegramPromptStorageKey = 'ghost_proxy.telegramPrompted';
