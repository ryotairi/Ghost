// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import '../backend/crypt_links.dart';
import '../backend/device_identity.dart';
import '../backend/platform_capabilities.dart';
import '../backend/profile_store.dart';
import '../backend/profile_sharing.dart';
import '../backend/subscription_fetcher.dart';
import '../backend/subscription_info.dart';
import '../backend/subscription_parser.dart';
import '../backend/url_opener.dart';
import '../backend/whitelist_subscription_fetcher.dart';
import '../controllers/profiles_controller.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/l10n.dart';
import 'qr_scanner_page.dart';

/// Source a new profile config can come from.
enum _AddMode { remote, paste }

/// How an INDIVIDUAL subscription update fetches its content.
///
///  - [SubscriptionUpdateMode.direct]: the normal direct fetch
///    ([fetchSubscriptionInput], unchanged behavior);
///  - [SubscriptionUpdateMode.whitelist]: the request is sealed and sent
///    directly through the Yandex Translate wrapper around the Ghost
///    subscription server so link, device data and subscription servers
///    stay hidden from the network provider (for "white-list" censored
///    networks), see [fetchWhitelistSubscriptionInput].
enum SubscriptionUpdateMode { direct, whitelist }

/// Profiles management: list, add via remote URL or pasted JSON, full-screen
/// JSON editor, delete, and set active. Also pushed as a route from the
/// Dashboard's "Manage profiles" action; its add and update-all entry points
/// are shared with the Dashboard app-bar via [showAddProfileDialog] and
/// [updateAllSubscriptions].
class ProfilesPage extends StatelessWidget {
  const ProfilesPage({super.key, this.urlOpener = defaultUrlOpener});

  /// Opens portal/support subscription links through the platform
  /// ([defaultUrlOpener]); on a `false` hand-off the tile reports the
  /// failure with a snackbar. Injectable in tests.
  final UrlOpener urlOpener;

  @override
  Widget build(BuildContext context) {
    final ProfilesController controller = context.watch<ProfilesController>();
    final List<Profile> profiles = controller.profiles;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.navProfiles),
        actionsPadding: const EdgeInsets.only(right: 16),
        actions: <Widget>[
          // The camera QR scanner only exists on Android; desktop builds
          // hide the button instead of offering an action that cannot work.
          if (PlatformCapabilities.current.supportsQrScanner)
            IconButton(
              tooltip: context.l10n.profilesScanQr,
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () => _scanProfileQr(context),
            ),
          IconButton(
            tooltip: context.l10n.profilesUpdateAll,
            icon: const Icon(Icons.sync),
            onPressed: () => updateAllSubscriptions(context),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showAddProfileDialog(context),
        icon: const Icon(Icons.add),
        label: Text(context.l10n.profilesAdd),
      ),
      body: profiles.isEmpty
          ? const _EmptyProfilesView()
          : ListView.builder(
              padding: const EdgeInsets.only(top: 4, bottom: 96),
              itemCount: profiles.length,
              itemBuilder: (BuildContext context, int index) {
                return _ProfileTile(
                  profile: profiles[index],
                  urlOpener: urlOpener,
                );
              },
            ),
    );
  }
}

class _EmptyProfilesView extends StatelessWidget {
  const _EmptyProfilesView();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.folder_open,
            size: 48,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(context.l10n.profilesEmpty),
          const SizedBox(height: 4),
          Text(context.l10n.profilesEmptyHint),
        ],
      ),
    );
  }
}

/// Scans and validates one importable input, then opens the existing add
/// dialog prefilled in remote or pasted mode. The add path remains the single
/// place that fetches/decrypts/validates and persists profiles.
Future<void> _scanProfileQr(BuildContext context) async {
  if (!Platform.isAndroid) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.profilesScanUnsupported)),
    );
    return;
  }
  final String? scanned = await Navigator.of(context).push<String>(
    MaterialPageRoute<String>(
      builder: (BuildContext context) => const QrScannerPage(),
    ),
  );
  if (!context.mounted || scanned == null || scanned.isEmpty) return;
  final String value = scanned.trim();
  final bool remote =
      value.startsWith('https://') ||
      RegExp(r'^happ://crypt(?:[1-5])?/', caseSensitive: false).hasMatch(value);
  final bool proxy = RegExp(
    r'^(vless|vmess|trojan|ss|hysteria2|hy2|tuic|tuic5|socks|socks4|socks5|http|https|wireguard|wg|awg|vpn|masque|slipstream|dnstt|ssh)://',
    caseSensitive: false,
  ).hasMatch(value);
  if (!remote && !proxy) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.profilesScanInvalid)));
    return;
  }
  await showAddProfileDialog(context, initialInput: value);
}

