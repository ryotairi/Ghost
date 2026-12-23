// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:ghost_proxy/utils/l10n.dart';

import '../theme.dart';

/// Asks for the sudo password Linux TUN mode needs to create the tunnel
/// interface (see `LinuxElevationService`). Resolves with the entered
/// password, or null when the user cancels - a cancelled prompt means the
/// tunnel is NOT started.
///
/// Layout follows the ExteraNext input dialogs: a compact AlertDialog with a
/// message above the field, an outlined Cancel action and a filled primary
/// action. The field is obscured, never autocorrected and never logged - the
/// value only travels to `sudo -S` over stdin.
Future<String?> showLinuxSudoPasswordDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (BuildContext context) => const _LinuxSudoPasswordDialog(),
  );
}

class _LinuxSudoPasswordDialog extends StatefulWidget {
  const _LinuxSudoPasswordDialog();

  @override
  State<_LinuxSudoPasswordDialog> createState() =>
      _LinuxSudoPasswordDialogState();
}

class _LinuxSudoPasswordDialogState extends State<_LinuxSudoPasswordDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String password = _controller.text;
    if (password.isEmpty) {
      return;
    }
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.lock_outline),
      title: Text(context.l10n.linuxSudoTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 384),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              context.l10n.linuxSudoMessage,
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              obscureText: true,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: context.l10n.linuxSudoPasswordLabel,
                prefixIcon: const Icon(Icons.key),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
        FilledButton(
          style: dialogFilledButtonStyle,
          // An empty password cannot authenticate; keep the action disabled
          // instead of letting sudo fail on an empty line.
          onPressed: _controller.text.isEmpty ? null : _submit,
          child: Text(context.l10n.linuxSudoConfirm),
        ),
      ],
    );
  }
}
