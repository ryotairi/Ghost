// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get navDashboard => 'Dashboard';

  @override
  String get navProfiles => 'Profiles';

  @override
  String get navGroups => 'Groups';

  @override
  String get navConnections => 'Connections';

  @override
  String get navLogs => 'Logs';

  @override
  String get navSettings => 'Settings';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonSave => 'Save';

  @override
  String get commonAdd => 'Add';

  @override
  String get dashboardStatusDisconnected => 'Disconnected';

  @override
  String get dashboardStatusConnecting => 'Connecting...';

  @override
  String get dashboardStatusConnected => 'Connected';

  @override
  String get dashboardCheckConnection => 'Check connection';

  @override
  String dashboardConnectionResult(String ip, String country) {
    return '$ip · $country';
  }

  @override
  String dashboardConnectionCheckFailed(String error) {
    return 'Could not check the connection: $error';
  }

  @override
  String get dashboardUpload => 'Upload';

  @override
  String get dashboardDownload => 'Download';

  @override
  String get dashboardDisconnect => 'Disconnect';

  @override
  String get dashboardStarting => 'Starting';

  @override
  String get dashboardConnect => 'Connect';

  @override
  String dashboardUptime(String duration) {
    return '$duration';
  }

  @override
  String get dashboardWaitingForSingbox =>
      'Waiting for sing-box to report ready...';

  @override
  String get dashboardTapConnectHint =>
      'Tap the power button to launch the active profile.';

  @override
  String dashboardTotalLabel(String total) {
    return 'total $total';
  }

  @override
  String get dashboardSession => 'Session';

  @override
  String get dashboardSessionUptime => 'Uptime';

  @override
  String get dashboardConnectionsLabel => 'connection(s)';

  @override
  String get dashboardSessionTotals => 'upload / download totals';

  @override
  String get dashboardNoActiveProfile =>
      'No active profile. Add one on the Profiles page, then come back.';

  @override
  String dashboardActiveProfile(String name) {
    return 'Active profile: $name';
  }

  @override
  String get dashboardStats => 'Statistics';

  @override
  String get dashboardManageProfiles => 'Manage profiles';

  @override
  String get profilesAdd => 'Add profile';

  @override
  String get profilesScanQr => 'Scan QR code';

  @override
  String get profilesScanUnsupported => 'QR scanning is available on Android.';

  @override
  String get profilesScanInvalid =>
      'This QR code is not a supported subscription or proxy link.';

  @override
  String get profilesShare => 'Share';

  @override
  String get profilesShareLink => 'Share link';

  @override
  String get profilesCopyLink => 'Copy link';

  @override
  String get profilesShowQr => 'Show QR';

  @override
  String get profilesLinkCopied => 'Link copied';

  @override
  String get profilesShareUnavailable =>
      'This profile cannot be exported as a single proxy link.';

  @override
  String get profilesQrUnavailable =>
      'This link is too large for a QR code or QR generation is unavailable.';

  @override
  String get profilesEmpty => 'No profiles yet.';

  @override
  String get profilesEmptyHint => 'Add a profile to be able to connect.';

  @override
  String get profilesDeleteConfirmTitle => 'Delete profile?';

  @override
  String profilesDeleteConfirmBody(String name) {
    return '\"$name\" will be removed permanently.';
  }

  @override
  String profilesActiveSnackbar(String name) {
    return '\"$name\" is now the active profile';
  }

  @override
  String get profilesSetActive => 'Set active';

  @override
  String profilesUpdated(String date) {
    return 'updated $date';
  }

  @override
  String profilesRemoteUrl(String url) {
    return 'remote: $url';
  }

  @override
  String get profilesActionsTooltip => 'Profile actions';

  @override
  String get profilesActiveMenu => 'Active profile';

  @override
  String get profilesEdit => 'Edit';

  @override
  String get profilesDelete => 'Delete';

  @override
  String get profilesRemoteUrlMode => 'Remote URL';

  @override
  String get profilesPasteJson => 'Paste JSON';

  @override
  String get profilesName => 'Name';

  @override
  String get profilesConfigUrl => 'Config URL';

  @override
  String get profilesConfigUrlHint =>
      'https://example.com/config.json or happ://crypt/...';

  @override
  String get profilesEncryptedLinkDetected => 'Encrypted link detected';

  @override
  String get profilesDecryptLink => 'Decrypt';

  @override
  String get profilesConfigLabel => 'Config (sing-box JSON or share links)';

  @override
  String get profilesConfigHint => '{ \"outbounds\": [ ... ] } or vless://...';

  @override
  String get profilesInvalidConfig =>
      'Config is not a valid sing-box JSON config or subscription.';

  @override
  String get profilesJsonEmpty => 'JSON object is empty';

  @override
  String get profilesJsonObjectExpected => 'Expected a JSON object';

  @override
  String profilesInvalidFetched(String detail) {
    return 'Fetched content is not a valid config or subscription:\n$detail';
  }

  @override
  String get profilesRemoteRawUnsupported =>
      'Remote subscriptions must contain a supported proxy. Raw sing-box configs can only be imported manually.';

  @override
  String profilesFetchFailed(String error) {
    return 'Fetch failed: $error';
  }

  @override
  String get profilesNameRequired => 'Please enter a profile name.';

  @override
  String profilesAddedSnackbar(String name) {
    return 'Profile \"$name\" added';
  }

  @override
  String profilesInvalidEditorConfig(String reason) {
    return 'Invalid config: $reason';
  }

  @override
  String get profilesNameEmpty => 'Name must not be empty.';

  @override
  String profilesSavedSnackbar(String name) {
    return 'Profile \"$name\" saved';
  }

  @override
  String get profilesDeletedSnackbar => 'Profile deleted';

  @override
  String get profilesEditorTitle => 'Edit profile';

  @override
  String get profilesDiscardTooltip => 'Discard changes';

  @override
  String profilesFetchedFrom(String url) {
    return 'Fetched from: $url';
  }

  @override
  String get profilesUpdateSubscription => 'Update subscription';

  @override
  String profilesUpdating(String name) {
    return 'Updating $name...';
  }

  @override
  String profilesUpdateOk(String name) {
    return 'Updated $name';
  }

  @override
  String profilesUpdateFailed(String error) {
    return 'Update failed: $error';
  }

  @override
  String get profilesCryptUnsupported =>
      'This encrypted link type is not supported yet.';

  @override
  String get profilesCryptInvalid => 'Could not decrypt the subscription link.';

  @override
  String get profilesUpdateAll => 'Update all subscriptions';

  @override
  String get profilesUpdatingAll => 'Updating subscriptions...';

  @override
  String profilesUpdateAllResult(int updated, int total) {
    return 'Updated $updated of $total subscriptions';
  }

  @override
  String get profilesNoSubscriptions => 'No subscriptions to update';

  @override
  String get subscriptionUpdateModeDialogTitle => 'How to update?';

  @override
  String get subscriptionUpdateModeDirect => 'Direct';

  @override
  String get subscriptionUpdateModeWhitelist => '🇷🇺 Whitelist mode';

  @override
  String get subscriptionUpdateWhitelistHelpTooltip =>
      'What is whitelist mode?';

  @override
  String get subscriptionUpdateWhitelistHelpTitle => 'Whitelist mode';

  @override
  String get subscriptionUpdateWhitelistHelpText =>
      'For Russia. Traffic goes through Yandex Translate; the subscription link, your device data and subscription servers are encrypted and hidden from Yandex.';

  @override
  String get subscriptionUpdateWhitelistHelpClose => 'Got it';

  @override
  String get groupsTestAllTooltip => 'Test all delays';

  @override
  String get groupsRefreshTooltip => 'Refresh';

  @override
  String get groupsEmpty => 'No proxy groups in the active config.';

  @override
  String groupsLoadFailed(String error) {
    return 'Failed to load proxies: $error';
  }

  @override
  String groupsSelectionFailed(String error) {
    return 'Selection failed: $error';
  }

  @override
  String groupsSubtitle(String type, String selection, int count) {
    return '$type - $selection - $count nodes';
  }

  @override
  String get groupsTimeout => 'timeout';

  @override
  String get groupsTestGroupTooltip => 'Test group delays';

  @override
  String get groupsTestDelayTooltip => 'Test delay';

  @override
  String get groupsNothingSelected => 'nothing selected';

  @override
  String get groupsConnectToInspect => 'Connect to inspect proxy groups.';

  @override
  String get groupsClashApiHint =>
      'The Clash API is only reachable while sing-box runs.';

  @override
  String get groupsRetry => 'Retry';

  @override
  String get serverSelectionHint =>
      'Choose a server. Each subscription has its own group; standalone profiles are collected under Ungrouped.';

  @override
  String serverSelectionGroupSubtitle(String selected, int count) {
    return '$selected - $count servers';
  }

  @override
  String get serverSelectionEmpty => 'No servers to choose yet.';

  @override
  String get serverSelectionEmptyHint =>
      'Add a config or subscription on the Profiles page.';

  @override
  String get serverSortTooltip => 'Sort servers';

  @override
  String get serverSortOrigin => 'Provider order';

  @override
  String get serverSortPing => 'By ping';

  @override
  String get serverSortName => 'By name';

  @override
  String get serverSelectionUngrouped => 'Ungrouped';

  @override
  String connectionsRefreshFailed(String error) {
    return 'Refresh failed: $error';
  }

  @override
  String connectionsCloseFailed(String error) {
    return 'Close failed: $error';
  }

  @override
  String connectionsCloseAllFailed(String error) {
    return 'Close all failed: $error';
  }

  @override
  String get connectionsRefreshTooltip => 'Refresh now';

  @override
  String get connectionsCloseAllTooltip => 'Close all connections';

  @override
  String get connectionsEmpty => 'No active connections.';

  @override
  String connectionsActiveCount(int count) {
    return '$count active';
  }

  @override
  String connectionsTotals(String up, String down) {
    return 'up $up / down $down';
  }

  @override
  String get connectionsUnknownHost => 'unknown host';

  @override
  String get connectionsCloseTooltip => 'Close connection';

  @override
  String connectionsChains(String chains) {
    return 'chains: $chains';
  }

  @override
  String connectionsRule(String rule) {
    return 'rule: $rule';
  }

  @override
  String get connectionsConnectToInspect =>
      'Connect to inspect active connections.';

  @override
  String get connectionsSingboxHint =>
      'The connection table is served by the running sing-box.';

  @override
  String get logsExitSelectMode => 'Exit text selection mode';

  @override
  String get logsSelectAll => 'Select all text';

  @override
  String get logsCopyAllTooltip => 'Copy all logs';

  @override
  String get logsCopied => 'Logs copied';

  @override
  String get logsAutoScrollOn => 'Auto-scroll: on';

  @override
  String get logsAutoScrollOff => 'Auto-scroll: off';

  @override
  String get logsClearTooltip => 'Clear logs';

  @override
  String get logsFilterAll => 'all';

  @override
  String get logsFilterProcess => 'process';

  @override
  String get logsFilterDebug => 'debug';

  @override
  String get logsFilterInfo => 'info';

  @override
  String get logsFilterWarning => 'warning';

  @override
  String get logsFilterError => 'error';

  @override
  String get logsStreaming => 'Streaming API logs';

  @override
  String get logsNotStreaming =>
      'Not streaming - connect to attach the API log stream';

  @override
  String logsEntriesCount(int count) {
    return '$count entries';
  }

  @override
  String get logsEmpty => 'No log entries for this filter yet.';

  @override
  String get settingsSavedSnackbar =>
      'Settings saved - applies on next connect';

  @override
  String get settingsTabGeneral => 'General';

  @override
  String get settingsTabApps => 'Apps';

  @override
  String get settingsTabRoutes => 'Routes';

  @override
  String get settingsSectionInbound => 'Local proxy inbound';

  @override
  String get settingsInboundSubtitle =>
      'Local proxies your apps connect to - each type can run simultaneously on its own port';

  @override
  String get settingsListenAddress => 'Listen address';

  @override
  String get settingsListenAddressError =>
      'Enter a listen address (e.g. 127.0.0.1)';

  @override
  String get settingsPort => 'Port';

  @override
  String get settingsPortRangeError => 'Port must be between 1 and 65535';

  @override
  String get settingsUsernameLabel => 'Username (optional)';

  @override
  String get settingsUsernameHelper => 'Leave empty to disable inbound auth';

  @override
  String get settingsPasswordLabel => 'Password (optional)';

  @override
  String get settingsConnectionMode => 'Connection mode';

  @override
  String get settingsConnectionModeSubtitle =>
      'How other apps reach the proxy - applies on the next connect';

  @override
  String get settingsConnectionModeTun => 'TUN';

  @override
  String get settingsConnectionModeProxy => 'Proxy';

  @override
  String get settingsConnectionModeTunHint =>
      'All traffic through a virtual interface (VPN)';

  @override
  String get settingsConnectionModeProxyHint =>
      'Apps use the local proxy ports themselves';

  @override
  String get settingsSectionTunnel => 'Tunnel';

  @override
  String get settingsTunnelSubtitle =>
      'TCP/IP stack of the tun interface the tunnel opens - applies on the next connect';

  @override
  String get settingsLinuxTunHint =>
      'On Linux, TUN needs root: Ghost asks for your sudo password when connecting (or grant the binary CAP_NET_ADMIN once with setcap)';

  @override
  String get settingsWindowsTunHint =>
      'On Windows, TUN needs Ghost to run as administrator. Proxy mode works without administrator rights';

  @override
  String get settingsTunStackLabel => 'TUN stack';

  @override
  String get settingsTunStackHelper => 'sing-box tun.stack (TUN mode only)';

  @override
  String get settingsTunStackSystemHint => 'system: kernel stack (needs root)';

  @override
  String get settingsTunStackMixedHint => 'mixed: gvisor TCP + system UDP';

  @override
  String get settingsTunStackGvisorHint =>
      'gvisor: userspace TCP+UDP (recommended)';

  @override
  String get settingsSniffer => 'Sniffer';

  @override
  String get settingsSnifferSubtitle =>
      'Sniff protocol and hostname of inbound connections (tun and local proxies)';

  @override
  String get settingsSectionDns => 'DNS';

  @override
  String get settingsDnsSubtitle =>
      'Servers for the sing-box dns section - applied when the connected profile has none of its own';

  @override
  String get settingsDnsTypeLabel => 'Type';

  @override
  String get settingsDnsAddressLabel => 'Address';

  @override
  String get settingsDnsLocalHint => '(OS resolver)';

  @override
  String get settingsDnsAddressHintIp => '8.8.8.8';

  @override
  String get settingsDnsAddressHintDoh => 'dns.google';

  @override
  String get settingsDnsLocalHelper => 'Uses the OS resolver';

  @override
  String get settingsDnsAddressError => 'Enter the DNS server address';

  @override
  String get settingsRemoveServerTooltip => 'Remove server';

  @override
  String get settingsDnsPortDefault53 => 'Default port 53';

  @override
  String get settingsDnsPortDefault853 => 'Default port 853';

  @override
  String get settingsAddServer => 'Add server';

  @override
  String get settingsDnsStrategyLabel => 'DNS strategy';

  @override
  String get settingsDnsStrategyHelper =>
      'Preferred IP version for DNS answers (dns.strategy)';

  @override
  String get settingsDnsHijack => 'Intercept DNS requests';

  @override
  String get settingsDnsHijackSubtitle =>
      'Answer DNS queries sent to any server with the DNS servers configured above';

  @override
  String get settingsSectionConnection => 'Connection';

  @override
  String get settingsClashApiUrlLabel => 'Clash API URL';

  @override
  String get settingsClashApiSecretLabel => 'Clash API secret';

  @override
  String get settingsClashSecretHelper =>
      'Leave empty when the API has no secret';

  @override
  String get settingsLogLevelLabel => 'Log level';

  @override
  String get settingsSystemProxy => 'Enable system proxy';

  @override
  String get settingsSystemProxySubtitle =>
      'Point the OS proxy at the mixed port while connected';

  @override
  String get settingsSaveButton => 'Save settings';

  @override
  String get settingsSectionAppearance => 'Appearance';

  @override
  String get settingsThemeSystem => 'Follow system';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsSectionAccent => 'Accent color';

  @override
  String get settingsAccentSubtitle =>
      'Tints buttons, highlights and switches.';

  @override
  String get settingsAccentSystem => 'System';

  @override
  String get settingsAccentViolet => 'Violet';

  @override
  String get settingsAccentBlue => 'Blue';

  @override
  String get settingsAccentTeal => 'Teal';

  @override
  String get settingsAccentGreen => 'Green';

  @override
  String get settingsAccentAmber => 'Amber';

  @override
  String get settingsAccentOrange => 'Orange';

  @override
  String get settingsAccentRed => 'Red';

  @override
  String get settingsAccentPink => 'Pink';

  @override
  String get settingsAccentSystemUnavailable =>
      'System accent is available on Android 12+; the default violet is used otherwise.';

  @override
  String get settingsAmoled => 'Pure black (AMOLED)';

  @override
  String get settingsAmoledSubtitle =>
      'Uses true black surfaces in the dark theme to save power on OLED screens.';

  @override
  String get settingsSectionAbout => 'About';

  @override
  String get settingsGhostClient => 'ghost client';

  @override
  String get settingsGhostClientSubtitle => 'Material 3 client for sing-box';

  @override
  String get settingsAboutThisApp => 'About';

  @override
  String get settingsAboutLegalese => 'GUI client for sing-box.';

  @override
  String get settingsCheckUpdates => 'Check for updates';

  @override
  String get settingsAutomaticUpdates => 'Automatic update checks';

  @override
  String get settingsAutomaticUpdatesSubtitle =>
      'Check Ghost releases on startup';

  @override
  String get updateAvailableTitle => 'Update available';

  @override
  String updateAvailableBody(String latest, String current) {
    return 'Ghost $latest is available. Installed version: $current.';
  }

  @override
  String get updateDownload => 'Download';

  @override
  String get updateCheckLatest => 'You have the latest version';

  @override
  String get updateCheckFailed => 'Could not check for updates';

  @override
  String get settingsBackendTitle => 'Backend';

  @override
  String get settingsBackendSubtitle =>
      'sing-box subprocess + Clash REST/WS client (lib/backend)';

  @override
  String get settingsClashApiNote =>
      'Some changes take effect on the next connection.';

  @override
  String get settingsRoutesDescription =>
      'Rules are inserted above the profile\'s own rules; reconnect to apply.';

  @override
  String get settingsRoutesAddRule => 'Add rule';

  @override
  String get settingsRoutesEnabledTooltip => 'Enabled';

  @override
  String get settingsRoutesEditRule => 'Edit rule';

  @override
  String get settingsRoutesDeleteRule => 'Delete rule';

  @override
  String get settingsRoutesMoveUp => 'Move up';

  @override
  String get settingsRoutesMoveDown => 'Move down';

  @override
  String get settingsRoutesMatchAll => 'match all';

  @override
  String settingsRoutesSummaryDomains(String domains) {
    return 'domains: $domains';
  }

  @override
  String settingsRoutesSummaryIp(String ip) {
    return 'ip: $ip';
  }

  @override
  String settingsRoutesSummaryPorts(String ports) {
    return 'ports: $ports';
  }

  @override
  String settingsRoutesSummaryNet(String net) {
    return 'net: $net';
  }

  @override
  String settingsRoutesSummaryProto(String proto) {
    return 'proto: $proto';
  }

  @override
  String settingsRoutesSummaryApps(String apps) {
    return 'apps: $apps';
  }

  @override
  String get settingsRoutesNameLabel => 'Name (optional)';

  @override
  String get settingsRoutesActionProxy => 'Proxy';

  @override
  String get settingsRoutesActionDirect => 'Bypass';

  @override
  String get settingsRoutesActionBlock => 'Block';

  @override
  String get settingsRoutesDomainsLabel => 'Domains';

  @override
  String get settingsRoutesDomainsHint =>
      'example.com, full:exact.com, keyword:ads';

  @override
  String get settingsRoutesDomainsHelper =>
      'Plain = suffix match, full: = exact match, keyword: = substring';

  @override
  String get settingsRoutesIpCidrsLabel => 'IP CIDRs';

  @override
  String get settingsRoutesIpCidrsHint => '203.0.113.0/24, 2001:db8::/32';

  @override
  String get settingsRoutesPortsLabel => 'Ports';

  @override
  String get settingsRoutesPortsHint => '80,443,8000-9000';

  @override
  String get settingsRoutesNetworkLabel => 'Network';

  @override
  String get settingsRoutesProtocolLabel => 'Protocol';

  @override
  String get settingsRoutesAny => 'Any';

  @override
  String get settingsRoutesTcp => 'TCP';

  @override
  String get settingsRoutesUdp => 'UDP';

  @override
  String get settingsRoutesHttp => 'HTTP';

  @override
  String get settingsRoutesTls => 'TLS';

  @override
  String get settingsRoutesQuic => 'QUIC';

  @override
  String get settingsRoutesDns => 'DNS';

  @override
  String get settingsRoutesPackagesLabel => 'App package names';

  @override
  String get settingsRoutesPackagesHint => 'com.example.app, com.other.app';

  @override
  String get settingsRoutesPackagesHelper =>
      'Android only - matches the app a connection comes from';

  @override
  String get settingsRoutesProfileLabel => 'Profile';

  @override
  String get settingsRoutesProfileActive => 'Active profile';

  @override
  String get settingsRoutesWarpLabel => 'When WARP is enabled';

  @override
  String get settingsRoutesWarpDefault => 'Default';

  @override
  String get settingsRoutesWarpOff => 'Off';

  @override
  String get settingsRoutesWarpOn => 'On';

  @override
  String get settingsRoutesExported => 'Rules exported';

  @override
  String settingsRoutesImported(int count) {
    return 'Imported $count';
  }

  @override
  String settingsRoutesImportFailed(String error) {
    return 'Import failed: $error';
  }

  @override
  String settingsRoutesExportFailed(String error) {
    return 'Export failed: $error';
  }

  @override
  String get settingsAppsModeProxyDesc => 'Selected apps use the proxy.';

  @override
  String get settingsAppsModeBypassDesc => 'Selected apps connect directly.';

  @override
  String get settingsAppsModeOffDesc => 'All apps use the proxy.';

  @override
  String get settingsAppsEmptyProxyClause =>
      'in proxy mode every app except ghost itself would use the tunnel';

  @override
  String get settingsAppsEmptyBypassClause =>
      'in bypass mode every app except ghost itself connects through the tunnel';

  @override
  String get settingsAppsEmptyOffClause =>
      'nothing is filtered and every app except ghost itself uses the tunnel';

  @override
  String get settingsAppsDesktopNote =>
      'Split tunneling applies to the Android VPN build - the desktop build ignores it (settings remain editable).';

  @override
  String get settingsAppsSectionTitle => 'Split tunneling';

  @override
  String get settingsAppsSubtitle =>
      'Filter the Android VPN tunnel by app - applies on the next connect';

  @override
  String get settingsAppsModeOffLabel => 'Off';

  @override
  String get settingsAppsModeProxyLabel => 'Proxy';

  @override
  String get settingsAppsModeBypassLabel => 'Bypass';

  @override
  String get settingsAppsEmptyList => 'No apps selected.';

  @override
  String get settingsAppsAddButton => 'Add apps';

  @override
  String get settingsAppsExportButton => 'Export';

  @override
  String get settingsAppsImportButton => 'Import';

  @override
  String get settingsAppsRemoveTooltip => 'Remove app';

  @override
  String settingsAppsCopiedSnackbar(int count) {
    return '$count package IDs copied';
  }

  @override
  String get settingsAppsClipboardEmpty => 'Clipboard has no package list';

  @override
  String settingsAppsImportedSnackbar(int added, int ignored) {
    return 'Imported $added ($ignored ignored)';
  }

  @override
  String get settingsAppsSearchLabel => 'Search installed apps';

  @override
  String settingsAppsLoadFailed(String error) {
    return 'Failed to load installed apps: $error';
  }

  @override
  String get settingsAppsManualButton => 'Enter package ID manually';

  @override
  String get settingsAppsNotInstalled => '(not installed)';

  @override
  String get settingsAppsDoneButton => 'Done';

  @override
  String get settingsAppsNoAppsFound =>
      'No installed apps found - enter a package ID manually below';

  @override
  String settingsAppsNoMatch(String query) {
    return 'No apps match \"$query\"';
  }

  @override
  String get settingsAppsAddPackageTitle => 'Add package ID';

  @override
  String get settingsAppsPackageIdLabel => 'Package ID';

  @override
  String get settingsAppsPackageIdHint => 'com.example.app';

  @override
  String get settingsAppsPackageIdError =>
      'Enter a package id like com.example.app';

  @override
  String get settingsWarpTitle => 'WARP';

  @override
  String get settingsWarpDescription =>
      'Protect your outbound traffic with Cloudflare WARP.';

  @override
  String get settingsWarpEnable => 'Enable WARP';

  @override
  String get settingsWarpGenerateFirst => 'Generate a WARP config first.';

  @override
  String get settingsWarpMode => 'WARP mode';

  @override
  String get settingsWarpTransport => 'MASQUE transport';

  @override
  String get settingsWarpUpstreamNote =>
      'WireGuard and HTTP/3 need an upstream that forwards UDP; HTTP/2 works over TCP-only proxies.';

  @override
  String get settingsWarpEndpoint => 'IP address';

  @override
  String get settingsWarpEndpointHelper =>
      'IPv4 or IPv6; empty uses the Cloudflare default endpoint';

  @override
  String get settingsWarpEndpointError =>
      'Enter a numeric IPv4 or IPv6 address, or leave the field empty.';

  @override
  String get settingsWarpPort => 'Port';

  @override
  String get settingsWarpPortHelper => '1-65535; empty uses the automatic port';

  @override
  String get settingsWarpPortError => 'Port must be between 1 and 65535';

  @override
  String get settingsWarpSni => 'MASQUE SNI (optional)';

  @override
  String get settingsWarpGenerate => 'Generate';

  @override
  String get settingsWarpRegenerate => 'Reset';

  @override
  String get settingsWarpGenerated =>
      'WARP config is ready. Cloudflare credentials are generated and cached on the next connection through the proxy.';

  @override
  String get settingsWarpApplyNote => 'Applies on the next reconnect.';

  @override
  String get settingsDeviceIdentity => 'Device identity';

  @override
  String get settingsDeviceHwidSection => 'Hardware ID';

  @override
  String get settingsDeviceHwid => 'HWID';

  @override
  String get settingsDeviceHwidSubtitle =>
      'Generated on this device. Only sent when a subscription enables it.';

  @override
  String get settingsDeviceHwidCopy => 'Copy HWID';

  @override
  String get settingsDeviceHwidCopied => 'HWID copied';

  @override
  String get settingsDeviceHwidReset => 'Reset';

  @override
  String get settingsDeviceHwidResetTitle => 'Reset HWID?';

  @override
  String get settingsDeviceHwidResetBody =>
      'The subscription server will see this device as a new one. Subscriptions that bind to the old HWID may stop working.';

  @override
  String get settingsDeviceHwidResetDone => 'HWID reset';

  @override
  String get settingsDeviceSection => 'Device values';

  @override
  String get settingsDeviceModel => 'Device model';

  @override
  String get settingsDeviceOs => 'Device OS';

  @override
  String get settingsDeviceOsVersion => 'OS version';

  @override
  String get settingsDeviceOverrideHint =>
      'Leave empty to report the real value.';

  @override
  String get settingsDeviceUserAgentSection => 'User-Agent';

  @override
  String get settingsDeviceUserAgent => 'Subscription User-Agent';

  @override
  String get settingsDeviceUserAgentHelper => 'Empty uses Ghost/<app version>.';

  @override
  String get settingsDeviceUserAgentTemplates => 'Templates';

  @override
  String settingsDeviceUserAgentResolved(String value) {
    return 'Sends: $value';
  }

  @override
  String get profilesMenuPortal => 'Web portal';

  @override
  String get profilesMenuSupport => 'Support';

  @override
  String get profilesOpenUrlFailed => 'Could not open the link';

  @override
  String profilesTrafficUsed(String used) {
    return '$used used';
  }

  @override
  String profilesTrafficOfTotal(String used, String total) {
    return '$used of $total';
  }

  @override
  String profilesDaysLeft(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days left',
      one: '1 day left',
    );
    return '$_temp0';
  }

  @override
  String get profilesExpiresToday => 'Expires today';

  @override
  String get profilesExpired => 'Expired';

  @override
  String get profileSendHwid => 'Send HWID on update';

  @override
  String get profileSendHwidSubtitle =>
      'Adds this device\'s HWID header when the subscription updates. Disable it if the provider does not require it.';

  @override
  String get settingsTelegramChannel => 'Telegram channel';

  @override
  String get onboardingTelegramTitle => 'Stay in touch';

  @override
  String get onboardingTelegramBody =>
      'Join our Telegram channel for updates, tips and help.';

  @override
  String get onboardingTelegramJoin => 'Open Telegram';

  @override
  String get commonNotNow => 'Not now';

  @override
  String get dashboardSubscription => 'Subscription';

  @override
  String get linuxSudoTitle => 'Root access required';

  @override
  String get linuxSudoMessage =>
      'TUN mode on Linux needs root privileges to create the tunnel interface. Enter your sudo password to connect.';

  @override
  String get linuxSudoPasswordLabel => 'sudo password';

  @override
  String get linuxSudoConfirm => 'Connect';
}
