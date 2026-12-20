import 'package:flutter/widgets.dart';

import 'package:ghost_proxy/l10n/app_localizations.dart';

/// Convenience accessor for the app's localizations. Use `context.l10n`
/// anywhere below the [MaterialApp] to read translated UI strings.
///
/// The getter is non-nullable: `nullable-getter: false` in l10n.yaml.
extension L10nX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}
