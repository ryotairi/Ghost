# Contributing to Ghost

Thanks for wanting to help. Ghost is a Flutter GUI for sing-box: Android gets a VPN
service, desktop gets local proxy ports and an optional system proxy. The core
(ghost-box) lives in a separate repository and stays open.

## Ways to help that are not code

- **Report bugs.** A good report saves hours: app version, platform and version,
  exact steps, what you expected, what happened, and the relevant lines from
  *Logs*. Redact subscription links, keys and anything personal before posting.
- **Translate.** The UI ships in English and Russian. Strings live in
  `lib/l10n/app_en.arb` (source of truth) and `lib/l10n/app_ru.arb`.
- **Test builds.** Try your provider's config on the platforms you own and report
  what breaks.
- **Help others.** The [Telegram channel](https://t.me/ghostproxyapp) is where most
  user questions get answered.

## Reporting a security issue

Please do not open a public issue. Email <rustyraven@extera.xyz> with the details and
a way to reproduce it. You will get a reply as soon as possible.

## Development setup

Requirements: Flutter (the Dart SDK constraint is in `pubspec.yaml`), plus the native
pieces for the platform you target.

```sh
flutter pub get
flutter run              # desktop or Android device
flutter test
flutter analyze
```

### Android (VPN mode)

The VPN path needs `libbox.aar`, built from the [ghost-box](https://source.extera.xyz/rustyraven/ghost-box)
checkout sitting next to this repository:

```sh
tool/build_libbox_android.sh
```

It needs Go and the sagernet `gomobile` fork; the script installs the toolchain bits
it needs. Without the AAR the app still builds and runs, but libbox reports itself as
unavailable.

### Desktop

The desktop build launches a `sing-box` binary from `assets/singbox/`:

```sh
tool/build_singbox_desktop.sh
```

That also expects the `ghost-box` checkout as a sibling directory. `assets/singbox/`
is not tracked by git.

## Code layout

- `lib/backend/` — platform and protocol plumbing: profiles, subscriptions, crypt
  links, config merging, sing-box process/VPN bridge, Clash API client.
- `lib/controllers/` — application state exposed through `provider`.
- `lib/pages/` — screens and reusable widgets.
- `lib/theme.dart`, `lib/utils/` — theming and small helpers.
- `test/` — unit and widget tests, one file per area.

Match the style of the file you are editing. Comments explain *why*, not *what*.

## Before opening a pull request

1. `dart format .` and `flutter analyze` are clean.
2. `flutter test` passes, and new behavior comes with a test.
3. The change is focused. Unrelated refactors and formatting sweeps belong in their
   own PR.
4. New dependencies are discussed in an issue first — this app is deliberately light.
5. Generated files (`lib/l10n/app_localizations*.dart`) are not edited by hand; change
   the `.arb` files instead.
6. Every new source file starts with the license header:

   ```dart
   // Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
   // SPDX-License-Identifier: AGPL-3.0-only
   ```

7. Commits are readable: a short imperative subject, details in the body when needed.

## Licensing of contributions

Ghost is licensed under the **GNU Affero General Public License v3.0 only**
(`AGPL-3.0-only`). By submitting a pull request you agree that your contribution is
licensed under the same terms **and** you accept the [CLA](CLA.md), which lets the
project keep offering commercial licenses alongside the AGPL. Without a signed CLA a
contribution cannot be merged.

Do not paste code from projects whose license is incompatible with the AGPL-3.0
(GPLv2-only, proprietary, source-available licenses such as BUSL, and so on). If you
are unsure, ask first.

The **Ghost** name and logo are covered by the separate [trademark policy](TRADEMARK.md);
forks must be renamed and re-branded.

## Review

Maintainers review in their own time. A PR may be asked to shrink in scope or to add
tests. Be patient and kind in review — that is the whole culture here.