Future<void> _showProfileShareDialog(
  BuildContext context,
  Profile profile,
) async {
  final String? link = shareLinkForProfile(profile);
  if (link == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.profilesShareUnavailable)),
    );
    return;
  }
  final Uint8List? png = await qrPng(link);
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(context.l10n.profilesShare),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (png != null)
              ClipRRect(
                borderRadius: GhostShape.mediumRadius,
                child: ColoredBox(
                  color: Colors.white,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Image.memory(png, width: 260, height: 260),
                  ),
                ),
              )
            else
              Text(context.l10n.profilesQrUnavailable),
            const SizedBox(height: 12),
            SelectableText(
              link,
              maxLines: 5,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton.icon(
          icon: const Icon(Icons.copy_outlined),
          label: Text(context.l10n.profilesCopyLink),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(context.l10n.profilesLinkCopied)),
              );
            }
          },
        ),
        FilledButton.icon(
          icon: const Icon(Icons.share_outlined),
          label: Text(context.l10n.profilesShareLink),
          onPressed: () => shareText(link),
        ),
      ],
    ),
  );
}

class _ProfileTile extends StatelessWidget {
  const _ProfileTile({required this.profile, required this.urlOpener});

  final Profile profile;

  /// Opens the subscription's portal/support links (wired through the
  /// hosting [ProfilesPage]).
  final UrlOpener urlOpener;

  Future<void> _openEditor(BuildContext context) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => _ProfileEditorPage(profile: profile),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.profilesDeleteConfirmTitle),
        content: Text(
          dialogContext.l10n.profilesDeleteConfirmBody(profile.name),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          FilledButton(
            style: dialogFilledButtonStyle,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.profilesDelete),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await context.read<ProfilesController>().deleteProfile(profile.id);
    }
  }

  Future<void> _setActive(BuildContext context) async {
    await context.read<ProfilesController>().setActiveProfile(profile.id);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.profilesActiveSnackbar(profile.name)),
          ),
        );
    }
  }

  Future<void> _updateFromRemote(BuildContext context) {
    // The shared entry point asks direct/whitelist first (or cancels) and
    // then runs the existing update pipeline.
    return updateSubscription(context, profile);
  }

  /// The single source of menu entries shared by the trailing popup menu
  /// button and the long-press context menu.
  List<PopupMenuEntry<String>> _buildMenuEntries(
    BuildContext menuContext, {
    required bool isActive,
  }) {
    final SubscriptionInfo subscription = profile.subscription;
    return <PopupMenuEntry<String>>[
      if (subscription.portalUrl != null)
        PopupMenuItem<String>(
          value: 'portal',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.public),
            title: Text(menuContext.l10n.profilesMenuPortal),
          ),
        ),
      if (subscription.supportUrl != null)
        PopupMenuItem<String>(
          value: 'support',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.support_agent),
            title: Text(menuContext.l10n.profilesMenuSupport),
          ),
        ),
      PopupMenuItem<String>(
        value: 'share',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.share_outlined),
          title: Text(menuContext.l10n.profilesShare),
        ),
      ),
      PopupMenuItem<String>(
        value: 'activate',
        enabled: !isActive,
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.check_circle_outline),
          title: Text(
            isActive
                ? menuContext.l10n.profilesActiveMenu
                : menuContext.l10n.profilesSetActive,
          ),
        ),
      ),
      PopupMenuItem<String>(
        value: 'update',
        enabled: (profile.remoteUrl ?? '').isNotEmpty,
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.sync),
          title: Text(menuContext.l10n.profilesUpdateSubscription),
        ),
      ),
      PopupMenuItem<String>(
        value: 'edit',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.edit_outlined),
          title: Text(menuContext.l10n.profilesEdit),
        ),
      ),
      PopupMenuItem<String>(
        value: 'delete',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.delete_outline),
          title: Text(menuContext.l10n.profilesDelete),
        ),
      ),
    ];
  }

  /// The single dispatcher for every menu action, used by both the trailing
  /// popup menu button and the long-press context menu.
  void _handleMenuAction(BuildContext context, String action) {
    switch (action) {
      case 'portal':
        _openSubscriptionUrl(context, profile.subscription.portalUrl);
      case 'support':
        _openSubscriptionUrl(context, profile.subscription.supportUrl);
      case 'share':
        _showProfileShareDialog(context, profile);
      case 'activate':
        _setActive(context);
      case 'update':
        _updateFromRemote(context);
      case 'edit':
        _openEditor(context);
      case 'delete':
        _confirmDelete(context);
    }
  }

  /// Opens [url] through the page's [urlOpener]; a `false` hand-off (the
  /// opener never throws) is reported with a snackbar.
  Future<void> _openSubscriptionUrl(BuildContext context, String? url) async {
    if (url == null || url.isEmpty) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool opened = await urlOpener(url);
    if (!opened && context.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l10n.profilesOpenUrlFailed)));
    }
  }

  /// Opens the same menu as the trailing popup menu button as a context menu
  /// anchored at [globalPosition] (from a long-press on the row).
  Future<void> _showMenuAt(
    BuildContext context,
    Offset globalPosition, {
    required bool isActive,
  }) async {
    final String? action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: _buildMenuEntries(context, isActive: isActive),
    );
    if (action != null && context.mounted) {
      _handleMenuAction(context, action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ProfilesController controller = context.watch<ProfilesController>();
    final bool isActive = controller.activeProfileId == profile.id;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: GestureDetector(
        onLongPressStart: (LongPressStartDetails details) {
          unawaited(
            _showMenuAt(context, details.globalPosition, isActive: isActive),
          );
        },
        child: ListTile(
          leading: Tooltip(
            message: context.l10n.profilesSetActive,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _setActive(context),
                child: Icon(
                  isActive
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: isActive ? colorScheme.primary : colorScheme.outline,
                ),
              ),
            ),
          ),
          title: Text(
            profile.name,
            style: textTheme.titleMedium?.copyWith(
              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 2),
              Text(
                context.l10n.profilesUpdated(
                  formatDateTime(profile.updatedAt.toIso8601String()),
                ),
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              if ((profile.remoteUrl ?? '').isNotEmpty)
                Text(
                  context.l10n.profilesRemoteUrl(profile.remoteUrl!),
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ..._buildSubscriptionLines(context, profile.subscription),
            ],
          ),
          // Re-selecting the active profile is fine while connected; the
          // change applies the next time the tunnel is started.
          trailing: PopupMenuButton<String>(
            tooltip: context.l10n.profilesActionsTooltip,
            onSelected: (String action) => _handleMenuAction(context, action),
            itemBuilder: (BuildContext menuContext) =>
                _buildMenuEntries(menuContext, isActive: isActive),
          ),
          onTap: () => _setActive(context),
        ),
      ),
    );
  }

  /// The subscription metadata lines appended to the tile subtitle (same
  /// bodySmall/onSurfaceVariant style as the updated/remote-url lines):
  /// the traffic counter ("X of Y" with a positive total, "X used"
  /// otherwise), the expiry countdown line and the provider's announce
  /// text, if any.
  List<Widget> _buildSubscriptionLines(
    BuildContext context,
    SubscriptionInfo subscription,
  ) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final TextStyle? lineStyle = textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final int? used = subscription.usedBytes;
    final int? daysLeft = subscription.daysLeftAt(DateTime.now());
    final String? announce = subscription.announce?.trim();
    return <Widget>[
      if (used != null)
        Text(
          subscription.total != null && subscription.total! > 0
              ? context.l10n.profilesTrafficOfTotal(
                  formatBytes(used),
                  formatBytes(subscription.total!),
                )
              : context.l10n.profilesTrafficUsed(formatBytes(used)),
          style: lineStyle,
        ),
      if (subscription.expire != null && daysLeft != null)
        Text(
          daysLeft > 0
              ? context.l10n.profilesDaysLeft(daysLeft)
              : daysLeft == 0
              ? context.l10n.profilesExpiresToday
              : context.l10n.profilesExpired,
          style: lineStyle,
        ),
      // The provider's announcement (plain text or decoded Base64) is a
      // short note about the subscription, so it rides the same subtitle
      // lines, in italics to set it apart from the counters.
      if (announce != null && announce.isNotEmpty)
        Text(announce, style: lineStyle?.copyWith(fontStyle: FontStyle.italic)),
    ];
  }
}

