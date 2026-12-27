// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/clash_api_client.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/server_probe_runner.dart';
import 'package:ghost_proxy/backend/server_selection.dart';

class _FakeEngine implements ServerProbeEngine {
  _FakeEngine({this.startError});

  final Object? startError;
  bool running = false;
  int starts = 0;
  int stops = 0;
  String? config;

  @override
  bool get isRunning => running;

  @override
  Future<void> start(String config) async {
    starts++;
    this.config = config;
    if (startError != null) {
      throw startError!;
    }
    running = true;
  }

  @override
  Future<void> stop() async {
    stops++;
    running = false;
  }
}

class _FakeClashClient extends ClashApiClient {
  _FakeClashClient({this.ready = true}) : super(baseUrl: 'http://127.0.0.1:1');

  final bool ready;
  bool closed = false;
  final List<String> delayTags = <String>[];
  final Map<String, DelayResult> results = <String, DelayResult>{};

  @override
  Future<ClashVersion> getVersion() async {
    if (!ready) {
      throw Exception('not ready');
    }
    return const ClashVersion(version: 'test');
  }

  @override
  Future<DelayResult> getProxyDelay(
    String name, {
    required String url,
    int timeout = 5000,
  }) async {
    delayTags.add(name);
    final DelayResult? scripted = results[name];
    if (scripted == null) {
      throw Exception('probe failed for $name');
    }
    return scripted;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

Profile _profile() {
  return Profile(
    id: 'p1',
    name: 'Probe',
    rawConfig:
        '{"outbounds":['
        '{"type":"vless","tag":"a","server":"a.example","port":443},'
        '{"type":"trojan","tag":"b","server":"b.example","port":8443}'
        ']}',
    updatedAt: DateTime(2026, 1, 1),
  );
}

List<ProfileServer> _servers() => const <ProfileServer>[
  ProfileServer(tag: 'a', type: 'vless'),
  ProfileServer(tag: 'b', type: 'trojan'),
];

void main() {
  test('starts one engine, streams results, then stops and closes', () async {
    final _FakeEngine engine = _FakeEngine();
    final _FakeClashClient client = _FakeClashClient()
      ..results['a'] = const DelayResult(success: true, delayMs: 42)
      ..results['b'] = const DelayResult(success: true, delayMs: 84);
    String? baseUrl;
    String? secret;
    final ServerProbeRunner runner = ServerProbeRunner(
      engineFactory: () => engine,
      clientFactory: (String url, String? s) {
        baseUrl = url;
        secret = s;
        return client;
      },
    );
    final Map<String, DelayResult> measured = <String, DelayResult>{};

    await runner.run(
      profile: _profile(),
      servers: _servers(),
      delayTestUrl: 'https://example.com/204',
      onResult: (String tag, DelayResult result) => measured[tag] = result,
    );

    expect(engine.starts, 1);
    expect(engine.stops, 1);
    expect(engine.running, isFalse);
    expect(engine.config, contains('"external_controller"'));
    expect(baseUrl, startsWith('http://127.0.0.1:'));
    expect(secret, isNotEmpty);
    expect(client.closed, isTrue);
    expect(client.delayTags, containsAll(<String>['a', 'b']));
    expect(measured['a']?.delayMs, 42);
    expect(measured['b']?.delayMs, 84);
    expect(runner.isProbing, isFalse);
  });

  test('a limiter wrapper is probed through its first testable hop', () async {
    final _FakeEngine engine = _FakeEngine();
    final _FakeClashClient client = _FakeClashClient()
      ..results['a'] = const DelayResult(success: true, delayMs: 30)
      ..results['proxy'] = const DelayResult(success: true, delayMs: 55);
    final ServerProbeRunner runner = ServerProbeRunner(
      engineFactory: () => engine,
      clientFactory: (String url, String? s) => client,
    );
    final Profile profile = Profile(
      id: 'p2',
      name: 'Wrapped',
      rawConfig:
          '{"outbounds":['
          '{"type":"selector","tag":"proxy","outbounds":["a"]},'
          '{"type":"vless","tag":"a","server":"a.example","port":443},'
          '{"type":"bandwidth-limiter","tag":"bw","strategy":"global",'
          '"route":{"final":"proxy"}}],'
          '"route":{"final":"bw"}}',
      updatedAt: DateTime(2026, 1, 1),
    );
    final Map<String, DelayResult> measured = <String, DelayResult>{};

    await runner.run(
      profile: profile,
      servers: const <ProfileServer>[
        ProfileServer(tag: 'a', type: 'vless'),
        ProfileServer(tag: 'bw', type: 'bandwidth-limiter'),
      ],
      delayTestUrl: 'https://example.com/204',
      onResult: (String tag, DelayResult result) => measured[tag] = result,
    );

    // The wrapper itself is never sent to /proxies/<tag>/delay (the engine
    // would crash on the missing flow metadata); its chain's hop is.
    expect(client.delayTags, isNot(contains('bw')));
    expect(client.delayTags, containsAll(<String>['a', 'proxy']));
    expect(measured['a']?.delayMs, 30);
    expect(measured['bw']?.delayMs, 55);
    expect(measured['bw']?.success, isTrue);
  });

  test('per-server failures become failed DelayResults', () async {
    final _FakeEngine engine = _FakeEngine();
    final _FakeClashClient client = _FakeClashClient();
    final ServerProbeRunner runner = ServerProbeRunner(
      engineFactory: () => engine,
      clientFactory: (String url, String? s) => client,
    );
    final Map<String, DelayResult> measured = <String, DelayResult>{};

    await runner.run(
      profile: _profile(),
      servers: _servers(),
      delayTestUrl: 'https://example.com/204',
      onResult: (String tag, DelayResult result) => measured[tag] = result,
    );

    expect(measured['a']?.success, isFalse);
    expect(measured['a']?.message, contains('probe failed'));
  });

  test('engine start failures surface after cleanup', () async {
    final _FakeEngine engine = _FakeEngine(startError: StateError('no binary'));
    final ServerProbeRunner runner = ServerProbeRunner(
      engineFactory: () => engine,
      clientFactory: (String url, String? s) => _FakeClashClient(),
    );

    await expectLater(
      runner.run(
        profile: _profile(),
        servers: _servers(),
        delayTestUrl: 'https://example.com/204',
        onResult: (String tag, DelayResult result) {},
      ),
      throwsA(isA<StateError>()),
    );
    expect(engine.stops, 1);
    expect(runner.isProbing, isFalse);
  });

  test('cancel stops a probe stuck waiting for the API', () async {
    final _FakeEngine engine = _FakeEngine();
    final _FakeClashClient client = _FakeClashClient(ready: false);
    final ServerProbeRunner runner = ServerProbeRunner(
      engineFactory: () => engine,
      clientFactory: (String url, String? s) => client,
      readinessTimeout: const Duration(seconds: 10),
    );

    final Future<void> run = runner.run(
      profile: _profile(),
      servers: _servers(),
      delayTestUrl: 'https://example.com/204',
      onResult: (String tag, DelayResult result) {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(runner.isProbing, isTrue);

    await runner.cancel();
    await run;

    expect(client.closed, isTrue);
    expect(engine.stops, 1);
    expect(runner.isProbing, isFalse);
  });
}
