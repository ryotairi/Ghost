// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Integration tests for the crypt-link subscription flow: the
// [fetchSubscriptionInput] entry point (lib/backend/
// subscription_fetcher.dart) wired into the Profiles page
// (lib/pages/profiles_page.dart).
//
// Coverage against a REAL loopback HttpServer (the
// FakeSubscriptionServer pattern of subscription_fetcher_test.dart):
//
//  - a plain http(s) URL keeps the identity User-Agent / X-HWID headers
//    and returns body + parsed subscription metadata;
//  - `happ://add` and `v2raytun://import` wrappers resolve to the inner
//    URL and fetch with the matching client's User-Agent (Happ/4.13.0,
//    v2raytun/android) while still forwarding the identity headers;
//  - a `happ://crypt3` link is decrypted locally (the bundled crypt3 key)
//    and the decrypted URL is fetched with the Happ User-Agent;
//  - a literal (non-URL) payload wrapped in `happ://add` is returned
//    as-is (never fetched) with only the metadata its own `#key: value`
//    directives carry ([SubscriptionInfo.fromBody]);
//  - `incy://crypt*` links throw [CryptUnsupportedException], mapped by
//    [describeSubscriptionError] to the localized "not supported" text;
//  - an end-to-end ProfilesPage widget update: the stored
//    `remoteUrl` is a happ://crypt3 link over the loopback server, the
//    tile's Update action fetches it with the Happ User-Agent, the
//    fetched config + userinfo headers persist through a fresh
//    ProfileStore, and the "Updated ..." snackbar shows.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/crypt_links.dart';
import 'package:ghost_proxy/backend/crypto/happ_keys.dart';
import 'package:ghost_proxy/backend/crypto/rsa_pkcs1.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/subscription_fetcher.dart';
import 'package:ghost_proxy/backend/url_opener.dart';
import 'package:ghost_proxy/controllers/connection_controller.dart';
import 'package:ghost_proxy/controllers/logs_controller.dart';
import 'package:ghost_proxy/controllers/profiles_controller.dart';
import 'package:ghost_proxy/controllers/settings_controller.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/profiles_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'crypto/crypt_test_support.dart';

/// Loopback HTTP server that records requests and answers with scripted
/// subscription headers and body.
class FakeSubscriptionServer {
  HttpServer? _server;

  /// Base URL answered on; set by [start].
  late final String url;

  /// Every received request as (method, path, lowercased headers).
  final List<(String, String, Map<String, String>)> requests =
      <(String, String, Map<String, String>)>[];

  /// Reply status for the next request (default 200).
  int status = 200;

  /// `subscription-userinfo` served on every request (default: traffic
  /// counters totalling 100 with a fixed expiry).
  String userInfo = 'upload=10; download=20; total=100; expire=1700000000';

  /// Body served on every request (default: a minimal sing-box config).
  String body = jsonEncode(<String, Object?>{
    'outbounds': <Map<String, Object?>>[
      <String, Object?>{'type': 'direct', 'tag': 'direct'},
    ],
  });

  Future<void> start() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    _server = server;
    url = 'http://127.0.0.1:${server.port}';
    unawaited(_serve().then<void>((_) {}, onError: (Object _) {}));
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve() async {
    final HttpServer? server = _server;
    if (server == null) {
      return;
    }
    await for (final HttpRequest request in server) {
      unawaited(_handle(request));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final Map<String, String> headerSnapshot = <String, String>{};
    request.headers.forEach((String name, List<String> values) {
      headerSnapshot[name.toLowerCase()] = values.first;
    });
    requests.add((request.method, request.uri.path, headerSnapshot));
    // Read (and drop) the body so the client's connection completes
    // cleanly.
    await request.drain<void>();
    final HttpResponse httpResponse = request.response;
    httpResponse.statusCode = status;
    httpResponse.headers.set('subscription-userinfo', userInfo);
    httpResponse.headers.set('profile-web-page-url', 'https://portal.example');
    httpResponse.headers.set('support-url', 'https://support.example');
    httpResponse.headers.contentType = ContentType.json;
    httpResponse.write(body);
    await httpResponse.close();
  }
}

/// Test double recording every URL handed to the opener; always resolves
/// true so the failure snackbar is not shown.
class _RecordingUrlOpener {
  final List<String> opened = <String>[];