/// Modal dialog to add a profile from a remote URL or pasted JSON config.
class _AddProfileDialog extends StatefulWidget {
  const _AddProfileDialog({this.initialInput});

  final String? initialInput;

  @override
  State<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends State<_AddProfileDialog> {
  _AddMode _mode = _AddMode.remote;
  bool _busy = false;
  bool _decrypting = false;
  String? _error;
  List<String> _pendingWarnings = <String>[];
  String? _defaultName;

  /// Whether the new profile carries the device HWID header on its
  /// subscription updates; defaults to true (see Profile.sendHwid).
  bool _sendHwid = true;

  /// Subscription metadata captured from the remote fetch's headers during
  /// [_resolveConfig]; empty for pasted configs and persisted with the
  /// created profile in [_create].
  SubscriptionInfo _pendingInfo = SubscriptionInfo.none;
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _jsonController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _urlController.addListener(_onUrlChanged);
    final String? input = widget.initialInput;
    if (input == null || input.isEmpty) return;
    if (input.startsWith('https://') ||
        RegExp(
          r'^happ://crypt(?:[1-5])?/',
          caseSensitive: false,
        ).hasMatch(input)) {
      _mode = _AddMode.remote;
      _urlController.text = input;
    } else {
      _mode = _AddMode.paste;
      _jsonController.text = input;
    }
  }

