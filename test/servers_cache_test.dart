// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the memoized server-parse cache in
// lib/backend/server_selection.dart (`serversFromConfigCached`).
//
// Coverage: a repeated call with the same config string returns the
// IDENTICAL list instance without re-parsing (asserted with `identical`,
// the guard against the old re-parse-on-every-rebuild behavior); different
// configs parse independently (different instances, different content) and
// each result stays cached; cached results agree with the plain
// [serversFromConfig] across the app's config shapes (generated profile,
// custom no-selector config, malformed input); and the cache stays bounded
// - past the 64-entry cap old entries are evicted wholesale, after which a
// re-query yields a NEW instance with the SAME content while recently used
// entries keep their instance.
//
// The cache is process-global, so every test below uses its own config
// strings to stay order-independent.
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/server_selection.dart';

/// Generated-profile shape with two selectable members (distinct from the
/// strings used by other tests in this file).
const String _twoServerConfig =
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["cache-alpha","cache-beta"]},'
    '{"type":"vless","tag":"cache-alpha","server":"a.example","port":443},'
    '{"type":"trojan","tag":"cache-beta","server":"b.example","port":8443}]'
    '}';

/// Custom config with no selector: the concrete leaves are offered
/// unchanged (distinct tag prefix from the other tests).
const String _noSelectorConfig =
    '{"outbounds":['
    '{"type":"vless","tag":"solo-cache","server":"c.example","port":443},'
    '{"type":"direct","tag":"direct"}],'
    '"route":{"final":"solo-cache"}}';

/// A single-member generated-shape config keyed by [tag]; used to build
/// many distinct configs for the eviction test.
String _singleServerConfig(String tag) =>
    '{"outbounds":['
    '{"type":"selector","tag":"proxy","outbounds":["$tag"]},'
    '{"type":"vless","tag":"$tag","server":"s.example","port":443}]}';

void main() {
  test('the same config returns the identical cached list instance', () {
    final List<ProfileServer> first = serversFromConfigCached(_twoServerConfig);
    final List<ProfileServer> second = serversFromConfigCached(
      _twoServerConfig,
    );

    // The regression this cache guards against - re-parsing on every call -
    // is visible exactly here: the repeat call must not just build an
    // equal list, it must hand back the SAME instance.
    expect(identical(first, second), isTrue);
    expect(first, hasLength(2));
    expect(first.map((ProfileServer server) => server.tag), <String>[
      'cache-alpha',
      'cache-beta',
    ]);
  });

  test(
    'a different config parses independently and each result stays cached',
    () {
      final List<ProfileServer> generated = serversFromConfigCached(
        _twoServerConfig,
      );
      final List<ProfileServer> noSelector = serversFromConfigCached(
        _noSelectorConfig,
      );

      // Different config: different instance AND different content.
      expect(identical(generated, noSelector), isFalse);
      expect(noSelector, hasLength(1));
      expect(noSelector.single.tag, 'solo-cache');
      expect(noSelector.single.type, 'vless');
      expect(
        generated.map((ProfileServer server) => server.tag),
        isNot(contains('solo-cache')),
      );

      // Both configs remain independently memoized after the interleaving.
      expect(
        identical(generated, serversFromConfigCached(_twoServerConfig)),
        isTrue,
      );
      expect(
        identical(noSelector, serversFromConfigCached(_noSelectorConfig)),
        isTrue,
      );
    },
  );

  test('cached results agree with serversFromConfig across shapes', () {
    // The memo must not change what callers observe: cached and freshly
    // parsed results carry the same tags/types for every shape. ProfileServer
    // has value-less ==, so compare by (tag, type) records.
    for (final String config in <String>[
      _twoServerConfig,
      _noSelectorConfig,
      '{"outbounds":[{"type":"vless","tag":"late","server":"x.example"}]}',
      'not json',
      '[]',
    ]) {
      final List<(String, String)> cached = serversFromConfigCached(config)
          .map((ProfileServer server) => (server.tag, server.type))
          .toList();
      final List<(String, String)> fresh = serversFromConfig(config)
          .map((ProfileServer server) => (server.tag, server.type))
          .toList();
      expect(cached, equals(fresh));
    }
  });

  test(
    'the cache stays bounded: evicted entries re-parse to equal content',
    () {
      // Fill past the 64-entry cap with distinct configs; the first inserted
      // entry must have been evicted by the wholesale clear.
      final List<ProfileServer> earliest = serversFromConfigCached(
        _singleServerConfig('evict-0'),
      );
      for (int i = 1; i < 70; i++) {
        serversFromConfigCached(_singleServerConfig('evict-$i'));
      }

      // The oldest entry is gone: a re-query PARSES AGAIN (new instance) but
      // must still describe the same servers.
      final List<ProfileServer> reQueried = serversFromConfigCached(
        _singleServerConfig('evict-0'),
      );
      expect(identical(earliest, reQueried), isFalse);
      expect(
        reQueried.map((ProfileServer server) => (server.tag, server.type)),
        equals(
          earliest.map((ProfileServer server) => (server.tag, server.type)),
        ),
      );

      // The most recent entry is still the cached one.
      final List<ProfileServer> latest = serversFromConfigCached(
        _singleServerConfig('evict-69'),
      );
      expect(
        identical(
          latest,
          serversFromConfigCached(_singleServerConfig('evict-69')),
        ),
        isTrue,
      );
    },
  );
}
