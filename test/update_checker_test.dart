// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the update checker backend: version comparison, proxy
// inbound selection, Forgejo release parsing/filtering and failure handling,
// caller-supplied client lifecycle, AppSettings.checkForUpdates persistence,
// and AppUpdateChecker's same-vs-newer behavior with injected fakes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/app_settings.dart';
import 'package:ghost_proxy/backend/update_checker.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Caller-owned client recording requests and close() calls, so the direct
/// leg's lifecycle contract is assertable.
class _TrackingClient extends http.BaseClient {
  _TrackingClient(this._body, {this.statusCode = 200});

  final String _body;
  final int statusCode;
  bool closed = false;
  int requests = 0;
  final List<http.BaseRequest> seen = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    seen.add(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(_body)),
      statusCode,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

String _releaseJson(List<Object?> releases) => jsonEncode(releases);

Map<String, Object?> _release({
  Object? tag = 'v1.2.0',
  Object? name = 'Ghost 1.2.0',
  Object? body = 'notes',
  Object? htmlUrl =
      'https://source.extera.xyz/rustyraven/Ghost/releases/tag/v1.2.0',
  bool draft = false,
  bool prerelease = false,
}) {
  return <String, Object?>{
    'tag_name': tag,
    'name': name,
    'body': body,
    'html_url': htmlUrl,
    'draft': draft,
    'prerelease': prerelease,
  };
}

/// Minimal loader-recording backend for AppUpdateChecker tests.
class _RecordingLoader {
  _RecordingLoader(this._result);

  final Future<ForgejoRelease?> Function({LocalInbound? proxy}) _result;
  final List<LocalInbound?> calls = <LocalInbound?>[];