  @override
  void dispose() {
    _urlController.removeListener(_onUrlChanged);
    _nameController.dispose();
    _urlController.dispose();
    _jsonController.dispose();
    super.dispose();
  }

  void _onUrlChanged() {
    if (mounted) setState(() {});
  }

  bool get _encryptedLinkDetected {
    if (_mode != _AddMode.remote) return false;
    final String value = _urlController.text.trim();
    return value.isNotEmpty && isCryptLink(value);
  }

  Future<void> _decryptLink() async {
    final String encrypted = _urlController.text.trim();
    if (encrypted.isEmpty || _decrypting) return;
    setState(() {
      _decrypting = true;
      _error = null;
    });
    try {
      // Yield once so the disabled button can paint before RSA/ChaCha work.
      await Future<void>.delayed(Duration.zero);
      final String decrypted = resolveCryptLink(encrypted).trim();
      if (!mounted) return;
      _urlController.value = TextEditingValue(
        text: decrypted,
        selection: TextSelection.collapsed(offset: decrypted.length),
      );
      setState(() => _decrypting = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _decrypting = false;
        _error = describeSubscriptionError(error, context.l10n);
      });
    }
  }

  /// Returns the raw config text, or null (after showing an error) when the
  /// input could not be turned into a valid sing-box JSON config. Share-link
  /// and subscription content is converted via [parseSubscriptionContent];
  /// parse warnings are kept in [_pendingWarnings] and any proxy name found
  /// in [_defaultName] for the caller to use.
  Future<String?> _resolveConfig() async {
    // Captured before the async fetch below so no context lookup happens
    // across an async gap.
    final AppLocalizations l10n = context.l10n;
    if (_mode == _AddMode.paste) {
      final String text = _jsonController.text.trim();
      final ParseResult parsed = parseSubscriptionContent(text);
      if (parsed.proxies.isNotEmpty) {
        _pendingWarnings = List<String>.of(parsed.warnings);
        _defaultName = parsed.proxies.first.name;
        return buildSingboxConfig(parsed.proxies);
      }
      if (validateConfig(text, l10n) == null) {
        _pendingWarnings = List<String>.of(parsed.warnings);
        _defaultName = null;
        return text;
      }
      String error = context.l10n.profilesInvalidConfig;
      if (parsed.warnings.isNotEmpty) {
        error += '\n${parsed.warnings.join('\n')}';
      }
      setState(() {
        _error = error;
      });
      return null;
    }
    final String url = _urlController.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Identity headers (UA + optional X-HWID) resolved once, before the
      // async fetch below. A crypt link swaps its UA inside the fetcher.
      final Map<String, String> headers = headersFor(context, _sendHwid);
      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        url,
        identityHeaders: headers,
      );
      _pendingInfo = result.info;
      final String body = result.body;
      final String payload = stripSubscriptionMetaDirectives(body);
      final ParseResult parsed = parseSubscriptionContent(payload);
      if (parsed.proxies.isNotEmpty) {
        _pendingWarnings = List<String>.of(parsed.warnings);
        // The provider's own title (profile-title header or a body
        // directive) names the subscription better than an arbitrary first
        // server, so prefer it when the field was left empty.
        _defaultName = _preferredName(parsed.proxies.first.name);
        return buildSingboxConfig(parsed.proxies);
      }
      final String? invalidReason = validateConfig(payload, l10n);
      if (invalidReason != null) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = context.l10n.profilesInvalidFetched(
              parsed.warnings.isEmpty
                  ? invalidReason
                  : parsed.warnings.join('\n'),
            );
          });
        }
        return null;
      }
      // A valid, nonempty JSON object with no supported proxies is a raw
      // sing-box config. Network content must never become a trusted full
      // config: remote subscriptions have to provide at least one supported
      // proxy, and whole raw configs are accepted only via manual paste.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.profilesInvalidFetched(
            l10n.profilesRemoteRawUnsupported,
          );
        });
      }
      return null;
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = context.l10n.profilesFetchFailed(
            describeSubscriptionError(error, context.l10n),
          );
        });
      }
      return null;
    }
  }

  /// The default profile name: the provider's `profile-title` when the
  /// subscription supplied one, otherwise [fallback] (the first proxy's
  /// name for link-based subscriptions, null for full configs).
  String? _preferredName(String? fallback) {
    final String? title = _pendingInfo.title?.trim();
    if (title != null && title.isNotEmpty) {
      return title;
    }
    return fallback;
  }

  Future<void> _create() async {
    // Localized strings are read up front so no context lookup happens after
    // the async config-resolution gap below.
    final l10n = context.l10n;
    _pendingWarnings = <String>[];
    _defaultName = null;
    _pendingInfo = SubscriptionInfo.none;
    final String? config = await _resolveConfig();
    if (config == null) {
      return;
    }
    String name = _nameController.text.trim();
    if (name.isEmpty && _defaultName != null && _defaultName!.isNotEmpty) {
      name = _defaultName!;
    }
    if (name.isEmpty) {
      setState(() {
        _error = l10n.profilesNameRequired;
      });
      return;
    }
    if (!mounted) {
      return;
    }
    final ProfilesController profilesController = context
        .read<ProfilesController>();
    final Profile created = await profilesController.addProfile(
      name: name,
      rawConfig: config,
      remoteUrl: _mode == _AddMode.remote ? _urlController.text.trim() : null,
      sendHwid: _sendHwid,
    );
    // The subscription response carried metadata (traffic/expiry/contacts):
    // persist it alongside the freshly created profile.
    if (!_pendingInfo.isEmpty && mounted) {
      await profilesController.updateProfile(
        created.copyWith(subscription: _pendingInfo),
      );
    }
    if (!mounted) {
      return;
    }
    String message = l10n.profilesAddedSnackbar(name);
    if (_pendingWarnings.isNotEmpty) {
      message += '\n${_pendingWarnings.join('\n')}';
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: _pendingWarnings.isEmpty
              ? const Duration(seconds: 4)
              : const Duration(seconds: 8),
        ),
      );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(context.l10n.profilesAdd),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SegmentedButton<_AddMode>(
                segments: <ButtonSegment<_AddMode>>[
                  ButtonSegment<_AddMode>(
                    value: _AddMode.remote,
                    icon: const Icon(Icons.cloud_download_outlined),
                    label: Text(context.l10n.profilesRemoteUrlMode),
                  ),
                  ButtonSegment<_AddMode>(
                    value: _AddMode.paste,
                    icon: const Icon(Icons.content_paste),
                    label: Text(context.l10n.profilesPasteJson),
                  ),
                ],
                selected: <_AddMode>{_mode},
                onSelectionChanged: (Set<_AddMode> selection) {
                  setState(() {
                    _mode = selection.first;
                    _error = null;
                  });
                },
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: context.l10n.profilesName,
                  prefixIcon: const Icon(Icons.label_outline),
                ),
              ),
              const SizedBox(height: 12),
              if (_mode == _AddMode.remote) ...<Widget>[
                TextField(
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: context.l10n.profilesConfigUrl,
                    prefixIcon: const Icon(Icons.link),
                    hintText: context.l10n.profilesConfigUrlHint,
                  ),
                  onSubmitted: (_) => _create(),
                ),
                if (_encryptedLinkDetected) ...<Widget>[
                  const SizedBox(height: 8),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colorScheme.secondaryContainer,
                      borderRadius: GhostShape.mediumRadius,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.info_outline,
                            size: 20,
                            color: colorScheme.onSecondaryContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              context.l10n.profilesEncryptedLinkDetected,
                              style: TextStyle(
                                color: colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _decrypting ? null : _decryptLink,
                            child: Text(context.l10n.profilesDecryptLink),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.l10n.profileSendHwid),
                  subtitle: Text(context.l10n.profileSendHwidSubtitle),
                  value: _sendHwid,
                  onChanged: (bool value) => setState(() => _sendHwid = value),
                ),
              ] else
                TextField(
                  controller: _jsonController,
                  keyboardType: TextInputType.multiline,
                  minLines: 6,
                  maxLines: 10,
                  decoration: InputDecoration(
                    labelText: context.l10n.profilesConfigLabel,
                    prefixIcon: const Icon(Icons.data_object),
                    hintText: context.l10n.profilesConfigHint,
                  ),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(color: colorScheme.error, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
        FilledButton(
          style: dialogFilledButtonStyle,
          onPressed: _busy ? null : _create,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.l10n.commonAdd),
        ),
      ],
    );
  }
}