  UrlOpener get fn => (String url) async {
    opened.add(url);
    return true;
  };
}

const Map<String, String> _identityHeaders = <String, String>{
  'User-Agent': 'Ghost/9.9.9',
  'X-HWID': 'abc',
};

/// Real-time wait budget for the loopback socket I/O in the widget test
/// (the fake-async clock does not advance for socket events).
const Duration _realWaitBudget = Duration(seconds: 10);

RsaPrivateKey _keyOf(String variant) {
  final String? pem = happCryptKeys[variant];
  if (pem == null) {
    throw ArgumentError('no crypt variant named $variant');
  }
  return parseRsaPrivateKeyPem(pem);
}

Uint8List _utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

/// Wraps a subscription URL in the `happ://crypt3` scheme using the
/// bundled crypt3 key (what sharing "via happ" produces for a private URL).
String _crypt3Link(RsaPrivateKey key, String url, int seed) {
  return 'happ://crypt3/${base64.encode(encryptPkcs1V15(key, _utf8Bytes(url), seed))}';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late ProfileStore store;
  late ProfilesController profiles;
  late SettingsController settings;
  late LogsController logs;
  late ConnectionController connection;
  late DeviceIdentityController deviceIdentity;
  late _RecordingUrlOpener opener;

  setUp(() async {
    // TestWidgetsFlutterBinding installs HttpOverrides answering every
    // HttpClient request with a fake 400, which would starve the real
    // loopback servers below before any request reaches them (same
    // measure as connection_controller_vpn_test.dart). HttpOverrides
    // .global is setter-only (no getter to save/restore).
    HttpOverrides.global = null;

    SharedPreferences.setMockInitialValues(<String, Object>{});
    preferences = await SharedPreferences.getInstance();
    store = ProfileStore(preferences: preferences);
    profiles = ProfilesController(store: store);
    await profiles.load();
    settings = SettingsController(
      store: AppSettingsStore(preferences: preferences),
    );
    logs = LogsController();
    connection = ConnectionController(
      profiles: profiles,
      settings: settings,
      logs: logs,
    );
    deviceIdentity = DeviceIdentityController(
      store: DeviceIdentityStore(preferences: preferences),
      deviceInfoResolver: () async => null,
      appVersionResolver: () async => null,
    );
    await deviceIdentity.load();
    opener = _RecordingUrlOpener();
  });

  group('fetchSubscriptionInput', () {
    test('a plain http subscription keeps the identity User-Agent', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        '${server.url}/sub',
        identityHeaders: _identityHeaders,
      );

      expect(server.requests, hasLength(1));
      final (String method, String path, Map<String, String> gotHeaders) =
          server.requests.single;
      expect(method, 'GET');
      expect(path, '/sub');
      // The identity headers go out untouched for a plain URL.
      expect(gotHeaders['user-agent'], 'Ghost/9.9.9');
      expect(gotHeaders['x-hwid'], 'abc');

      // Body and metadata come back parsed.
      expect(jsonDecode(result.body), jsonDecode(server.body));
      expect(result.info.upload, 10);
      expect(result.info.download, 20);
      expect(result.info.total, 100);
      expect(
        result.info.expire,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
      expect(result.info.portalUrl, 'https://portal.example');
      expect(result.info.supportUrl, 'https://support.example');
      expect(result.info.isEmpty, isFalse);
    });

    test('a happ://add wrapper fetches with the Happ User-Agent', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final String input =
          'happ://add/${base64.encode(_utf8Bytes('${server.url}/sub'))}';

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        input,
        identityHeaders: _identityHeaders,
      );

      expect(server.requests, hasLength(1));
      final (String method, String path, Map<String, String> gotHeaders) =
          server.requests.single;
      expect(method, 'GET');
      expect(path, '/sub');
      // The wrapper's app UA replaces the identity one; every other
      // identity header is still forwarded.
      expect(gotHeaders['user-agent'], happUserAgent);
      expect(gotHeaders['x-hwid'], 'abc');
      // The server's body round-trips as the result body.
      expect(result.body, server.body);
      expect(result.info.total, 100);
    });

    test('a v2raytun://import wrapper fetches with the v2RayTun User-Agent', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final String input =
          'v2raytun://import/${base64.encode(_utf8Bytes('${server.url}/sub'))}';

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        input,
        identityHeaders: _identityHeaders,
      );

