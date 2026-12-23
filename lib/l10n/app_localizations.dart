import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ru.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ru'),
  ];

  /// Main navigation label and Dashboard page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Dashboard'**
  String get navDashboard;

  /// Main navigation label and Profiles page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Profiles'**
  String get navProfiles;

  /// Main navigation label and Groups page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Groups'**
  String get navGroups;

  /// Main navigation label and Connections page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Connections'**
  String get navConnections;

  /// Main navigation label and Logs page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Logs'**
  String get navLogs;

  /// Main navigation label and Settings page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// Generic dialog cancel button, shared across pages.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get commonCancel;

  /// Generic save button label, shared across pages and dialogs.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get commonSave;

  /// Generic add/confirm button label, shared across dialogs.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get commonAdd;

  /// Dashboard status line while the tunnel is stopped.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get dashboardStatusDisconnected;

  /// Dashboard status line while the tunnel is starting up.
  ///
  /// In en, this message translates to:
  /// **'Connecting...'**
  String get dashboardStatusConnecting;

  /// Dashboard status line while the tunnel is running.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get dashboardStatusConnected;

  /// Dashboard button querying the public VPN egress IP and country.
  ///
  /// In en, this message translates to:
  /// **'Check connection'**
  String get dashboardCheckConnection;

  /// Public VPN egress address and ISO country code.
  ///
  /// In en, this message translates to:
  /// **'{ip} · {country}'**
  String dashboardConnectionResult(String ip, String country);

  /// Snackbar when the public IP lookup fails.
  ///
  /// In en, this message translates to:
  /// **'Could not check the connection: {error}'**
  String dashboardConnectionCheckFailed(String error);

  /// Rate card label for the upload rate and totals.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get dashboardUpload;

  /// Rate card label for the download rate and totals.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get dashboardDownload;

  /// Hero button tooltip while connected; stops the tunnel.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get dashboardDisconnect;

  /// Hero button tooltip while sing-box is launching.
  ///
  /// In en, this message translates to:
  /// **'Starting'**
  String get dashboardStarting;

  /// Hero button tooltip while disconnected; starts the tunnel.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get dashboardConnect;

  /// Live connection uptime shown under the hero button.
  ///
  /// In en, this message translates to:
  /// **'{duration}'**
  String dashboardUptime(String duration);

  /// Hint under the hero button while connecting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for sing-box to report ready...'**
  String get dashboardWaitingForSingbox;

  /// Hint under the hero button when disconnected.
  ///
  /// In en, this message translates to:
  /// **'Tap the power button to launch the active profile.'**
  String get dashboardTapConnectHint;

  /// Cumulative traffic line under the rate in a rate card.
  ///
  /// In en, this message translates to:
  /// **'total {total}'**
  String dashboardTotalLabel(String total);

  /// Session card section header.
  ///
  /// In en, this message translates to:
  /// **'Session'**
  String get dashboardSession;

  /// Session card row label for the connection uptime.
  ///
  /// In en, this message translates to:
  /// **'Uptime'**
  String get dashboardSessionUptime;

  /// Session card row label next to the connection count.
  ///
  /// In en, this message translates to:
  /// **'connection(s)'**
  String get dashboardConnectionsLabel;

  /// Session card row label for the cumulative traffic.
  ///
  /// In en, this message translates to:
  /// **'upload / download totals'**
  String get dashboardSessionTotals;

  /// Profile hint card when no profile is active.
  ///
  /// In en, this message translates to:
  /// **'No active profile. Add one on the Profiles page, then come back.'**
  String get dashboardNoActiveProfile;

  /// Profile hint card showing the active profile name.
  ///
  /// In en, this message translates to:
  /// **'Active profile: {name}'**
  String dashboardActiveProfile(String name);

  /// Dashboard button label toggling the compact statistics panel.
  ///
  /// In en, this message translates to:
  /// **'Statistics'**
  String get dashboardStats;

  /// Dashboard button opening the full Profiles page.
  ///
  /// In en, this message translates to:
  /// **'Manage profiles'**
  String get dashboardManageProfiles;

  /// Profiles page FAB and add-profile dialog title.
  ///
  /// In en, this message translates to:
  /// **'Add profile'**
  String get profilesAdd;

  /// Profiles action opening the Android QR scanner.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get profilesScanQr;

  /// Message when native QR scanning is unavailable.
  ///
  /// In en, this message translates to:
  /// **'QR scanning is available on Android.'**
  String get profilesScanUnsupported;

  /// Message after scanning unsupported QR content.
  ///
  /// In en, this message translates to:
  /// **'This QR code is not a supported subscription or proxy link.'**
  String get profilesScanInvalid;

  /// Profile action opening link and QR sharing.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get profilesShare;

  /// Button opening the system text share sheet.
  ///
  /// In en, this message translates to:
  /// **'Share link'**
  String get profilesShareLink;

  /// Button copying an exported profile/subscription link.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get profilesCopyLink;

  /// Button displaying the exported link as a QR code.
  ///
  /// In en, this message translates to:
  /// **'Show QR'**
  String get profilesShowQr;

  /// Snackbar after copying an exported link.
  ///
  /// In en, this message translates to:
  /// **'Link copied'**
  String get profilesLinkCopied;

  /// Message when a local outbound type cannot be serialized.
  ///
  /// In en, this message translates to:
  /// **'This profile cannot be exported as a single proxy link.'**
  String get profilesShareUnavailable;

  /// Message when native QR generation fails.
  ///
  /// In en, this message translates to:
  /// **'This link is too large for a QR code or QR generation is unavailable.'**
  String get profilesQrUnavailable;

  /// Empty-state headline on the Profiles page.
  ///
  /// In en, this message translates to:
  /// **'No profiles yet.'**
  String get profilesEmpty;

  /// Empty-state hint on the Profiles page.
  ///
  /// In en, this message translates to:
  /// **'Add a profile to be able to connect.'**
  String get profilesEmptyHint;

  /// Delete-profile confirmation dialog title.
  ///
  /// In en, this message translates to:
  /// **'Delete profile?'**
  String get profilesDeleteConfirmTitle;

  /// Delete-profile confirmation dialog body.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" will be removed permanently.'**
  String profilesDeleteConfirmBody(String name);

  /// Snackbar shown after a profile is set active.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" is now the active profile'**
  String profilesActiveSnackbar(String name);

  /// Tooltip and menu item to make a profile the active one.
  ///
  /// In en, this message translates to:
  /// **'Set active'**
  String get profilesSetActive;

  /// Profile tile subtitle with the last-update timestamp.
  ///
  /// In en, this message translates to:
  /// **'updated {date}'**
  String profilesUpdated(String date);

  /// Profile tile subtitle showing the remote config URL.
  ///
  /// In en, this message translates to:
  /// **'remote: {url}'**
  String profilesRemoteUrl(String url);

  /// Tooltip of the profile tile popup menu button.
  ///
  /// In en, this message translates to:
  /// **'Profile actions'**
  String get profilesActionsTooltip;

  /// Popup menu item shown for the already-active profile.
  ///
  /// In en, this message translates to:
  /// **'Active profile'**
  String get profilesActiveMenu;

  /// Popup menu item opening the profile editor.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get profilesEdit;

  /// Popup menu item and editor button deleting a profile.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get profilesDelete;

  /// Segmented-button option: fetch the config from a URL.
  ///
  /// In en, this message translates to:
  /// **'Remote URL'**
  String get profilesRemoteUrlMode;

  /// Segmented-button option: paste the config directly.
  ///
  /// In en, this message translates to:
  /// **'Paste JSON'**
  String get profilesPasteJson;

  /// Profile name field label in the add dialog and editor.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get profilesName;

  /// Remote config URL field label in the add dialog.
  ///
  /// In en, this message translates to:
  /// **'Config URL'**
  String get profilesConfigUrl;

  /// Remote config URL field hint (crypt links are accepted too).
  ///
  /// In en, this message translates to:
  /// **'https://example.com/config.json or happ://crypt/...'**
  String get profilesConfigUrlHint;

  /// Short notice below the add-profile URL field when a supported encrypted link is detected.
  ///
  /// In en, this message translates to:
  /// **'Encrypted link detected'**
  String get profilesEncryptedLinkDetected;

  /// Button replacing an encrypted subscription link with its decrypted value.
  ///
  /// In en, this message translates to:
  /// **'Decrypt'**
  String get profilesDecryptLink;

  /// Config content field label in the add dialog and editor.
  ///
  /// In en, this message translates to:
  /// **'Config (sing-box JSON or share links)'**
  String get profilesConfigLabel;

  /// Config content field hint in the add dialog.
  ///
  /// In en, this message translates to:
  /// **'{ \"outbounds\": [ ... ] } or vless://...'**
  String get profilesConfigHint;

  /// Error when pasted content is not a config or subscription.
  ///
  /// In en, this message translates to:
  /// **'Config is not a valid sing-box JSON config or subscription.'**
  String get profilesInvalidConfig;

  /// Validation reason when the pasted JSON object has no entries.
  ///
  /// In en, this message translates to:
  /// **'JSON object is empty'**
  String get profilesJsonEmpty;

  /// Validation reason when the pasted content is not a JSON object.
  ///
  /// In en, this message translates to:
  /// **'Expected a JSON object'**
  String get profilesJsonObjectExpected;

  /// Error when fetched content is not a config or subscription.
  ///
  /// In en, this message translates to:
  /// **'Fetched content is not a valid config or subscription:\n{detail}'**
  String profilesInvalidFetched(String detail);

  /// Error when fetched remote content is a proxy-free raw sing-box config; raw configs are only accepted via manual paste.
  ///
  /// In en, this message translates to:
  /// **'Remote subscriptions must contain a supported proxy. Raw sing-box configs can only be imported manually.'**
  String get profilesRemoteRawUnsupported;

  /// Error when the remote config cannot be fetched.
  ///
  /// In en, this message translates to:
  /// **'Fetch failed: {error}'**
  String profilesFetchFailed(String error);

  /// Error when adding a profile without a name.
  ///
  /// In en, this message translates to:
  /// **'Please enter a profile name.'**
  String get profilesNameRequired;

  /// Snackbar shown after a profile is added.
  ///
  /// In en, this message translates to:
  /// **'Profile \"{name}\" added'**
  String profilesAddedSnackbar(String name);

  /// Editor error showing why the config is invalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid config: {reason}'**
  String profilesInvalidEditorConfig(String reason);

  /// Editor error when saving without a name.
  ///
  /// In en, this message translates to:
  /// **'Name must not be empty.'**
  String get profilesNameEmpty;

  /// Snackbar shown after a profile is saved in the editor.
  ///
  /// In en, this message translates to:
  /// **'Profile \"{name}\" saved'**
  String profilesSavedSnackbar(String name);

  /// Snackbar shown after a profile is deleted.
  ///
  /// In en, this message translates to:
  /// **'Profile deleted'**
  String get profilesDeletedSnackbar;

  /// Profile editor page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Edit profile'**
  String get profilesEditorTitle;

  /// Tooltip of the editor close/discard action.
  ///
  /// In en, this message translates to:
  /// **'Discard changes'**
  String get profilesDiscardTooltip;

  /// Editor line showing the profile's remote source URL.
  ///
  /// In en, this message translates to:
  /// **'Fetched from: {url}'**
  String profilesFetchedFrom(String url);

  /// Popup menu item re-fetching the profile's subscription URL.
  ///
  /// In en, this message translates to:
  /// **'Update subscription'**
  String get profilesUpdateSubscription;

  /// Progress snackbar while a profile's subscription is refreshed.
  ///
  /// In en, this message translates to:
  /// **'Updating {name}...'**
  String profilesUpdating(String name);

  /// Snackbar shown after a profile's subscription is refreshed.
  ///
  /// In en, this message translates to:
  /// **'Updated {name}'**
  String profilesUpdateOk(String name);

  /// Snackbar when refreshing a profile's subscription fails.
  ///
  /// In en, this message translates to:
  /// **'Update failed: {error}'**
  String profilesUpdateFailed(String error);

  /// Error when a crypt link uses an encrypted scheme this app has no keys for (e.g. incy).
  ///
  /// In en, this message translates to:
  /// **'This encrypted link type is not supported yet.'**
  String get profilesCryptUnsupported;

  /// Error when a crypt link is malformed or no bundled key decrypts it.
  ///
  /// In en, this message translates to:
  /// **'Could not decrypt the subscription link.'**
  String get profilesCryptInvalid;

  /// Tooltip of the app-bar action refreshing every subscription.
  ///
  /// In en, this message translates to:
  /// **'Update all subscriptions'**
  String get profilesUpdateAll;

  /// Progress snackbar while all subscriptions are refreshed.
  ///
  /// In en, this message translates to:
  /// **'Updating subscriptions...'**
  String get profilesUpdatingAll;

  /// Snackbar reporting the subscription refresh results.
  ///
  /// In en, this message translates to:
  /// **'Updated {updated} of {total} subscriptions'**
  String profilesUpdateAllResult(int updated, int total);

  /// Snackbar when no profile has a remote URL to refresh.
  ///
  /// In en, this message translates to:
  /// **'No subscriptions to update'**
  String get profilesNoSubscriptions;

  /// Title of the per-subscription update choice dialog (direct vs whitelist mode).
  ///
  /// In en, this message translates to:
  /// **'How to update?'**
  String get subscriptionUpdateModeDialogTitle;

  /// Choice dialog option: the normal direct subscription fetch.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get subscriptionUpdateModeDirect;

  /// Choice dialog option: fetch through the encrypted Ghost subscription server behind the Yandex Translate wrapper (for white-list censored networks). Carries the Russian flag.
  ///
  /// In en, this message translates to:
  /// **'🇷🇺 Whitelist mode'**
  String get subscriptionUpdateModeWhitelist;

  /// Tooltip of the help IconButton beside the whitelist option in the update choice dialog.
  ///
  /// In en, this message translates to:
  /// **'What is whitelist mode?'**
  String get subscriptionUpdateWhitelistHelpTooltip;

  /// Title of the short explanation dialog behind the whitelist option's help button.
  ///
  /// In en, this message translates to:
  /// **'Whitelist mode'**
  String get subscriptionUpdateWhitelistHelpTitle;

  /// Short explanation text of the whitelist-mode help dialog.
  ///
  /// In en, this message translates to:
  /// **'For Russia. Traffic goes through Yandex Translate; the subscription link, your device data and subscription servers are encrypted and hidden from Yandex.'**
  String get subscriptionUpdateWhitelistHelpText;

  /// Close action of the whitelist-mode help dialog.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get subscriptionUpdateWhitelistHelpClose;

  /// Tooltip of the groups page test-all action.
  ///
  /// In en, this message translates to:
  /// **'Test all delays'**
  String get groupsTestAllTooltip;

  /// Tooltip of the groups page refresh action.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get groupsRefreshTooltip;

  /// Empty-state headline when the config has no groups.
  ///
  /// In en, this message translates to:
  /// **'No proxy groups in the active config.'**
  String get groupsEmpty;

  /// Groups page error when loading proxies fails.
  ///
  /// In en, this message translates to:
  /// **'Failed to load proxies: {error}'**
  String groupsLoadFailed(String error);

  /// Snackbar when selecting a group member fails.
  ///
  /// In en, this message translates to:
  /// **'Selection failed: {error}'**
  String groupsSelectionFailed(String error);

  /// Group tile subtitle: type, current selection, member count.
  ///
  /// In en, this message translates to:
  /// **'{type} - {selection} - {count} nodes'**
  String groupsSubtitle(String type, String selection, int count);

  /// Delay badge label when the delay test timed out.
  ///
  /// In en, this message translates to:
  /// **'timeout'**
  String get groupsTimeout;

  /// Tooltip of the per-group delay test action.
  ///
  /// In en, this message translates to:
  /// **'Test group delays'**
  String get groupsTestGroupTooltip;

  /// Tooltip of the per-member delay test action.
  ///
  /// In en, this message translates to:
  /// **'Test delay'**
  String get groupsTestDelayTooltip;

  /// Group subtitle fragment when no member is selected.
  ///
  /// In en, this message translates to:
  /// **'nothing selected'**
  String get groupsNothingSelected;

  /// Groups page empty-state headline while disconnected.
  ///
  /// In en, this message translates to:
  /// **'Connect to inspect proxy groups.'**
  String get groupsConnectToInspect;

  /// Groups page empty-state hint while disconnected.
  ///
  /// In en, this message translates to:
  /// **'The Clash API is only reachable while sing-box runs.'**
  String get groupsClashApiHint;

  /// Retry button on the groups error view.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get groupsRetry;

  /// Hint at the top of the offline server picker shown on the Groups page and the Dashboard (subscriptions grouped per card, standalone profiles under the Ungrouped card).
  ///
  /// In en, this message translates to:
  /// **'Choose a server. Each subscription has its own group; standalone profiles are collected under Ungrouped.'**
  String get serverSelectionHint;

  /// Subscription group subtitle: the effective selected server tag and the server count.
  ///
  /// In en, this message translates to:
  /// **'{selected} - {count} servers'**
  String serverSelectionGroupSubtitle(String selected, int count);

  /// Server picker empty-state headline when no profile offers selectable servers.
  ///
  /// In en, this message translates to:
  /// **'No servers to choose yet.'**
  String get serverSelectionEmpty;

  /// Server picker empty-state hint pointing at the Profiles page.
  ///
  /// In en, this message translates to:
  /// **'Add a config or subscription on the Profiles page.'**
  String get serverSelectionEmptyHint;

  /// Tooltip of the per-subscription sort menu button in the Dashboard/offline server picker.
  ///
  /// In en, this message translates to:
  /// **'Sort servers'**
  String get serverSortTooltip;

  /// Sort menu entry keeping a subscription's servers in provider/config order.
  ///
  /// In en, this message translates to:
  /// **'Provider order'**
  String get serverSortOrigin;

  /// Sort menu entry ordering a subscription's measured servers by delay, failed/untested servers after them.
  ///
  /// In en, this message translates to:
  /// **'By ping'**
  String get serverSortPing;

  /// Sort menu entry ordering a subscription's servers by their visible display name.
  ///
  /// In en, this message translates to:
  /// **'By name'**
  String get serverSortName;

  /// Title of the single group collecting every ordinary (standalone) profile's servers in the offline server picker.
  ///
  /// In en, this message translates to:
  /// **'Ungrouped'**
  String get serverSelectionUngrouped;

  /// Connections page error when refreshing fails.
  ///
  /// In en, this message translates to:
  /// **'Refresh failed: {error}'**
  String connectionsRefreshFailed(String error);

  /// Snackbar when closing one connection fails.
  ///
  /// In en, this message translates to:
  /// **'Close failed: {error}'**
  String connectionsCloseFailed(String error);

  /// Snackbar when closing all connections fails.
  ///
  /// In en, this message translates to:
  /// **'Close all failed: {error}'**
  String connectionsCloseAllFailed(String error);

  /// Tooltip of the connections page refresh action.
  ///
  /// In en, this message translates to:
  /// **'Refresh now'**
  String get connectionsRefreshTooltip;

  /// Tooltip of the close-all-connections action.
  ///
  /// In en, this message translates to:
  /// **'Close all connections'**
  String get connectionsCloseAllTooltip;

  /// Empty-state headline when no connections are open.
  ///
  /// In en, this message translates to:
  /// **'No active connections.'**
  String get connectionsEmpty;

  /// Count of active connections above the list.
  ///
  /// In en, this message translates to:
  /// **'{count} active'**
  String connectionsActiveCount(int count);

  /// Session upload/download totals above the list.
  ///
  /// In en, this message translates to:
  /// **'up {up} / down {down}'**
  String connectionsTotals(String up, String down);

  /// Connection tile host fallback when nothing is known.
  ///
  /// In en, this message translates to:
  /// **'unknown host'**
  String get connectionsUnknownHost;

  /// Tooltip of the per-connection close button.
  ///
  /// In en, this message translates to:
  /// **'Close connection'**
  String get connectionsCloseTooltip;

  /// Connection tile line showing the proxy chains.
  ///
  /// In en, this message translates to:
  /// **'chains: {chains}'**
  String connectionsChains(String chains);

  /// Connection tile line showing the matched rule.
  ///
  /// In en, this message translates to:
  /// **'rule: {rule}'**
  String connectionsRule(String rule);

  /// Connections page empty-state headline while disconnected.
  ///
  /// In en, this message translates to:
  /// **'Connect to inspect active connections.'**
  String get connectionsConnectToInspect;

  /// Connections page empty-state hint while disconnected.
  ///
  /// In en, this message translates to:
  /// **'The connection table is served by the running sing-box.'**
  String get connectionsSingboxHint;

  /// Tooltip while the logs page is in text selection mode.
  ///
  /// In en, this message translates to:
  /// **'Exit text selection mode'**
  String get logsExitSelectMode;

  /// Tooltip to enter the logs page text selection mode.
  ///
  /// In en, this message translates to:
  /// **'Select all text'**
  String get logsSelectAll;

  /// Tooltip of the logs page copy-all action.
  ///
  /// In en, this message translates to:
  /// **'Copy all logs'**
  String get logsCopyAllTooltip;

  /// Snackbar shown after logs are copied to the clipboard.
  ///
  /// In en, this message translates to:
  /// **'Logs copied'**
  String get logsCopied;

  /// Tooltip while log auto-scroll is enabled.
  ///
  /// In en, this message translates to:
  /// **'Auto-scroll: on'**
  String get logsAutoScrollOn;

  /// Tooltip while log auto-scroll is disabled.
  ///
  /// In en, this message translates to:
  /// **'Auto-scroll: off'**
  String get logsAutoScrollOff;

  /// Tooltip of the logs page clear action.
  ///
  /// In en, this message translates to:
  /// **'Clear logs'**
  String get logsClearTooltip;

  /// Log filter chip label: every level.
  ///
  /// In en, this message translates to:
  /// **'all'**
  String get logsFilterAll;

  /// Log filter chip label: process output entries.
  ///
  /// In en, this message translates to:
  /// **'process'**
  String get logsFilterProcess;

  /// Log filter chip label: debug entries.
  ///
  /// In en, this message translates to:
  /// **'debug'**
  String get logsFilterDebug;

  /// Log filter chip label: info entries.
  ///
  /// In en, this message translates to:
  /// **'info'**
  String get logsFilterInfo;

  /// Log filter chip label: warning entries.
  ///
  /// In en, this message translates to:
  /// **'warning'**
  String get logsFilterWarning;

  /// Log filter chip label: error entries.
  ///
  /// In en, this message translates to:
  /// **'error'**
  String get logsFilterError;

  /// Status line while the API log stream is attached.
  ///
  /// In en, this message translates to:
  /// **'Streaming API logs'**
  String get logsStreaming;

  /// Status line while the API log stream is not attached.
  ///
  /// In en, this message translates to:
  /// **'Not streaming - connect to attach the API log stream'**
  String get logsNotStreaming;

  /// Count of filtered log entries in the status line.
  ///
  /// In en, this message translates to:
  /// **'{count} entries'**
  String logsEntriesCount(int count);

  /// Empty-state headline for the filtered log list.
  ///
  /// In en, this message translates to:
  /// **'No log entries for this filter yet.'**
  String get logsEmpty;

  /// Snackbar shown after the settings form is saved.
  ///
  /// In en, this message translates to:
  /// **'Settings saved - applies on next connect'**
  String get settingsSavedSnackbar;

  /// Settings tab label: general options.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get settingsTabGeneral;

  /// Settings tab label: per-app split tunneling.
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get settingsTabApps;

  /// Settings tab label: user routing rules.
  ///
  /// In en, this message translates to:
  /// **'Routes'**
  String get settingsTabRoutes;

  /// Settings section header for local inbound listeners.
  ///
  /// In en, this message translates to:
  /// **'Local proxy inbound'**
  String get settingsSectionInbound;

  /// Settings section description for local inbound listeners.
  ///
  /// In en, this message translates to:
  /// **'Local proxies your apps connect to - each type can run simultaneously on its own port'**
  String get settingsInboundSubtitle;

  /// Inbound listen address field label.
  ///
  /// In en, this message translates to:
  /// **'Listen address'**
  String get settingsListenAddress;

  /// Validation error for an empty listen address.
  ///
  /// In en, this message translates to:
  /// **'Enter a listen address (e.g. 127.0.0.1)'**
  String get settingsListenAddressError;

  /// Inbound port field label.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get settingsPort;

  /// Validation error for an out-of-range port.
  ///
  /// In en, this message translates to:
  /// **'Port must be between 1 and 65535'**
  String get settingsPortRangeError;

  /// Inbound username field label.
  ///
  /// In en, this message translates to:
  /// **'Username (optional)'**
  String get settingsUsernameLabel;

  /// Helper text under the inbound username field.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to disable inbound auth'**
  String get settingsUsernameHelper;

  /// Inbound password field label.
  ///
  /// In en, this message translates to:
  /// **'Password (optional)'**
  String get settingsPasswordLabel;

  /// Settings section header for the TUN/proxy connection mode selector.
  ///
  /// In en, this message translates to:
  /// **'Connection mode'**
  String get settingsConnectionMode;

  /// Settings section description for the connection mode selector.
  ///
  /// In en, this message translates to:
  /// **'How other apps reach the proxy - applies on the next connect'**
  String get settingsConnectionModeSubtitle;

  /// Connection mode option label: route everything through a virtual interface.
  ///
  /// In en, this message translates to:
  /// **'TUN'**
  String get settingsConnectionModeTun;

  /// Connection mode option label: only local proxy inbounds run.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get settingsConnectionModeProxy;

  /// Description of the TUN connection mode.
  ///
  /// In en, this message translates to:
  /// **'All traffic through a virtual interface (VPN)'**
  String get settingsConnectionModeTunHint;

  /// Description of the proxy connection mode.
  ///
  /// In en, this message translates to:
  /// **'Apps use the local proxy ports themselves'**
  String get settingsConnectionModeProxyHint;

  /// Settings section header for the TUN tunnel stack.
  ///
  /// In en, this message translates to:
  /// **'Tunnel'**
  String get settingsSectionTunnel;

  /// Settings section description for the TUN tunnel stack.
  ///
  /// In en, this message translates to:
  /// **'TCP/IP stack of the tun interface the tunnel opens - applies on the next connect'**
  String get settingsTunnelSubtitle;

  /// Hint shown under the TUN settings on Linux about the required privileges.
  ///
  /// In en, this message translates to:
  /// **'On Linux, TUN needs root: Ghost asks for your sudo password when connecting (or grant the binary CAP_NET_ADMIN once with setcap)'**
  String get settingsLinuxTunHint;

  /// Hint shown under the TUN settings on Windows about the required elevation.
  ///
  /// In en, this message translates to:
  /// **'On Windows, TUN needs Ghost to run as administrator. Proxy mode works without administrator rights'**
  String get settingsWindowsTunHint;

  /// TUN stack dropdown label.
  ///
  /// In en, this message translates to:
  /// **'TUN stack'**
  String get settingsTunStackLabel;

  /// Helper text under the TUN stack dropdown.
  ///
  /// In en, this message translates to:
  /// **'sing-box tun.stack (TUN mode only)'**
  String get settingsTunStackHelper;

  /// TUN stack dropdown subtitle for the system option.
  ///
  /// In en, this message translates to:
  /// **'system: kernel stack (needs root)'**
  String get settingsTunStackSystemHint;

  /// TUN stack dropdown subtitle for the mixed option.
  ///
  /// In en, this message translates to:
  /// **'mixed: gvisor TCP + system UDP'**
  String get settingsTunStackMixedHint;

  /// TUN stack dropdown subtitle for the gvisor option.
  ///
  /// In en, this message translates to:
  /// **'gvisor: userspace TCP+UDP (recommended)'**
  String get settingsTunStackGvisorHint;

  /// Switch title: sniff protocol and hostname of inbound connections.
  ///
  /// In en, this message translates to:
  /// **'Sniffer'**
  String get settingsSniffer;

  /// Switch subtitle for the sniffer option.
  ///
  /// In en, this message translates to:
  /// **'Sniff protocol and hostname of inbound connections (tun and local proxies)'**
  String get settingsSnifferSubtitle;

  /// Settings section header for DNS servers and strategy.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get settingsSectionDns;

  /// Settings section description for DNS servers.
  ///
  /// In en, this message translates to:
  /// **'Servers for the sing-box dns section - applied when the connected profile has none of its own'**
  String get settingsDnsSubtitle;

  /// DNS server row type dropdown label.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get settingsDnsTypeLabel;

  /// DNS server row address field label.
  ///
  /// In en, this message translates to:
  /// **'Address'**
  String get settingsDnsAddressLabel;

  /// Address field hint for the local DNS type.
  ///
  /// In en, this message translates to:
  /// **'(OS resolver)'**
  String get settingsDnsLocalHint;

  /// Address field hint sample for udp/tcp DNS types.
  ///
  /// In en, this message translates to:
  /// **'8.8.8.8'**
  String get settingsDnsAddressHintIp;

  /// Address field hint sample for tls/quic DNS types.
  ///
  /// In en, this message translates to:
  /// **'dns.google'**
  String get settingsDnsAddressHintDoh;

  /// Helper text for the local DNS type row.
  ///
  /// In en, this message translates to:
  /// **'Uses the OS resolver'**
  String get settingsDnsLocalHelper;

  /// Validation error for an empty remote DNS address.
  ///
  /// In en, this message translates to:
  /// **'Enter the DNS server address'**
  String get settingsDnsAddressError;

  /// Tooltip of the DNS server row delete button.
  ///
  /// In en, this message translates to:
  /// **'Remove server'**
  String get settingsRemoveServerTooltip;

  /// Helper text: DNS transport default port 53.
  ///
  /// In en, this message translates to:
  /// **'Default port 53'**
  String get settingsDnsPortDefault53;

  /// Helper text: DNS transport default port 853.
  ///
  /// In en, this message translates to:
  /// **'Default port 853'**
  String get settingsDnsPortDefault853;

  /// Button appending a new DNS server row.
  ///
  /// In en, this message translates to:
  /// **'Add server'**
  String get settingsAddServer;

  /// DNS strategy dropdown label.
  ///
  /// In en, this message translates to:
  /// **'DNS strategy'**
  String get settingsDnsStrategyLabel;

  /// Helper text under the DNS strategy dropdown.
  ///
  /// In en, this message translates to:
  /// **'Preferred IP version for DNS answers (dns.strategy)'**
  String get settingsDnsStrategyHelper;

  /// Switch title: hijack DNS so the configured servers answer.
  ///
  /// In en, this message translates to:
  /// **'Intercept DNS requests'**
  String get settingsDnsHijack;

  /// Switch subtitle for the DNS hijack option.
  ///
  /// In en, this message translates to:
  /// **'Answer DNS queries sent to any server with the DNS servers configured above'**
  String get settingsDnsHijackSubtitle;

  /// Settings section header for the Clash API parameters.
  ///
  /// In en, this message translates to:
  /// **'Connection'**
  String get settingsSectionConnection;

  /// Clash API URL field label.
  ///
  /// In en, this message translates to:
  /// **'Clash API URL'**
  String get settingsClashApiUrlLabel;

  /// Clash API secret field label.
  ///
  /// In en, this message translates to:
  /// **'Clash API secret'**
  String get settingsClashApiSecretLabel;

  /// Helper text under the Clash API secret field.
  ///
  /// In en, this message translates to:
  /// **'Leave empty when the API has no secret'**
  String get settingsClashSecretHelper;

  /// Log level dropdown label.
  ///
  /// In en, this message translates to:
  /// **'Log level'**
  String get settingsLogLevelLabel;

  /// Switch title: point the OS proxy at the mixed port.
  ///
  /// In en, this message translates to:
  /// **'Enable system proxy'**
  String get settingsSystemProxy;

  /// Switch subtitle for the system proxy option.
  ///
  /// In en, this message translates to:
  /// **'Point the OS proxy at the mixed port while connected'**
  String get settingsSystemProxySubtitle;

  /// Button persisting the settings form.
  ///
  /// In en, this message translates to:
  /// **'Save settings'**
  String get settingsSaveButton;

  /// Settings section header for the theme mode.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsSectionAppearance;

  /// Theme mode option: follow the OS setting.
  ///
  /// In en, this message translates to:
  /// **'Follow system'**
  String get settingsThemeSystem;

  /// Theme mode option: light theme.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// Theme mode option: dark theme.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

  /// Settings section header for the accent color picker.
  ///
  /// In en, this message translates to:
  /// **'Accent color'**
  String get settingsSectionAccent;

  /// Settings section description for the accent color picker.
  ///
  /// In en, this message translates to:
  /// **'Tints buttons, highlights and switches.'**
  String get settingsAccentSubtitle;

  /// Accent color option: the platform accent (Android 12+).
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsAccentSystem;

  /// Accent color option: the brand violet.
  ///
  /// In en, this message translates to:
  /// **'Violet'**
  String get settingsAccentViolet;

  /// Accent color option: blue.
  ///
  /// In en, this message translates to:
  /// **'Blue'**
  String get settingsAccentBlue;

  /// Accent color option: teal.
  ///
  /// In en, this message translates to:
  /// **'Teal'**
  String get settingsAccentTeal;

  /// Accent color option: green.
  ///
  /// In en, this message translates to:
  /// **'Green'**
  String get settingsAccentGreen;

  /// Accent color option: amber.
  ///
  /// In en, this message translates to:
  /// **'Amber'**
  String get settingsAccentAmber;

  /// Accent color option: orange.
  ///
  /// In en, this message translates to:
  /// **'Orange'**
  String get settingsAccentOrange;

  /// Accent color option: red.
  ///
  /// In en, this message translates to:
  /// **'Red'**
  String get settingsAccentRed;

  /// Accent color option: pink.
  ///
  /// In en, this message translates to:
  /// **'Pink'**
  String get settingsAccentPink;

  /// Info line when the system accent is unavailable on this platform.
  ///
  /// In en, this message translates to:
  /// **'System accent is available on Android 12+; the default violet is used otherwise.'**
  String get settingsAccentSystemUnavailable;

  /// Switch title: true-black surfaces in the dark theme.
  ///
  /// In en, this message translates to:
  /// **'Pure black (AMOLED)'**
  String get settingsAmoled;

  /// Switch subtitle for the AMOLED option.
  ///
  /// In en, this message translates to:
  /// **'Uses true black surfaces in the dark theme to save power on OLED screens.'**
  String get settingsAmoledSubtitle;

  /// Settings section header for the about card.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsSectionAbout;

  /// About card app display name.
  ///
  /// In en, this message translates to:
  /// **'ghost client'**
  String get settingsGhostClient;

  /// About card app subtitle.
  ///
  /// In en, this message translates to:
  /// **'Material 3 client for sing-box'**
  String get settingsGhostClientSubtitle;

  /// About list tile opening the platform about dialog.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsAboutThisApp;

  /// Legalese line inside the platform about dialog.
  ///
  /// In en, this message translates to:
  /// **'GUI client for sing-box.'**
  String get settingsAboutLegalese;

  /// Settings menu row running a manual Ghost release check.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get settingsCheckUpdates;

  /// General settings switch title gating the startup update check.
  ///
  /// In en, this message translates to:
  /// **'Automatic update checks'**
  String get settingsAutomaticUpdates;

  /// General settings switch subtitle describing the startup release check.
  ///
  /// In en, this message translates to:
  /// **'Check Ghost releases on startup'**
  String get settingsAutomaticUpdatesSubtitle;

  /// Title of the dialog announcing a newer stable Ghost release.
  ///
  /// In en, this message translates to:
  /// **'Update available'**
  String get updateAvailableTitle;

  /// Update dialog body naming the latest release and the installed version.
  ///
  /// In en, this message translates to:
  /// **'Ghost {latest} is available. Installed version: {current}.'**
  String updateAvailableBody(String latest, String current);

  /// Update dialog action opening the release web page.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get updateDownload;

  /// Snackbar after a manual check finds no newer release.
  ///
  /// In en, this message translates to:
  /// **'You have the latest version'**
  String get updateCheckLatest;

  /// Snackbar after a manual update check failed.
  ///
  /// In en, this message translates to:
  /// **'Could not check for updates'**
  String get updateCheckFailed;

  /// Backend list tile title in the about card.
  ///
  /// In en, this message translates to:
  /// **'Backend'**
  String get settingsBackendTitle;

  /// Backend list tile subtitle in the about card.
  ///
  /// In en, this message translates to:
  /// **'sing-box subprocess + Clash REST/WS client (lib/backend)'**
  String get settingsBackendSubtitle;

  /// Footnote under the settings list about deferred effects.
  ///
  /// In en, this message translates to:
  /// **'Some changes take effect on the next connection.'**
  String get settingsClashApiNote;

  /// Routes tab hint about rule priority and reconnection.
  ///
  /// In en, this message translates to:
  /// **'Rules are inserted above the profile\'s own rules; reconnect to apply.'**
  String get settingsRoutesDescription;

  /// Routes tab add-rule button and editor dialog title.
  ///
  /// In en, this message translates to:
  /// **'Add rule'**
  String get settingsRoutesAddRule;

  /// Tooltip of the rule enabled switch.
  ///
  /// In en, this message translates to:
  /// **'Enabled'**
  String get settingsRoutesEnabledTooltip;

  /// Tooltip of the rule edit button and editor dialog title.
  ///
  /// In en, this message translates to:
  /// **'Edit rule'**
  String get settingsRoutesEditRule;

  /// Tooltip of the rule delete button.
  ///
  /// In en, this message translates to:
  /// **'Delete rule'**
  String get settingsRoutesDeleteRule;

  /// Tooltip of the rule move-up button.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get settingsRoutesMoveUp;

  /// Tooltip of the rule move-down button.
  ///
  /// In en, this message translates to:
  /// **'Move down'**
  String get settingsRoutesMoveDown;

  /// Rule title/summary fallback when no matcher is set.
  ///
  /// In en, this message translates to:
  /// **'match all'**
  String get settingsRoutesMatchAll;

  /// Rule summary segment for domain matchers.
  ///
  /// In en, this message translates to:
  /// **'domains: {domains}'**
  String settingsRoutesSummaryDomains(String domains);

  /// Rule summary segment for IP CIDR matchers.
  ///
  /// In en, this message translates to:
  /// **'ip: {ip}'**
  String settingsRoutesSummaryIp(String ip);

  /// Rule summary segment for port matchers.
  ///
  /// In en, this message translates to:
  /// **'ports: {ports}'**
  String settingsRoutesSummaryPorts(String ports);

  /// Rule summary segment for the network matcher.
  ///
  /// In en, this message translates to:
  /// **'net: {net}'**
  String settingsRoutesSummaryNet(String net);

  /// Rule summary segment for the protocol matcher.
  ///
  /// In en, this message translates to:
  /// **'proto: {proto}'**
  String settingsRoutesSummaryProto(String proto);

  /// Rule summary segment for package (app) matchers.
  ///
  /// In en, this message translates to:
  /// **'apps: {apps}'**
  String settingsRoutesSummaryApps(String apps);

  /// Rule name field label in the editor dialog.
  ///
  /// In en, this message translates to:
  /// **'Name (optional)'**
  String get settingsRoutesNameLabel;

  /// Rule action segment: route through the proxy.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get settingsRoutesActionProxy;

  /// Rule action segment: connect directly.
  ///
  /// In en, this message translates to:
  /// **'Bypass'**
  String get settingsRoutesActionDirect;

  /// Rule action segment: block the connection.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get settingsRoutesActionBlock;

  /// Rule domain matcher field label.
  ///
  /// In en, this message translates to:
  /// **'Domains'**
  String get settingsRoutesDomainsLabel;

  /// Rule domain matcher field hint.
  ///
  /// In en, this message translates to:
  /// **'example.com, full:exact.com, keyword:ads'**
  String get settingsRoutesDomainsHint;

  /// Domain matcher helper text explaining the prefixes.
  ///
  /// In en, this message translates to:
  /// **'Plain = suffix match, full: = exact match, keyword: = substring'**
  String get settingsRoutesDomainsHelper;

  /// Rule IP CIDR matcher field label.
  ///
  /// In en, this message translates to:
  /// **'IP CIDRs'**
  String get settingsRoutesIpCidrsLabel;

  /// Rule IP CIDR matcher field hint.
  ///
  /// In en, this message translates to:
  /// **'203.0.113.0/24, 2001:db8::/32'**
  String get settingsRoutesIpCidrsHint;

  /// Rule port matcher field label.
  ///
  /// In en, this message translates to:
  /// **'Ports'**
  String get settingsRoutesPortsLabel;

  /// Rule port matcher field hint.
  ///
  /// In en, this message translates to:
  /// **'80,443,8000-9000'**
  String get settingsRoutesPortsHint;

  /// Rule network dropdown label.
  ///
  /// In en, this message translates to:
  /// **'Network'**
  String get settingsRoutesNetworkLabel;

  /// Rule protocol dropdown label.
  ///
  /// In en, this message translates to:
  /// **'Protocol'**
  String get settingsRoutesProtocolLabel;

  /// Network/protocol dropdown option: no restriction.
  ///
  /// In en, this message translates to:
  /// **'Any'**
  String get settingsRoutesAny;

  /// Rule network dropdown option: TCP.
  ///
  /// In en, this message translates to:
  /// **'TCP'**
  String get settingsRoutesTcp;

  /// Rule network dropdown option: UDP.
  ///
  /// In en, this message translates to:
  /// **'UDP'**
  String get settingsRoutesUdp;

  /// Rule protocol dropdown option: HTTP.
  ///
  /// In en, this message translates to:
  /// **'HTTP'**
  String get settingsRoutesHttp;

  /// Rule protocol dropdown option: TLS.
  ///
  /// In en, this message translates to:
  /// **'TLS'**
  String get settingsRoutesTls;

  /// Rule protocol dropdown option: QUIC.
  ///
  /// In en, this message translates to:
  /// **'QUIC'**
  String get settingsRoutesQuic;

  /// Rule protocol dropdown option: DNS.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get settingsRoutesDns;

  /// Rule package (app) matcher field label.
  ///
  /// In en, this message translates to:
  /// **'App package names'**
  String get settingsRoutesPackagesLabel;

  /// Rule package matcher field hint.
  ///
  /// In en, this message translates to:
  /// **'com.example.app, com.other.app'**
  String get settingsRoutesPackagesHint;

  /// Package matcher helper text.
  ///
  /// In en, this message translates to:
  /// **'Android only - matches the app a connection comes from'**
  String get settingsRoutesPackagesHelper;

  /// Rule proxy profile dropdown label (which saved profile the rule routes through).
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get settingsRoutesProfileLabel;

  /// Rule proxy profile dropdown option: the active profile.
  ///
  /// In en, this message translates to:
  /// **'Active profile'**
  String get settingsRoutesProfileActive;

  /// Rule editor dropdown label of the per-rule WARP policy (applies only while the global WARP setting is enabled and configured).
  ///
  /// In en, this message translates to:
  /// **'When WARP is enabled'**
  String get settingsRoutesWarpLabel;

  /// Per-rule WARP option: wrap like any other target (the historical behavior).
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get settingsRoutesWarpDefault;

  /// Per-rule WARP option: exempt this rule from the WARP exit (it keeps its original outbound).
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsRoutesWarpOff;

  /// Per-rule WARP option: wrap this rule through the WARP exit.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get settingsRoutesWarpOn;

  /// Snackbar shown after the routing rules file was saved.
  ///
  /// In en, this message translates to:
  /// **'Rules exported'**
  String get settingsRoutesExported;

  /// Snackbar shown after importing the routing rules file, with the number of rules actually added.
  ///
  /// In en, this message translates to:
  /// **'Imported {count}'**
  String settingsRoutesImported(int count);

  /// Snackbar shown when picking, reading or parsing the routing rules file failed.
  ///
  /// In en, this message translates to:
  /// **'Import failed: {error}'**
  String settingsRoutesImportFailed(String error);

  /// Snackbar shown when the routing rules export failed.
  ///
  /// In en, this message translates to:
  /// **'Export failed: {error}'**
  String settingsRoutesExportFailed(String error);

  /// Split-tunneling mode description for proxy mode.
  ///
  /// In en, this message translates to:
  /// **'Selected apps use the proxy.'**
  String get settingsAppsModeProxyDesc;

  /// Split-tunneling mode description for bypass mode.
  ///
  /// In en, this message translates to:
  /// **'Selected apps connect directly.'**
  String get settingsAppsModeBypassDesc;

  /// Split-tunneling mode description for off mode.
  ///
  /// In en, this message translates to:
  /// **'All apps use the proxy.'**
  String get settingsAppsModeOffDesc;

  /// Empty-package-list clause for proxy mode.
  ///
  /// In en, this message translates to:
  /// **'in proxy mode every app except ghost itself would use the tunnel'**
  String get settingsAppsEmptyProxyClause;

  /// Empty-package-list clause for bypass mode.
  ///
  /// In en, this message translates to:
  /// **'in bypass mode every app except ghost itself connects through the tunnel'**
  String get settingsAppsEmptyBypassClause;

  /// Empty-package-list clause for off mode.
  ///
  /// In en, this message translates to:
  /// **'nothing is filtered and every app except ghost itself uses the tunnel'**
  String get settingsAppsEmptyOffClause;

  /// Info line shown on non-Android platforms.
  ///
  /// In en, this message translates to:
  /// **'Split tunneling applies to the Android VPN build - the desktop build ignores it (settings remain editable).'**
  String get settingsAppsDesktopNote;

  /// Apps tab section header.
  ///
  /// In en, this message translates to:
  /// **'Split tunneling'**
  String get settingsAppsSectionTitle;

  /// Apps tab section description.
  ///
  /// In en, this message translates to:
  /// **'Filter the Android VPN tunnel by app - applies on the next connect'**
  String get settingsAppsSubtitle;

  /// Split-tunneling segment: filtering off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsAppsModeOffLabel;

  /// Split-tunneling segment: proxy the selected apps.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get settingsAppsModeProxyLabel;

  /// Split-tunneling segment: bypass the selected apps.
  ///
  /// In en, this message translates to:
  /// **'Bypass'**
  String get settingsAppsModeBypassLabel;

  /// Empty state when the selected package list is empty.
  ///
  /// In en, this message translates to:
  /// **'No apps selected.'**
  String get settingsAppsEmptyList;

  /// Button opening the installed-apps picker and its title.
  ///
  /// In en, this message translates to:
  /// **'Add apps'**
  String get settingsAppsAddButton;

  /// Button copying the package list to the clipboard.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get settingsAppsExportButton;

  /// Button importing packages from the clipboard.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get settingsAppsImportButton;

  /// Tooltip of the package row delete button.
  ///
  /// In en, this message translates to:
  /// **'Remove app'**
  String get settingsAppsRemoveTooltip;

  /// Snackbar shown after exporting the package list.
  ///
  /// In en, this message translates to:
  /// **'{count} package IDs copied'**
  String settingsAppsCopiedSnackbar(int count);

  /// Snackbar when the clipboard has nothing to import.
  ///
  /// In en, this message translates to:
  /// **'Clipboard has no package list'**
  String get settingsAppsClipboardEmpty;

  /// Snackbar reporting the clipboard import results.
  ///
  /// In en, this message translates to:
  /// **'Imported {added} ({ignored} ignored)'**
  String settingsAppsImportedSnackbar(int added, int ignored);

  /// Search field label inside the app picker.
  ///
  /// In en, this message translates to:
  /// **'Search installed apps'**
  String get settingsAppsSearchLabel;

  /// Picker error when the installed-app list fails to load.
  ///
  /// In en, this message translates to:
  /// **'Failed to load installed apps: {error}'**
  String settingsAppsLoadFailed(String error);

  /// Picker button opening the manual package-id dialog.
  ///
  /// In en, this message translates to:
  /// **'Enter package ID manually'**
  String get settingsAppsManualButton;

  /// Picker subtitle for ids that are not installed.
  ///
  /// In en, this message translates to:
  /// **'(not installed)'**
  String get settingsAppsNotInstalled;

  /// Picker confirm button.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get settingsAppsDoneButton;

  /// Picker empty state when no installed apps exist.
  ///
  /// In en, this message translates to:
  /// **'No installed apps found - enter a package ID manually below'**
  String get settingsAppsNoAppsFound;

  /// Picker empty state when the search filters everything out.
  ///
  /// In en, this message translates to:
  /// **'No apps match \"{query}\"'**
  String settingsAppsNoMatch(String query);

  /// Manual package-entry dialog title.
  ///
  /// In en, this message translates to:
  /// **'Add package ID'**
  String get settingsAppsAddPackageTitle;

  /// Manual package-entry field label.
  ///
  /// In en, this message translates to:
  /// **'Package ID'**
  String get settingsAppsPackageIdLabel;

  /// Manual package-entry field hint.
  ///
  /// In en, this message translates to:
  /// **'com.example.app'**
  String get settingsAppsPackageIdHint;

  /// Validation error for an invalid package id.
  ///
  /// In en, this message translates to:
  /// **'Enter a package id like com.example.app'**
  String get settingsAppsPackageIdError;

  /// Routes tab WARP card section header.
  ///
  /// In en, this message translates to:
  /// **'WARP'**
  String get settingsWarpTitle;

  /// WARP card descriptive text about the re-routed chain.
  ///
  /// In en, this message translates to:
  /// **'Protect your outbound traffic with Cloudflare WARP.'**
  String get settingsWarpDescription;

  /// WARP card switch title: apply the WARP exit at connect time.
  ///
  /// In en, this message translates to:
  /// **'Enable WARP'**
  String get settingsWarpEnable;

  /// WARP switch helper shown while no config was generated yet.
  ///
  /// In en, this message translates to:
  /// **'Generate a WARP config first.'**
  String get settingsWarpGenerateFirst;

  /// WARP transport dropdown label (WireGuard or MASQUE).
  ///
  /// In en, this message translates to:
  /// **'WARP mode'**
  String get settingsWarpMode;

  /// MASQUE HTTP transport dropdown label (HTTP/3 or HTTP/2).
  ///
  /// In en, this message translates to:
  /// **'MASQUE transport'**
  String get settingsWarpTransport;

  /// WARP card note about UDP- vs TCP-capable upstreams.
  ///
  /// In en, this message translates to:
  /// **'WireGuard and HTTP/3 need an upstream that forwards UDP; HTTP/2 works over TCP-only proxies.'**
  String get settingsWarpUpstreamNote;

  /// WARP endpoint address field label.
  ///
  /// In en, this message translates to:
  /// **'IP address'**
  String get settingsWarpEndpoint;

  /// Helper text under the WARP endpoint field.
  ///
  /// In en, this message translates to:
  /// **'IPv4 or IPv6; empty uses the Cloudflare default endpoint'**
  String get settingsWarpEndpointHelper;

  /// Validation error for a non-IP WARP endpoint.
  ///
  /// In en, this message translates to:
  /// **'Enter a numeric IPv4 or IPv6 address, or leave the field empty.'**
  String get settingsWarpEndpointError;

  /// WARP endpoint port field label.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get settingsWarpPort;

  /// Helper text under the WARP endpoint port field.
  ///
  /// In en, this message translates to:
  /// **'1-65535; empty uses the automatic port'**
  String get settingsWarpPortHelper;

  /// Validation error for an out-of-range WARP endpoint port.
  ///
  /// In en, this message translates to:
  /// **'Port must be between 1 and 65535'**
  String get settingsWarpPortError;

  /// MASQUE TLS server_name field label.
  ///
  /// In en, this message translates to:
  /// **'MASQUE SNI (optional)'**
  String get settingsWarpSni;

  /// Button marking the WARP exit configured (first time).
  ///
  /// In en, this message translates to:
  /// **'Generate'**
  String get settingsWarpGenerate;

  /// Button bumping the WARP generation once configured.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get settingsWarpRegenerate;

  /// Snackbar shown after generating the WARP config.
  ///
  /// In en, this message translates to:
  /// **'WARP config is ready. Cloudflare credentials are generated and cached on the next connection through the proxy.'**
  String get settingsWarpGenerated;

  /// WARP card footnote about deferred effects.
  ///
  /// In en, this message translates to:
  /// **'Applies on the next reconnect.'**
  String get settingsWarpApplyNote;

  /// Settings menu entry and device identity page app bar title.
  ///
  /// In en, this message translates to:
  /// **'Device identity'**
  String get settingsDeviceIdentity;

  /// Device identity page section header for the HWID.
  ///
  /// In en, this message translates to:
  /// **'Hardware ID'**
  String get settingsDeviceHwidSection;

  /// Hardware ID tile title.
  ///
  /// In en, this message translates to:
  /// **'HWID'**
  String get settingsDeviceHwid;

  /// HWID tile subtitle explaining when it is transmitted.
  ///
  /// In en, this message translates to:
  /// **'Generated on this device. Only sent when a subscription enables it.'**
  String get settingsDeviceHwidSubtitle;

  /// Tooltip of the HWID copy action.
  ///
  /// In en, this message translates to:
  /// **'Copy HWID'**
  String get settingsDeviceHwidCopy;

  /// Snackbar shown after copying the HWID.
  ///
  /// In en, this message translates to:
  /// **'HWID copied'**
  String get settingsDeviceHwidCopied;

  /// Label of the HWID reset action and its confirm button.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get settingsDeviceHwidReset;

  /// Title of the HWID reset confirmation dialog.
  ///
  /// In en, this message translates to:
  /// **'Reset HWID?'**
  String get settingsDeviceHwidResetTitle;

  /// Body of the HWID reset confirmation dialog.
  ///
  /// In en, this message translates to:
  /// **'The subscription server will see this device as a new one. Subscriptions that bind to the old HWID may stop working.'**
  String get settingsDeviceHwidResetBody;

  /// Snackbar shown after the HWID was reset.
  ///
  /// In en, this message translates to:
  /// **'HWID reset'**
  String get settingsDeviceHwidResetDone;

  /// Device identity page section header for the model/OS overrides.
  ///
  /// In en, this message translates to:
  /// **'Device values'**
  String get settingsDeviceSection;

  /// Device model override field label.
  ///
  /// In en, this message translates to:
  /// **'Device model'**
  String get settingsDeviceModel;

  /// Device OS override field label.
  ///
  /// In en, this message translates to:
  /// **'Device OS'**
  String get settingsDeviceOs;

  /// OS version override field label.
  ///
  /// In en, this message translates to:
  /// **'OS version'**
  String get settingsDeviceOsVersion;

  /// Helper text under every device value override field.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to report the real value.'**
  String get settingsDeviceOverrideHint;

  /// Device identity page section header for the User-Agent override.
  ///
  /// In en, this message translates to:
  /// **'User-Agent'**
  String get settingsDeviceUserAgentSection;

  /// User-Agent override field label.
  ///
  /// In en, this message translates to:
  /// **'Subscription User-Agent'**
  String get settingsDeviceUserAgent;

  /// Helper text under the User-Agent override field.
  ///
  /// In en, this message translates to:
  /// **'Empty uses Ghost/<app version>.'**
  String get settingsDeviceUserAgentHelper;

  /// Header above the User-Agent template chips.
  ///
  /// In en, this message translates to:
  /// **'Templates'**
  String get settingsDeviceUserAgentTemplates;

  /// Line under the User-Agent field showing the value actually sent.
  ///
  /// In en, this message translates to:
  /// **'Sends: {value}'**
  String settingsDeviceUserAgentResolved(String value);

  /// Menu item opening the subscription's web portal page.
  ///
  /// In en, this message translates to:
  /// **'Web portal'**
  String get profilesMenuPortal;

  /// Menu item opening the subscription's support page.
  ///
  /// In en, this message translates to:
  /// **'Support'**
  String get profilesMenuSupport;

  /// Snackbar when the system rejects a portal/support URL.
  ///
  /// In en, this message translates to:
  /// **'Could not open the link'**
  String get profilesOpenUrlFailed;

  /// Profile tile traffic line without a known total.
  ///
  /// In en, this message translates to:
  /// **'{used} used'**
  String profilesTrafficUsed(String used);

  /// Profile tile traffic line with a positive total quota.
  ///
  /// In en, this message translates to:
  /// **'{used} of {total}'**
  String profilesTrafficOfTotal(String used, String total);

  /// Profile tile line with the days remaining until quota expiry.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day left} other{{count} days left}}'**
  String profilesDaysLeft(int count);

  /// Profile tile line when the quota expires today.
  ///
  /// In en, this message translates to:
  /// **'Expires today'**
  String get profilesExpiresToday;

  /// Profile tile line when the quota expiry has passed.
  ///
  /// In en, this message translates to:
  /// **'Expired'**
  String get profilesExpired;

  /// Switch title: attach the device HWID header on subscription updates.
  ///
  /// In en, this message translates to:
  /// **'Send HWID on update'**
  String get profileSendHwid;

  /// Switch subtitle for the send-HWID toggle.
  ///
  /// In en, this message translates to:
  /// **'Adds this device\'s HWID header when the subscription updates. Disable it if the provider does not require it.'**
  String get profileSendHwidSubtitle;

  /// Settings page footer button opening the app's Telegram channel.
  ///
  /// In en, this message translates to:
  /// **'Telegram channel'**
  String get settingsTelegramChannel;

  /// Title of the one-time Telegram invitation dialog on first launch.
  ///
  /// In en, this message translates to:
  /// **'Stay in touch'**
  String get onboardingTelegramTitle;

  /// Body of the one-time Telegram invitation dialog on first launch.
  ///
  /// In en, this message translates to:
  /// **'Join our Telegram channel for updates, tips and help.'**
  String get onboardingTelegramBody;

  /// Confirmation button of the Telegram invitation dialog.
  ///
  /// In en, this message translates to:
  /// **'Open Telegram'**
  String get onboardingTelegramJoin;

  /// Generic dismiss button declining a dialog's offer, shared across dialogs.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get commonNotNow;

  /// Tag on the Dashboard's active-subscription card header.
  ///
  /// In en, this message translates to:
  /// **'Subscription'**
  String get dashboardSubscription;

  /// Title of the Linux sudo password dialog used by TUN mode.
  ///
  /// In en, this message translates to:
  /// **'Root access required'**
  String get linuxSudoTitle;

  /// Explanation in the Linux sudo password dialog.
  ///
  /// In en, this message translates to:
  /// **'TUN mode on Linux needs root privileges to create the tunnel interface. Enter your sudo password to connect.'**
  String get linuxSudoMessage;

  /// Label of the password field in the Linux sudo dialog.
  ///
  /// In en, this message translates to:
  /// **'sudo password'**
  String get linuxSudoPasswordLabel;

  /// Confirmation button of the Linux sudo password dialog.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get linuxSudoConfirm;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ru'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ru':
      return AppLocalizationsRu();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