/// Subscription fetch headers from the device identity: the resolved
/// User-Agent always, `X-HWID` only when [sendHwid], plus the
/// model/OS/OS-version headers. Read from the [DeviceIdentityController]
/// synchronously (always BEFORE an async gap).
Map<String, String> headersFor(BuildContext context, bool sendHwid) {
  return context.read<DeviceIdentityController>().requestHeaders(
    sendHwid: sendHwid,
  );
}

/// Shared entry point for updating ONE subscription, used by BOTH the
/// profile tile's Update menu entry and the Dashboard's per-subscription
/// sync button. FIRST asks how to update - direct or whitelist mode with
/// a Russian flag ([SubscriptionUpdateMode]); cancel/dismiss does no fetch
/// and no mutation. After a choice the existing update pipeline runs
/// (snackbars, identity headers, [_fetchUpdatedProfile], deleted-profile
/// guard, [ProfilesController.updateProfile]); "update all" intentionally
/// keeps calling the direct pipeline WITHOUT this dialog.
Future<void> updateSubscription(BuildContext context, Profile profile) async {
  final SubscriptionUpdateMode? mode = await showDialog<SubscriptionUpdateMode>(
    context: context,
    builder: (BuildContext dialogContext) =>
        const _SubscriptionUpdateModeDialog(),
  );
  if (mode == null || !context.mounted) {
    return;
  }
  await _runSubscriptionUpdate(context, profile, mode);
}