      expect(server.requests, hasLength(1));
      final (String method, String path, Map<String, String> gotHeaders) =
          server.requests.single;
      expect(method, 'GET');
      expect(path, '/sub');
      expect(gotHeaders['user-agent'], v2RayTunUserAgent);
      expect(gotHeaders['x-hwid'], 'abc');
      expect(jsonDecode(result.body), jsonDecode(server.body));
      expect(result.info.total, 100);
    });

    test('a happ://crypt3 link is decrypted locally then fetched with the Happ User-Agent', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      final String input = _crypt3Link(
        _keyOf('crypt3'),
        '${server.url}/sub',
        42,
      );

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        input,
        identityHeaders: _identityHeaders,
      );

      // The server received exactly one request, for the DECRYPTED url
      // (the crypt link itself never went over the wire), carrying the
      // Happ User-Agent.
      expect(server.requests, hasLength(1));
      final (String method, String path, Map<String, String> gotHeaders) =
          server.requests.single;
      expect(method, 'GET');
      expect(path, '/sub');
      expect(gotHeaders['user-agent'], happUserAgent);
      expect(gotHeaders['x-hwid'], 'abc');

      // The profile content round-trips with parsed metadata.
      expect(result.body, server.body);
      expect(result.info.upload, 10);
      expect(result.info.download, 20);
      expect(result.info.total, 100);
      expect(result.info.isEmpty, isFalse);
    });

    test('a literal payload keeps its own #announce directive', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      const String payload =
          'vless://uuid@host:443?type=tcp#node\n'
          '#announce: base64:SGFwcCB0aGUgYmVzdCE=';
      final String input = 'happ://add/${base64.encode(_utf8Bytes(payload))}';

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        input,
        identityHeaders: _identityHeaders,
      );

      // A literal payload has no HTTP headers to read, but its body
      // directives still describe the subscription.
      expect(result.body, payload);
      expect(result.info.announce, 'Happ the best!');
      expect(result.info.isEmpty, isFalse);
      expect(server.requests, isEmpty);
    });

    test('a literal payload is not fetched', () async {
      final FakeSubscriptionServer server = FakeSubscriptionServer();
      await server.start();
      addTearDown(server.stop);

      const String shareLink = 'vless://uuid@host:443?type=tcp#node';
      final String input = 'happ://add/${base64.encode(_utf8Bytes(shareLink))}';

      final SubscriptionFetchResult result = await fetchSubscriptionInput(
        input,
        identityHeaders: _identityHeaders,
      );

      // The payload is returned verbatim with no metadata and the
      // loopback server never saw a request.
      expect(result.body, shareLink);
      expect(result.info.isEmpty, isTrue);
      expect(server.requests, isEmpty);
    });

    test('incy crypt links report as unsupported', () async {
      final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

      await expectLater(
        () => resolveSubscriptionInput('incy://crypt1/AAAA'),
        throwsA(isA<CryptUnsupportedException>()),
      );

      // The UI-facing error text maps the exception to the localized
      // "not supported" message.
      expect(
        describeSubscriptionError(
          const CryptUnsupportedException('INCY encrypted links'),
          l10n,
        ),
        l10n.profilesCryptUnsupported,
      );
      expect(
        l10n.profilesCryptUnsupported,
        'This encrypted link type is not supported yet.',
      );

      // A crypt payload no bundled key can decrypt maps to the localized
      // decryption-failure message.
      await expectLater(
        () => resolveSubscriptionInput('happ://crypt9/AAAA'),
        throwsA(isA<CryptLinkException>()),
      );
      expect(
        describeSubscriptionError(
          const CryptLinkException('unknown happ crypt variant'),
          l10n,
        ),
        l10n.profilesCryptInvalid,
      );
      expect(
        l10n.profilesCryptInvalid,
        'Could not decrypt the subscription link.',
      );

      // Any other error keeps its toString() as the detail text.
      expect(
        describeSubscriptionError(const FormatException('bad input'), l10n),
        contains('bad input'),
      );
    });
  });

  testWidgets('add dialog offers to decrypt and replaces the URL field', (
    WidgetTester tester,
  ) async {
    final String encrypted = _crypt3Link(
      _keyOf('crypt3'),
      'https://example.com/sub',
      73,
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<ProfilesController>.value(value: profiles),
          ChangeNotifierProvider<SettingsController>.value(value: settings),
          ChangeNotifierProvider<LogsController>.value(value: logs),
          ChangeNotifierProvider<ConnectionController>.value(value: connection),
          ChangeNotifierProvider<DeviceIdentityController>.value(
            value: deviceIdentity,
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    showAddProfileDialog(context, initialInput: encrypted),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Encrypted link detected'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    await tester.tap(find.text('Decrypt'));
    await tester.pumpAndSettle();

    expect(find.text('Encrypted link detected'), findsNothing);
    final Iterable<TextField> fields = tester.widgetList<TextField>(
      find.byType(TextField),
    );
    expect(
      fields.any(
        (TextField field) =>
            field.controller?.text == 'https://example.com/sub',
      ),
      isTrue,
    );
  });

  group('ProfilesPage update over a crypt link', () {
    /// Pumps the real [ProfilesPage] with the full provider stack and the
    /// en localizations.
    Future<void> pumpProfilesPage(WidgetTester tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: <SingleChildWidget>[
            ChangeNotifierProvider<ProfilesController>.value(value: profiles),
            ChangeNotifierProvider<SettingsController>.value(value: settings),
            ChangeNotifierProvider<LogsController>.value(value: logs),
            ChangeNotifierProvider<ConnectionController>.value(
              value: connection,
            ),
            ChangeNotifierProvider<DeviceIdentityController>.value(
              value: deviceIdentity,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ProfilesPage(urlOpener: opener.fn),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'a happ://crypt3 remoteUrl updates with the Happ User-Agent and persists the fetched metadata',
      (WidgetTester tester) async {
        final FakeSubscriptionServer server = FakeSubscriptionServer();
        // Start the loopback server OUTSIDE the fake-async zone (its idle
        // timers are then real-zone timers and never stay pending on the
        // fake clock).
        await tester.runAsync(() => server.start());
        addTearDown(server.stop);

        // The server answers with a small supported-proxy sing-box config
        // (remote proxy-free raw JSON is rejected by design) and a
        // subscription-userinfo header (traffic + expiry 10 days out).
        final int expireSeconds =
            DateTime.now()
                .add(const Duration(days: 10))
                .millisecondsSinceEpoch ~/
            1000;
        server.userInfo =
            'upload=1; download=2; total=100; expire=$expireSeconds';
        server.body = jsonEncode(<String, Object?>{
          'outbounds': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'vless',
              'tag': 'crypt-node',
              'server': 'crypt.example',
              'server_port': 443,
              'uuid': '77777777-7777-7777-7777-777777777777',
            },
          ],
        });

        // Seed one profile whose stored remote URL is the crypt link over
        // the loopback server (never a plain URL).
        final String remoteLink = _crypt3Link(_keyOf('crypt3'), server.url, 42);
        await store.saveProfiles(<Profile>[
          Profile(
            id: 'crypt-1',
            name: 'CryptSub',
            remoteUrl: remoteLink,
            rawConfig: '{"route":{"final":"old-conf"}}',
            updatedAt: DateTime(2026, 1, 1),
          ),
        ]);
        profiles = ProfilesController(store: store);
        await profiles.load();
        // ConnectionController listens on the ProfilesController instance;
        // keep it wired to the freshly reloaded one.
        connection.dispose();
        connection = ConnectionController(
          profiles: profiles,
          settings: settings,
          logs: logs,
        );

        await pumpProfilesPage(tester);

        // Open the tile's popup menu and launch the update. The shared
        // per-subscription flow first asks how to update; choose Direct
        // (the pre-feature behavior) so the fetch starts.
        await tester.tap(find.byType(PopupMenuButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Update subscription'));
        await tester.pumpAndSettle();
        expect(find.text('How to update?'), findsOneWidget);
        expect(find.text('Direct'), findsOneWidget);
        await tester.tap(find.text('Direct'));

        // The fetch happens against the real loopback socket outside the
        // fake-async clock: wait until the request arrived.
        await tester.runAsync(() async {
          final Stopwatch watch = Stopwatch()..start();
          while (server.requests.isEmpty && watch.elapsed < _realWaitBudget) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });

        // Flush the app's fake-async continuation (parse, updateProfile,
        // snackbar), then poll until the fetched metadata persists.
        for (var round = 0; round < 20; round++) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          if (ProfileStore(preferences: preferences)
                  .getProfile('crypt-1')!
                  .subscription
                  .total ==
              100) {
            break;
          }
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
        }

        // The server saw EXACTLY one request, with the Happ User-Agent
        // (the crypt link presented the importing client, not the app's
        // own identity UA).
        expect(server.requests, hasLength(1));
        final (String method, String path, Map<String, String> gotHeaders) =
            server.requests.single;
        expect(method, 'GET');
        expect(path, '/');
        expect(gotHeaders['user-agent'], happUserAgent);

        // The profile persisted: a config rebuilt from the fetched supported
        // proxy (remote raw configs are never stored verbatim), a moved
        // updatedAt, and the metadata parsed from the fetched userinfo
        // headers - checked through a FRESH ProfileStore (real persistence).
        final Profile persisted = ProfileStore(preferences: preferences)
            .getProfile('crypt-1')!;
        expect(persisted.rawConfig, isNot(server.body));
        expect(persisted.rawConfig, contains('crypt-node'));
        expect(persisted.updatedAt.isAfter(DateTime(2026, 1, 1)), isTrue);
        expect(persisted.subscription.total, 100);
        expect(persisted.subscription.upload, 1);
        expect(persisted.subscription.download, 2);
        expect(persisted.subscription.expire, isNotNull);

        // The success snackbar shows for the updated profile.
        expect(find.text('Updated CryptSub'), findsOneWidget);

        // Flush the snackbar's auto-dismiss timer so the test ends
        // without pending timers.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      },
    );
  });
}
