// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/profile_store.dart';
import 'package:ghost_proxy/backend/server_probe_config.dart';

Profile _profile(String rawConfig, {String selectedServer = ''}) {
  return Profile(
    id: 'p1',
    name: 'Probe',
    rawConfig: rawConfig,
    updatedAt: DateTime(2026, 1, 1),
    selectedServer: selectedServer,
  );
}

Map<String, Object?> _decode(String config) =>
    Map<String, Object?>.from(jsonDecode(config) as Map);

void main() {
  const String rawConfig =
      '{"log":{"level":"debug"},'
      '"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":2080}],'
      '"services":[{"type":"ssm-api"}],'
      '"outbounds":['
      '{"type":"selector","tag":"proxy","outbounds":["alpha","beta"]},'
      '{"type":"vless","tag":"alpha","server":"a.example","port":443},'
      '{"type":"trojan","tag":"beta","server":"b.example","port":8443}],'
      '"route":{"final":"proxy","rules":[{"protocol":"dns"}]},'
      '"experimental":{"cache_file":{"enabled":true},'
      '"clash_api":{"external_controller":"127.0.0.1:9090"}}}';

  test('keeps outbounds but strips inbound/route/service/log sections', () {
    final Map<String, Object?> config = _decode(
      buildServerProbeConfig(
        _profile(rawConfig),
        apiPort: 19090,
        apiSecret: 'secret',
      ),
    );

    expect(config.containsKey('inbounds'), isFalse);
    expect(config.containsKey('route'), isFalse);
    expect(config.containsKey('services'), isFalse);
    expect(config.containsKey('log'), isFalse);
    expect(config['outbounds'], hasLength(3));
  });

  test('replaces experimental with a private clash_api and drops cache', () {
    final Map<String, Object?> config = _decode(
      buildServerProbeConfig(
        _profile(rawConfig),
        apiPort: 19090,
        apiSecret: 'secret',
      ),
    );
    final Map<String, Object?> experimental = Map<String, Object?>.from(
      config['experimental']! as Map,
    );
    expect(experimental.containsKey('cache_file'), isFalse);
    final Map<String, Object?> clashApi = Map<String, Object?>.from(
      experimental['clash_api']! as Map,
    );
    expect(clashApi['external_controller'], '127.0.0.1:19090');
    expect(clashApi['secret'], 'secret');
  });

  test('applies the persisted selected server to the selector default', () {
    final Map<String, Object?> config = _decode(
      buildServerProbeConfig(
        _profile(rawConfig, selectedServer: 'beta'),
        apiPort: 19090,
        apiSecret: 'secret',
      ),
    );
    final Map<String, Object?> selector = (config['outbounds']! as List)
        .cast<Map<String, Object?>>()
        .firstWhere((Map<String, Object?> entry) => entry['tag'] == 'proxy');
    expect(selector['default'], 'beta');
  });

  test('rejects invalid JSON and configs without servers', () {
    expect(
      () => buildServerProbeConfig(
        _profile('not json'),
        apiPort: 1,
        apiSecret: 's',
      ),
      throwsFormatException,
    );
    expect(
      () => buildServerProbeConfig(
        _profile('{"outbounds":[]}'),
        apiPort: 1,
        apiSecret: 's',
      ),
      throwsFormatException,
    );
  });

  _qwdttDeviceIDTests();
}

void _qwdttDeviceIDTests() {
  group('qWDTT device id', () {
    Profile qwdttProfile({String deviceID = ''}) {
      final String idField = deviceID.isEmpty ? '' : ',"device_id":"$deviceID"';
      return _profile(
        '{"outbounds":[{"type":"qwdtt","tag":"qw",'
        '"peer":"1.2.3.4:56000","password":"secret"$idField}]}',
      );
    }

    Map<String, Object?> qwdttOutbound(String config) {
      return (_decode(config)['outbounds']! as List)
          .cast<Map<String, Object?>>()
          .firstWhere((Map<String, Object?> entry) => entry['type'] == 'qwdtt');
    }

    test('injects the install-wide id into qwdtt outbounds', () {
      final String config = buildServerProbeConfig(
        qwdttProfile(),
        apiPort: 19090,
        apiSecret: 'secret',
        qwdttDeviceID: 'install-id',
      );
      expect(qwdttOutbound(config)['device_id'], 'install-id');
    });

    test('keeps an explicit profile device id', () {
      final String config = buildServerProbeConfig(
        qwdttProfile(deviceID: 'profile-id'),
        apiPort: 19090,
        apiSecret: 'secret',
        qwdttDeviceID: 'install-id',
      );
      expect(qwdttOutbound(config)['device_id'], 'profile-id');
    });

    test('does nothing without an id', () {
      final String config = buildServerProbeConfig(
        qwdttProfile(),
        apiPort: 19090,
        apiSecret: 'secret',
      );
      expect(qwdttOutbound(config).containsKey('device_id'), isFalse);
    });
  });
}