/// The per-subscription update pipeline shared by every individual-update
/// path (direct or whitelist): "updating" snackbar, one guarded fetch +
/// persist, "updated" snackbar, or the failure snackbar with the same
/// error text the add dialog / direct flow use.
Future<void> _runSubscriptionUpdate(
  BuildContext context,
  Profile profile,
  SubscriptionUpdateMode mode,
) async {
  // Captured before the async fetch below so no context lookup happens
  // across an async gap.
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final ProfilesController controller = context.read<ProfilesController>();
  final AppLocalizations l10n = context.l10n;
  // Identity headers (UA + optional X-HWID) are resolved ONCE here,
  // before the async fetch below starts.
  final Map<String, String> headers = headersFor(context, profile.sendHwid);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(l10n.profilesUpdating(profile.name))),
    );
  try {
    final Profile updated = await _fetchUpdatedProfile(
      profile,
      l10n,
      headers: headers,
      mode: mode,
    );
    // The user may have deleted the profile while the fetch was running.
    if (!controller.profiles.any((Profile p) => p.id == profile.id)) {
      return;
    }
    await controller.updateProfile(updated);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(l10n.profilesUpdateOk(profile.name))),
      );
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            l10n.profilesUpdateFailed(describeSubscriptionError(e, l10n)),
          ),
        ),
      );
  }
}

/// The direct/whitelist choice dialog for ONE subscription update: exactly
/// two options, no explanatory body. Cancel/dismiss (barrier tap) is a
/// no-op for the caller. The help IconButton beside the whitelist option
/// opens a SHORT explanation dialog WITHOUT losing this choice dialog
/// (both float on the root navigator).
class _SubscriptionUpdateModeDialog extends StatelessWidget {
  const _SubscriptionUpdateModeDialog();

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.subscriptionUpdateModeDialogTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.subscriptionUpdateModeDirect),
            onTap: () =>
                Navigator.of(context).pop(SubscriptionUpdateMode.direct),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.subscriptionUpdateModeWhitelist),
            trailing: IconButton(
              key: const ValueKey<String>('subscription-update-whitelist-help'),
              tooltip: l10n.subscriptionUpdateWhitelistHelpTooltip,
              icon: const Icon(Icons.help_outline),
              onPressed: () => _openHelpDialog(context),
            ),
            onTap: () =>
                Navigator.of(context).pop(SubscriptionUpdateMode.whitelist),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
      ],
    );
  }
}

/// The SECOND short dialog behind the whitelist option's help IconButton:
/// one title, one short explanation, one close action - nothing more. It
/// floats above (without closing) the open choice dialog.
void _openHelpDialog(BuildContext context) {
  final AppLocalizations l10n = context.l10n;
  showDialog<void>(
    context: context,
    builder: (BuildContext helpContext) => AlertDialog(
      title: Text(l10n.subscriptionUpdateWhitelistHelpTitle),
      content: Text(l10n.subscriptionUpdateWhitelistHelpText),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(helpContext).pop(),
          child: Text(l10n.subscriptionUpdateWhitelistHelpClose),
        ),
      ],
    ),
  );
}

/// Maps a subscription fetch error to the user-facing detail text used in
/// the "could not fetch / update failed" messages: unsupported encrypted
/// link schemes (incy) get the localized "not supported" text, crypt links
/// that cannot be decrypted get the localized decryption-failure text, and
/// everything else keeps its `toString()` (HTTP status, invalid URL, ...).
String describeSubscriptionError(Object error, AppLocalizations l10n) {
  if (error is CryptUnsupportedException) {
    return l10n.profilesCryptUnsupported;
  }
  if (error is CryptLinkException) {
    return l10n.profilesCryptInvalid;
  }
  return '$error';
}

/// Returns a human-readable reason when [text] is not a JSON object, or null
/// when it parses as one (empty objects are rejected too). Reason messages are
/// localized via [l10n].
String? validateConfig(String text, AppLocalizations l10n) {
  try {
    final Object? decoded = jsonDecode(text);
    if (decoded is Map<String, Object?>) {
      return decoded.isEmpty ? l10n.profilesJsonEmpty : null;
    }
    return l10n.profilesJsonObjectExpected;
  } on FormatException catch (error) {
    return error.message;
  }
}

