// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/utils/l10n.dart';

import '../backend/update_checker.dart';
import '../backend/url_opener.dart';

/// Shows the shared update dialog for [update]: latest and installed
/// versions, a "Not now" dismissal and a Download action opening
/// [ForgejoRelease.htmlUrl] through [urlOpener]. Release notes stay out of
/// scope.
///
/// A `false` hand-off from the opener is reported with the existing
/// profilesOpenUrlFailed snackbar.
Future<void> showAppUpdateDialog(
  BuildContext context,
  AppUpdate update, {
  UrlOpener urlOpener = defaultUrlOpener,
}) {
  final AppLocalizations l10n = context.l10n;
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final String latest = update.release.tagName;
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: Text(l10n.updateAvailableTitle),
        content: Text(l10n.updateAvailableBody(latest, update.currentVersion)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.commonNotNow),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              unawaited(_downloadRelease(messenger, l10n, update, urlOpener));
            },
            child: Text(l10n.updateDownload),
          ),
        ],
      );
    },
  );
}

/// Opens the release page; a failed hand-off surfaces the shared URL-failure
/// snackbar when the messenger is still mounted.
Future<void> _downloadRelease(
  ScaffoldMessengerState messenger,
  AppLocalizations l10n,
  AppUpdate update,
  UrlOpener urlOpener,
) async {
  final bool opened = await urlOpener(update.release.htmlUrl);
  if (!opened && messenger.mounted) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.profilesOpenUrlFailed)));
  }
}