  Future<ForgejoRelease?> load({LocalInbound? proxy}) {
    calls.add(proxy);
    return _result(proxy: proxy);
  }
}

const ForgejoRelease _stable = ForgejoRelease(
  tagName: 'v2.0.0',
  name: 'Ghost 2.0.0',
  body: '',
  htmlUrl: 'https://source.extera.xyz/rustyraven/Ghost/releases/tag/v2.0.0',
);

void main() {
  group('isNewerAppVersion', () {
    test('compares numeric dot components numerically', () {
      expect(isNewerAppVersion('1.0.2', '1.0.1'), isTrue);
      expect(isNewerAppVersion('1.10', '1.9'), isTrue);
      expect(isNewerAppVersion('1.9', '1.10'), isFalse);
      expect(isNewerAppVersion('2', '1.9.9'), isTrue);
      expect(isNewerAppVersion('1.0', '1.0.0'), isFalse);
      expect(isNewerAppVersion('1.0.0.1', '1.0'), isTrue);
    });

    test('trims, accepts a leading v and ignores build metadata', () {
      expect(isNewerAppVersion(' v1.2.3 ', '1.2.2'), isTrue);
      expect(isNewerAppVersion('V2.0.0', '1.9.9'), isTrue);
      expect(isNewerAppVersion('1.2.3+42', '1.2.3'), isFalse);
      expect(isNewerAppVersion('1.2.3+42', '1.2.4'), isFalse);
    });

    test('handles prerelease suffixes conservatively', () {
      // Prerelease candidates are never offered.
      expect(isNewerAppVersion('1.2.4-rc.1', '1.2.3'), isFalse);
      expect(isNewerAppVersion('2.0.0-beta.1', '1.9.9'), isFalse);
      // A stable candidate beats the same-core prerelease current.
      expect(isNewerAppVersion('1.2.3', '1.2.3-rc.1'), isTrue);
      expect(isNewerAppVersion('1.2.4', '1.2.3-rc.1'), isTrue);
      expect(isNewerAppVersion('1.2.2', '1.2.3-rc.1'), isFalse);
    });

    test('malformed or blank versions return false and never throw', () {
      expect(isNewerAppVersion('', '1.0.0'), isFalse);
      expect(isNewerAppVersion('1.0.0', ''), isFalse);
      expect(isNewerAppVersion('   ', '1.0.0'), isFalse);
      expect(isNewerAppVersion('abc', '1.0.0'), isFalse);
      expect(isNewerAppVersion('1..2', '1.0.0'), isFalse);
      expect(isNewerAppVersion('1.2.x', '1.0.0'), isFalse);
      expect(isNewerAppVersion('-beta', '1.0.0'), isFalse);
      expect(isNewerAppVersion('v', '1.0.0'), isFalse);
      expect(isNewerAppVersion('1.2.3', 'not a version'), isFalse);
    });
  });

  group('updateProxyInbound', () {
    test('returns null when nothing HTTP-capable is enabled', () {
      expect(updateProxyInbound(const <LocalInbound>[]), isNull);
      expect(
        updateProxyInbound(const <LocalInbound>[
          LocalInbound(type: 'socks', enabled: true, port: 2082),
        ]),
        isNull,
      );
      expect(
        updateProxyInbound(const <LocalInbound>[
          LocalInbound(type: 'http', enabled: false, port: 2081),
          LocalInbound(type: 'mixed', enabled: false, port: 2080),
        ]),
        isNull,
      );
    });

    test('prefers the first valid http inbound over mixed', () {
      const LocalInbound mixed = LocalInbound(
        type: 'mixed',
        enabled: true,
        port: 2080,
      );
      const LocalInbound httpInbound = LocalInbound(
        type: 'http',
        enabled: true,
        port: 2081,
      );
      expect(
        updateProxyInbound(const <LocalInbound>[mixed, httpInbound]),
        httpInbound,
      );
      expect(
        updateProxyInbound(const <LocalInbound>[httpInbound, mixed]),
        httpInbound,
      );
    });

    test('falls back to the first enabled mixed inbound', () {
      const LocalInbound first = LocalInbound(
        type: 'mixed',
        enabled: true,
        port: 2080,
      );
      const LocalInbound second = LocalInbound(
        type: 'mixed',
        enabled: true,
        port: 2083,
      );
      expect(updateProxyInbound(const <LocalInbound>[first, second]), first);
    });

    test('skips out-of-range ports and never selects socks', () {
      expect(
        updateProxyInbound(const <LocalInbound>[
          LocalInbound(type: 'http', enabled: true, port: 0),
          LocalInbound(type: 'mixed', enabled: true, port: 70000),
          LocalInbound(type: 'socks', enabled: true, port: 2082),
          LocalInbound(type: 'http', enabled: true, port: 2090),
        ]),
        const LocalInbound(type: 'http', enabled: true, port: 2090),
      );
    });
  });

  group('fetchLatestForgejoRelease', () {
    test('requests the releases endpoint with Accept json', () async {
      final _TrackingClient client = _TrackingClient(
        _releaseJson(<Object?>[_release()]),
      );
      await fetchLatestForgejoRelease(client: client);
      expect(client.requests, 1);
      final http.BaseRequest request = client.seen.single;
      expect(request.method, 'GET');
      expect(
        request.url.toString(),
        'https://source.extera.xyz/api/v1/repos/rustyraven/Ghost/releases?limit=20',
      );
      expect(request.headers['Accept'], 'application/json');
    });

    test(
      'returns the first stable usable release and normalizes fields',
      () async {
        final _TrackingClient client = _TrackingClient(
          _releaseJson(<Object?>[
            _release(tag: 'v0.9.0', draft: true),
            _release(tag: 'v0.9.1', prerelease: true),
            _release(tag: '   '),
            _release(tag: 'v0.9.2', htmlUrl: 'not-a-url'),
            _release(
              tag: ' v1.0.0 ',
              name: '   ',
              body: null,
              htmlUrl: 'https://source.extera.xyz/rustyraven/Ghost/releases/tag/v1.0.0',
            ),
            _release(tag: 'v2.0.0'),
          ]),
        );
        final ForgejoRelease? release = await fetchLatestForgejoRelease(
          client: client,
        );
        expect(release, isNotNull);
        expect(release!.tagName, 'v1.0.0');
        expect(release.name, 'v1.0.0');
        expect(release.body, '');
        expect(
          release.htmlUrl,
          'https://source.extera.xyz/rustyraven/Ghost/releases/tag/v1.0.0',
        );
      },
    );

    test('keeps the provided display name and body', () async {
      final _TrackingClient client = _TrackingClient(
        _releaseJson(<Object?>[
          _release(name: ' Ghost 1.2.0 ', body: 'Release notes'),
        ]),
      );
      final ForgejoRelease? release = await fetchLatestForgejoRelease(
        client: client,
      );
      expect(release!.name, 'Ghost 1.2.0');
      expect(release.body, 'Release notes');
    });

    test('returns null when no stable usable release exists', () async {
      final _TrackingClient client = _TrackingClient(
        _releaseJson(<Object?>[
          _release(draft: true),
          _release(prerelease: true),
          _release(tag: ''),
        ]),
      );
      expect(await fetchLatestForgejoRelease(client: client), isNull);
      expect(
        await fetchLatestForgejoRelease(client: _TrackingClient('[]')),
        isNull,
      );
    });

    test('throws on non-2xx responses', () async {
      final _TrackingClient client = _TrackingClient('[]', statusCode: 404);
      expect(
        fetchLatestForgejoRelease(client: client),
        throwsA(isA<HttpException>()),
      );
    });

    test('throws on malformed payloads', () async {
      expect(
        fetchLatestForgejoRelease(client: _TrackingClient('not json at all')),
        throwsA(isA<FormatException>()),
      );
      expect(
        fetchLatestForgejoRelease(client: _TrackingClient('{"a": 1}')),
        throwsA(isA<FormatException>()),
      );
    });

    test('does not close a caller-supplied client', () async {
      final _TrackingClient client = _TrackingClient(
        _releaseJson(<Object?>[_release()]),
      );
      await fetchLatestForgejoRelease(client: client);
      expect(client.closed, isFalse);
    });

    test('rejects combining a test client with a proxy inbound', () async {
      expect(
        fetchLatestForgejoRelease(
          client: MockClient(
            (http.Request _) async => http.Response('[]', 200),
          ),
          proxy: const LocalInbound(type: 'http', enabled: true, port: 2081),
        ),
        throwsArgumentError,
      );
    });

    test('fails through MockClient without touching the network', () async {
      final MockClient client = MockClient((http.Request request) async {
        expect(request.url.path, '/api/v1/repos/rustyraven/Ghost/releases');
        return http.Response(_releaseJson(<Object?>[_release()]), 200);
      });
      expect(await fetchLatestForgejoRelease(client: client), isNotNull);
    });
  });

  group('AppUpdateChecker', () {
    test('returns an update only for a newer release', () async {
      final _RecordingLoader newer = _RecordingLoader(
        ({LocalInbound? proxy}) async => _stable,
      );
      final AppUpdateChecker checker = AppUpdateChecker(
        resolveVersion: () async => '1.9.0',
        loadRelease: newer.load,
      );
      final AppUpdate? update = await checker.check();
      expect(update, isNotNull);
      expect(update!.currentVersion, '1.9.0');
      expect(update.release.tagName, 'v2.0.0');
      expect(newer.calls, <LocalInbound?>[null]);
    });

    test(
      'returns null for same, older, missing and invalid releases',
      () async {
        Future<AppUpdate?> checkAgainst(String tag) {
          return AppUpdateChecker(
            resolveVersion: () async => '1.9.0',
            loadRelease: ({LocalInbound? proxy}) async => ForgejoRelease(
              tagName: tag,
              name: tag,
              body: '',
              htmlUrl: 'https://example.com/release',
            ),
          ).check();
        }

        expect(await checkAgainst('1.9.0'), isNull);
        expect(await checkAgainst('v1.9.0'), isNull);
        expect(await checkAgainst('1.8.9'), isNull);
        expect(await checkAgainst('garbage'), isNull);
        expect(
          await AppUpdateChecker(
            resolveVersion: () async => '1.9.0',
            loadRelease: ({LocalInbound? proxy}) async => null,
          ).check(),
          isNull,
        );
      },
    );

    test('passes exactly the supplied proxy to the loader', () async {
      const LocalInbound inbound = LocalInbound(
        type: 'http',
        enabled: true,
        port: 2081,
      );
      final _RecordingLoader loader = _RecordingLoader(
        ({LocalInbound? proxy}) async => null,
      );
      final AppUpdateChecker checker = AppUpdateChecker(
        resolveVersion: () async => '1.0.0',
        loadRelease: loader.load,
      );
      await checker.check(proxy: inbound);
      expect(loader.calls.single, same(inbound));
    });

    test('does not invoke the loader for a blank installed version', () async {
      final _RecordingLoader loader = _RecordingLoader(
        ({LocalInbound? proxy}) async => _stable,
      );
      final AppUpdateChecker checker = AppUpdateChecker(
        resolveVersion: () async => '   ',
        loadRelease: loader.load,
      );
      expect(await checker.check(), isNull);
      expect(loader.calls, isEmpty);
    });

    test('propagates loader failures to the caller', () async {
      final AppUpdateChecker checker = AppUpdateChecker(
        resolveVersion: () async => '1.0.0',
        loadRelease: ({LocalInbound? proxy}) async =>
            throw const HttpException('offline'),
      );
      expect(checker.check(), throwsA(isA<HttpException>()));
    });
  });

  group('AppSettings.checkForUpdates', () {
    test('defaults to enabled and survives a JSON round-trip', () {
      const AppSettings settings = AppSettings();
      expect(settings.checkForUpdates, isTrue);
      expect(settings.toJson()['checkForUpdates'], isTrue);
      expect(AppSettings.fromJson(settings.toJson()).checkForUpdates, isTrue);
      final AppSettings disabled = settings.copyWith(checkForUpdates: false);
      expect(disabled.checkForUpdates, isFalse);
      expect(AppSettings.fromJson(disabled.toJson()).checkForUpdates, isFalse);
    });

    test('missing or non-bool payload values fall back to enabled', () {
      expect(AppSettings.fromJson(<String, Object?>{}).checkForUpdates, isTrue);
      expect(
        AppSettings.fromJson(<String, Object?>{'checkForUpdates': 'no'})
            .checkForUpdates,
        isTrue,
      );
      expect(
        AppSettings.fromJson(<String, Object?>{'checkForUpdates': false})
            .checkForUpdates,
        isFalse,
      );
    });
  });
}