/// Re-fetches [profile]'s subscription URL and replaces the stored
/// [Profile.rawConfig]. Throws on network or validation failure, in which
/// case the stored profile is left untouched.
///
/// The remote content mirrors the add dialog's remote branch: subscription
/// and share-link content is converted via [parseSubscriptionContent] /
/// [buildSingboxConfig]; otherwise the body must pass [validateConfig] as a
/// sing-box JSON object and is stored verbatim. When the response carried
/// subscription headers they are persisted as the profile's
/// [Profile.subscription]; a response without them resets the stored
/// metadata to "nothing known" ([SubscriptionInfo.none]).
///
/// The individual [mode] selects the transport: [SubscriptionUpdateMode.direct]
/// (the default, used by "update all" too) calls the existing
/// [fetchSubscriptionInput]; [SubscriptionUpdateMode.whitelist] seals the
/// request and sends it directly through the encrypted Ghost subscription
/// server behind the Yandex Translate wrapper ([fetchWhitelistSubscriptionInput]).
Future<Profile> _fetchUpdatedProfile(
  Profile profile,
  AppLocalizations l10n, {
  required Map<String, String> headers,
  SubscriptionUpdateMode mode = SubscriptionUpdateMode.direct,
}) async {
  // The stored remote value may itself be a Happ/v2RayTun crypt link: the
  // fetcher resolves it locally and presents the decrypted URL with the
  // matching client's User-Agent.
  final Future<SubscriptionFetchResult> result;
  switch (mode) {
    case SubscriptionUpdateMode.direct:
      result = fetchSubscriptionInput(
        profile.remoteUrl!,
        identityHeaders: headers,
      );
    case SubscriptionUpdateMode.whitelist:
      result = fetchWhitelistSubscriptionInput(
        profile.remoteUrl!,
        identityHeaders: headers,
      );
  }
  final SubscriptionFetchResult fetched = await result;
  final String payload = stripSubscriptionMetaDirectives(fetched.body);
  final ParseResult parsed = parseSubscriptionContent(payload);
  String rawConfig = payload;
  if (parsed.proxies.isNotEmpty) {
    rawConfig = buildSingboxConfig(parsed.proxies);
  } else {
    final String? reason = validateConfig(payload, l10n);
    if (reason != null) {
      throw Exception(reason);
    }
    // Valid, nonempty JSON object without a supported proxy: a raw sing-box
    // config. Remote content may not replace the profile with a trusted full
    // config; leave the stored profile untouched.
    throw Exception(l10n.profilesRemoteRawUnsupported);
  }
  return profile.copyWith(
    rawConfig: rawConfig,
    updatedAt: DateTime.now(),
    subscription: fetched.info.isEmpty ? SubscriptionInfo.none : fetched.info,
  );
}

/// Modal dialog to add a profile from a remote URL or pasted JSON config,
/// also reachable from the Dashboard's app-bar add action. Opens the same
/// [_AddProfileDialog] the Profiles page FAB uses.
Future<void> showAddProfileDialog(
  BuildContext context, {
  String? initialInput,
}) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) =>
        _AddProfileDialog(initialInput: initialInput),
  );
}

/// Re-fetches the subscription URL of every profile that has one, one after
/// another, persisting each refreshed config, and reports how many
/// subscriptions were updated via a snackbar. Shared by the Profiles page
/// app-bar action and the Dashboard's app-bar update-all action.
Future<void> updateAllSubscriptions(BuildContext context) async {
  // Captured before the async fetches below so no context lookup happens
  // across an async gap.
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final ProfilesController controller = context.read<ProfilesController>();
  final AppLocalizations l10n = context.l10n;
  // The device identity controller is read ONCE here; each profile's
  // headers (with/without the X-HWID header) are derived from it right
  // before its fetch.
  final DeviceIdentityController deviceIdentity = context
      .read<DeviceIdentityController>();
  final List<Profile> remote = controller.profiles
      .where((Profile p) => (p.remoteUrl ?? '').isNotEmpty)
      .toList();
  if (remote.isEmpty) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.profilesNoSubscriptions)));
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(l10n.profilesUpdatingAll)));
  int failedCount = 0;
  for (final Profile p in remote) {
    try {
      final Profile updated = await _fetchUpdatedProfile(
        p,
        l10n,
        headers: deviceIdentity.requestHeaders(sendHwid: p.sendHwid),
      );
      // The user may have deleted the profile while the fetch was running.
      if (!controller.profiles.any((Profile profile) => profile.id == p.id)) {
        failedCount++;
        continue;
      }
      await controller.updateProfile(updated);
    } catch (_) {
      failedCount++;
    }
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          l10n.profilesUpdateAllResult(
            remote.length - failedCount,
            remote.length,
          ),
        ),
      ),
    );
}

/// Full-screen sing-box JSON config editor for an existing [Profile].
class _ProfileEditorPage extends StatefulWidget {
  const _ProfileEditorPage({required this.profile});

  final Profile profile;

  @override
  State<_ProfileEditorPage> createState() => _ProfileEditorPageState();
}

