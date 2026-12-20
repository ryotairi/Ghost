// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for mergeClashApiIntoConfig: verifies the GUI-required
// `experimental.clash_api` section is injected into sing-box configs written
// from profile rawConfig, and that existing/invalid configs are untouched.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/config_merge.dart';

/// Decodes [json0] so tests can assert on merged structure.
Map<String, Object?> _decode(String json0) =>
    Map<String, Object?>.from(jsonDecode(json0) as Map);

void main() {
  group('mergeClashApiIntoConfig', () {
    test('config without experimental is merged', () {
      const String raw =
          '{"outbounds":[{"type":"direct","tag":"direct"}],'
          '"route":{"final":"direct"}}';

      final String merged = mergeClashApiIntoConfig(raw);
      final Map<String, Object?> config = _decode(merged);

      final Map<String, Object?> experimental =
          config['experimental']! as Map<String, Object?>;
      final Map<String, Object?> clashApi =
          experimental['clash_api']! as Map<String, Object?>;
      expect(clashApi['external_controller'], '127.0.0.1:9090');
      expect(clashApi['default_mode'], 'rule');
      final Map<String, Object?> cacheFile =
          experimental['cache_file']! as Map<String, Object?>;
      expect(cacheFile['enabled'], true);
      // Original top-level keys survive.
      expect(config['outbounds'], isNotNull);
      expect(config['route'], isNotNull);
    });

    test('config with experimental but no clash_api is merged, '
        'keeping existing keys', () {
      const String raw =
          '{"experimental":{"cache_file":{"enabled":false},'
          '"my_custom_key":42},'
          '"outbounds":[]}';

      final String merged = mergeClashApiIntoConfig(raw);
      final Map<String, Object?> config = _decode(merged);

      final Map<String, Object?> experimental =
          config['experimental']! as Map<String, Object?>;
      expect(experimental['cache_file'], <String, Object?>{'enabled': false});
      expect(experimental['my_custom_key'], 42);
      final Map<String, Object?> clashApi =
          experimental['clash_api']! as Map<String, Object?>;
      expect(clashApi['external_controller'], '127.0.0.1:9090');
      expect(clashApi['default_mode'], 'rule');
    });

    test('config with existing clash_api is untouched', () {
      const String raw =
          '{"experimental":{"clash_api":{'
          '"external_controller":"127.0.0.1:9999",'
          '"default_mode":"global"},"cache_file":{"enabled":false}}}';

      final String merged = mergeClashApiIntoConfig(raw);

      expect(merged, raw);
    });

    test('existing clash_api without default_mode is still untouched', () {
      const String raw =
          '{"experimental":{"clash_api":{"external_controller":'
          '"127.0.0.1:7900"}}}';

      final String merged = mergeClashApiIntoConfig(raw);

      expect(merged, raw);
    });

    test('non-JSON input is returned unchanged', () {
      const String raw = 'this is not json {';

      expect(mergeClashApiIntoConfig(raw), raw);
    });

    test('non-object JSON input is returned unchanged', () {
      const String raw = '[1,2,3]';
      expect(mergeClashApiIntoConfig(raw), raw);
      const String rawNumber = '42';
      expect(mergeClashApiIntoConfig(rawNumber), rawNumber);
      const String rawString = '"hello"';
      expect(mergeClashApiIntoConfig(rawString), rawString);
    });

    test('output is valid JSON containing external_controller', () {
      const String raw = '{"log":{"level":"info"}}';

      final String merged = mergeClashApiIntoConfig(raw);

      // Must parse back and round-trip the original keys.
      final Map<String, Object?> config = _decode(merged);
      expect((config['log']! as Map)['level'], 'info');
      expect(merged, contains('"127.0.0.1:9090"'));
    });
  });
}
