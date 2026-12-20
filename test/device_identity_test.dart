// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for the device identity backend
// (lib/backend/device_identity.dart).
//
// Coverage: generateHwid shape/uniqueness, DeviceIdentityStore
// (first-load generation+persist, reload stability, corrupt-blob
// regeneration), DeviceIdentityController.load with injected resolvers,
// the User-Agent resolution matrix, requestHeaders composition
// (sendHwid on/off, override-beats-real, empty-effective omissions),
// resetHwid (changes+persists+notifies), and update persistence.
//
// SharedPreferences uses setMockInitialValues; the resolvers are injected
// fakes so no platform channel is hit.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDeviceInfoResolver {
  _FakeDeviceInfoResolver(this.answer);

  RealDeviceInfo? answer;
  int calls = 0;

  /// The injectable function value for `DeviceInfoResolver`.
  DeviceInfoResolver get fn => () async {
        calls++;
        return answer;
      };
}

class _FakeAppVersionResolver {
  _FakeAppVersionResolver(this.answer);

  String? answer;
  int calls = 0;

  /// The injectable function value for `AppVersionResolver`.
  AppVersionResolver get fn => () async {
        calls++;
        return answer;
      };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeviceIdentity.generateHwid', () {
    test('is 32 lowercase hex chars and differs across calls', () {
      final String first = DeviceIdentity.generateHwid();
      expect(first, matches(RegExp(r'^[0-9a-f]{32}$')));
      final String second = DeviceIdentity.generateHwid();
      expect(second, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(second, isNot(first));
    });
  });

  group('DeviceIdentity', () {
    test('fromJson/toJson round-trip and toJson omits nulls', () {
      final DeviceIdentity original = DeviceIdentity(
        hwid: 'a' * 32,
        modelOverride: 'Pixel 9',
        userAgentOverride: 'Happ/<version>',
      );
      final DeviceIdentity back = DeviceIdentity.fromJson(original.toJson());
      expect(back.hwid, 'a' * 32);
      expect(back.modelOverride, 'Pixel 9');
      expect(back.osOverride, isNull);
      expect(back.osVersionOverride, isNull);
      expect(back.userAgentOverride, 'Happ/<version>');
      expect(back.toJson().containsKey('osOverride'), isFalse);
      expect(DeviceIdentity.fromJson(<String, Object?>{}).hwid, '');
      expect(DeviceIdentity.fromJson(<String, Object?>{}).isEmpty, isTrue);
    });

    test('isEmpty is false with any override set', () {
      expect(
        DeviceIdentity(hwid: 'a' * 32, osOverride: 'Android').isEmpty,
        isFalse,
      );
    });

    test('copyWith replaces, clears, and keeps', () {
      final DeviceIdentity base = DeviceIdentity(
        hwid: 'a' * 32,
        modelOverride: 'Pixel 9',
      );
      expect(base.copyWith(hwid: 'b' * 32).hwid, 'b' * 32);
      expect(base.copyWith(modelOverride: 'X').modelOverride, 'X');
      expect(base.copyWith().modelOverride, 'Pixel 9');
      expect(base.copyWith(clearModelOverride: true).modelOverride, isNull);
      expect(base.copyWith(clearModelOverride: true).isEmpty, isTrue);
    });

    test('userAgent resolution matrix', () {
      // Default when unset.
      expect(DeviceIdentity(hwid: 'a' * 32).userAgent('1.2.3'), 'Ghost/1.2.3');
      // Template placeholder replaced.
      expect(
        DeviceIdentity(hwid: 'a' * 32, userAgentOverride: 'Ghost/<version>')
            .userAgent('1.2.3'),
        'Ghost/1.2.3',
      );
      // Literal string untouched.
      expect(
        DeviceIdentity(hwid: 'a' * 32, userAgentOverride: 'Happ/4.13.0')
            .userAgent('1.2.3'),
        'Happ/4.13.0',
      );
      // Blank override falls back to the default.
      expect(
        DeviceIdentity(hwid: 'a' * 32, userAgentOverride: '   ').userAgent(
          '1.2.3',
        ),
        'Ghost/1.2.3',
      );
      // Custom manual string passes through (placeholder included).
      expect(
        DeviceIdentity(hwid: 'a' * 32, userAgentOverride: 'v2rayNG/1.9.16')
            .userAgent('9.9.9'),
        'v2rayNG/1.9.16',
      );
    });
  });

  group('DeviceIdentityStore', () {
    test('first load generates AND persists; reload returns the same hwid',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final DeviceIdentityStore store = DeviceIdentityStore(
        preferences: preferences,
      );
      final DeviceIdentity loaded = store.load();
      expect(loaded.hwid, matches(RegExp(r'^[0-9a-f]{32}$')));
      // The freshly drawn identity was persisted immediately.
      expect(preferences.getString(DeviceIdentityStore.storageKey), isNotNull);
      final DeviceIdentity reloaded = store.load();
      expect(reloaded.hwid, loaded.hwid);
      // And its overrides survive too.
      final DeviceIdentity withOverride = loaded.copyWith(
        modelOverride: 'Pixel 9',
      );
      await store.save(withOverride);
      expect(store.load().modelOverride, 'Pixel 9');
    });

    test('a corrupt blob regenerates a fresh identity and heals the store',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        DeviceIdentityStore.storageKey: 'not json at all',
      });
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final DeviceIdentityStore store = DeviceIdentityStore(
        preferences: preferences,
      );
      final DeviceIdentity loaded = store.load();
      expect(loaded.hwid, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(loaded.isEmpty, isTrue);
      // The healed blob now carries a parseable fresh identity.
      final DeviceIdentity reloaded = store.load();
      expect(reloaded.hwid, loaded.hwid);
    });

    test(
      'a blank-hwid blob is treated as corrupt and regenerated',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          DeviceIdentityStore.storageKey: jsonEncode(<String, Object?>{
            'hwid': '',
            'modelOverride': 'Pixel 9',
          }),
        });
        final SharedPreferences preferences =
            await SharedPreferences.getInstance();
        final DeviceIdentityStore store = DeviceIdentityStore(
          preferences: preferences,
        );
        final DeviceIdentity loaded = store.load();
        expect(loaded.hwid, matches(RegExp(r'^[0-9a-f]{32}$')));
      },
    );
  });

  group('DeviceIdentityController', () {
    Future<(DeviceIdentityController, SharedPreferences)> controllerFixture({
      RealDeviceInfo? device,
      String? version,
      Map<String, Object>? initialStore,
    }) async {
      SharedPreferences.setMockInitialValues(initialStore ?? const {});
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final DeviceIdentityController controller = DeviceIdentityController(
        store: DeviceIdentityStore(preferences: preferences),
        deviceInfoResolver: _FakeDeviceInfoResolver(device).fn,
        appVersionResolver: _FakeAppVersionResolver(version).fn,
      );
      return (controller, preferences);
    }

    test('load() fills realDevice and appVersion from the resolvers',
        () async {
      final (DeviceIdentityController controller, _) =
          await controllerFixture(
        device: RealDeviceInfo(
          model: 'Pixel 8',
          os: 'Android',
          osVersion: '14',
        ),
        version: '1.2.3',
      );
      int notifies = 0;
      controller.addListener(() => notifies++);
      await controller.load();
      expect(notifies, 1);
      expect(controller.realDevice?.model, 'Pixel 8');
      expect(controller.realDevice?.os, 'Android');
      expect(controller.realDevice?.osVersion, '14');
      expect(controller.appVersion, '1.2.3');
      expect(controller.identity.hwid, matches(RegExp(r'^[0-9a-f]{32}$')));
    });

    test(
      'resolver failures and null versions fall back cleanly',
      () async {
        final (DeviceIdentityController controller, _) = await controllerFixture(
          device: null,
          version: null,
        );
        await controller.load();
        expect(controller.realDevice, isNull);
        expect(controller.appVersion, '1.0.0'); // fallbackAppVersion
        expect(controller.effectiveModel, '');
        expect(controller.effectiveOs, '');
        expect(controller.effectiveOsVersion, '');
        expect(controller.effectiveUserAgent, 'Ghost/1.0.0');
      },
    );

    test('effective* prefer the override, fall back to the real device',
        () async {
      final (DeviceIdentityController controller, _) = await controllerFixture(
        device: RealDeviceInfo(
          model: 'Pixel 8',
          os: 'Android',
          osVersion: '14',
        ),
        version: '1.2.3',
      );
      await controller.load();
      // No overrides: real values.
      expect(controller.effectiveModel, 'Pixel 8');
      expect(controller.effectiveOs, 'Android');
      expect(controller.effectiveOsVersion, '14');
      // Overrides win.
      await controller.update(
        controller.identity.copyWith(
          modelOverride: ' Mac ',
          osOverride: 'iOS',
          osVersionOverride: '17.5',
        ),
      );
      expect(controller.effectiveModel, 'Mac'); // trimmed
      expect(controller.effectiveOs, 'iOS');
      expect(controller.effectiveOsVersion, '17.5');
    });

    test(
      'requestHeaders(sendHwid: true) has all five headers, override beats real',
      () async {
        final (DeviceIdentityController controller, _) = await controllerFixture(
          device: RealDeviceInfo(
            model: 'Pixel 8',
            os: 'Android',
            osVersion: '14',
          ),
          version: '1.2.3',
        );
        await controller.load();
        await controller.update(
          controller.identity.copyWith(
            modelOverride: 'MacBook Pro',
            osOverride: 'Mac OS',
            osVersionOverride: '14.5',
            userAgentOverride: 'Happ/<version>',
          ),
        );
        final Map<String, String> headers =
            controller.requestHeaders(sendHwid: true);
        expect(headers.keys.toList(), <String>[
          'User-Agent',
          'X-HWID',
          'X-Device-Model',
          'X-Device-OS',
          'x-ver-os',
        ]);
        expect(headers['User-Agent'], 'Happ/1.2.3');
        expect(headers['X-HWID'], controller.identity.hwid);
        expect(headers['X-Device-Model'], 'MacBook Pro');
        expect(headers['X-Device-OS'], 'Mac OS');
        expect(headers['x-ver-os'], '14.5');
      },
    );

    test('requestHeaders(sendHwid: false) omits X-HWID only', () async {
      final (DeviceIdentityController controller, _) = await controllerFixture(
        device: RealDeviceInfo(
          model: 'Pixel 8',
          os: 'Android',
          osVersion: '14',
        ),
        version: '1.2.3',
      );
      await controller.load();
      final Map<String, String> headers =
          controller.requestHeaders(sendHwid: false);
      expect(headers.containsKey('X-HWID'), isFalse);
      expect(headers.keys, <String>[
        'User-Agent',
        'X-Device-Model',
        'X-Device-OS',
        'x-ver-os',
      ]);
    });

    test('empty effective device values are omitted from the headers',
        () async {
      final (DeviceIdentityController controller, _) =
          await controllerFixture(device: null, version: null);
      await controller.load();
      final Map<String, String> headers =
          controller.requestHeaders(sendHwid: true);
      expect(headers.keys.toList(), <String>['User-Agent', 'X-HWID']);
      expect(headers['User-Agent'], 'Ghost/1.0.0');
    });

    test(
      'resetHwid draws a new hwid, persists it, and notifies',
      () async {
        final (DeviceIdentityController controller, SharedPreferences
                preferences) = await controllerFixture(
          device: null,
          version: '1.2.3',
        );
        await controller.load();
        final String before = controller.identity.hwid;
        int notifies = 0;
        controller.addListener(() => notifies++);
        await controller.resetHwid();
        expect(notifies, 1);
        expect(controller.identity.hwid, isNot(before));
        expect(
          controller.identity.hwid,
          matches(RegExp(r'^[0-9a-f]{32}$')),
        );
        // Persisted: a fresh store over the same preferences reads it.
        expect(
          DeviceIdentityStore(preferences: preferences)
              .load()
              .hwid,
          controller.identity.hwid,
        );
      },
    );

    test('update() persists the new identity', () async {
      final (DeviceIdentityController controller, SharedPreferences
              preferences) = await controllerFixture(
        device: null,
        version: '1.2.3',
      );
      await controller.load();
      final DeviceIdentity updated = controller.identity.copyWith(
        modelOverride: 'TestModel',
      );
      await controller.update(updated);
      expect(controller.identity.modelOverride, 'TestModel');
      final DeviceIdentity persisted = DeviceIdentityStore(
        preferences: preferences,
      ).load();
      expect(persisted.modelOverride, 'TestModel');
      expect(persisted.hwid, controller.identity.hwid);
    });
  });
}