class _ProfileEditorPageState extends State<_ProfileEditorPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _configController;

  /// Whether subscription fetches for this profile carry the device HWID
  /// header (only reachable when the profile has a remote URL).
  late bool _sendHwid;
  bool _dirty = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.profile.name);
    _configController = TextEditingController(text: widget.profile.rawConfig);
    _sendHwid = widget.profile.sendHwid;
    _prettyPrint();
    _nameController.addListener(_markDirty);
    _configController.addListener(_markDirty);
  }

  void _markDirty() {
    if (!_dirty) {
      setState(() {
        _dirty = true;
      });
    }
  }

  /// Reformats the stored config with indentation for readability; keeps the
  /// raw text untouched when parsing fails (so the user can fix it).
  void _prettyPrint() {
    try {
      final Object? decoded = jsonDecode(_configController.text);
      if (decoded is Map) {
        _configController.text = const JsonEncoder.withIndent('  ')
            .convert(decoded);
      }
    } on FormatException {
      // Leave the raw text; validation errors surface on save.
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _configController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String config = _configController.text.trim();
    final String? invalidReason = validateConfig(config, context.l10n);
    String rawConfig = config;
    String defaultName = '';
    List<String> warnings = <String>[];
    if (invalidReason != null) {
      // Not a JSON object: accept share-link/subscription content too.
      final ParseResult parsed = parseSubscriptionContent(config);
      if (parsed.proxies.isEmpty) {
        String error = context.l10n.profilesInvalidEditorConfig(invalidReason);
        if (parsed.warnings.isNotEmpty) {
          error += '\n${parsed.warnings.join('\n')}';
        }
        setState(() {
          _error = error;
        });
        return;
      }
      rawConfig = buildSingboxConfig(parsed.proxies);
      defaultName = parsed.proxies.first.name;
      warnings = List<String>.of(parsed.warnings);
    }
    String name = _nameController.text.trim();
    if (name.isEmpty) {
      name = defaultName;
    }
    if (name.isEmpty) {
      setState(() {
        _error = context.l10n.profilesNameEmpty;
      });
      return;
    }
    await context.read<ProfilesController>().updateProfile(
      widget.profile.copyWith(
        name: name,
        rawConfig: rawConfig,
        updatedAt: DateTime.now(),
        sendHwid: _sendHwid,
      ),
    );
    if (!mounted) {
      return;
    }
    String message = context.l10n.profilesSavedSnackbar(name);
    if (warnings.isNotEmpty) {
      message += '\n${warnings.join('\n')}';
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: warnings.isEmpty
              ? const Duration(seconds: 4)
              : const Duration(seconds: 8),
        ),
      );
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.profilesDeleteConfirmTitle),
        content: Text(
          dialogContext.l10n.profilesDeleteConfirmBody(widget.profile.name),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          FilledButton(
            style: dialogFilledButtonStyle,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.profilesDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await context.read<ProfilesController>().deleteProfile(widget.profile.id);
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(context.l10n.profilesDeletedSnackbar)),
      );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.profilesEditorTitle),
        actions: <Widget>[
          IconButton(
            tooltip: context.l10n.profilesDiscardTooltip,
            icon: const Icon(Icons.close),
            onPressed: _dirty
                ? () {
                    setState(() {
                      _error = null;
                      _nameController.text = widget.profile.name;
                      _configController.text = widget.profile.rawConfig;
                      _dirty = false;
                    });
                  }
                : null,
          ),
          IconButton(
            tooltip: context.l10n.commonSave,
            icon: const Icon(Icons.save_outlined),
            onPressed: _save,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: context.l10n.profilesName,
                  prefixIcon: const Icon(Icons.label_outline),
                ),
              ),
            ),
            if ((widget.profile.remoteUrl ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  context.l10n.profilesFetchedFrom(widget.profile.remoteUrl!),
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _error!,
                  style: TextStyle(color: colorScheme.error, fontSize: 13),
                ),
              ),
            if ((widget.profile.remoteUrl ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.l10n.profileSendHwid),
                  subtitle: Text(context.l10n.profileSendHwidSubtitle),
                  value: _sendHwid,
                  onChanged: (bool value) => setState(() => _sendHwid = value),
                ),
              ),
            Expanded(
              flex: 10,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  controller: _configController,
                  keyboardType: TextInputType.multiline,
                  maxLines: null,
                  expands: true,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.4,
                  ),
                  decoration: InputDecoration(
                    labelText: context.l10n.profilesConfigLabel,
                    alignLabelWithHint: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: BottomAppBar(
        color: colorScheme.surface,
        child: Row(
          children: <Widget>[
            Expanded(
              child: FilledButton.icon(
                onPressed: _save,
                icon: const Icon(Icons.save_outlined),
                label: Text(context.l10n.commonSave),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _delete,
                icon: const Icon(Icons.delete_outline),
                label: Text(context.l10n.profilesDelete),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
