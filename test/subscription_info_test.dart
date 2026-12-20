// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Unit tests for SubscriptionInfo (lib/backend/subscription_info.dart).
//
// Coverage: `subscription-userinfo` / `profile-web-page-url` / `support-url` /
// `profile-title` / `announce` header parsing (full set, missing header,
// malformed pairs, unknown keys, surrounding whitespace, plain vs `base64:`
// values), body `#key: value` directives (mergedWithBody / fromBody, headers
// win), the expire-seconds-vs-milliseconds threshold, the http(s)-only
// portal/support URL policy, the derived getters (usedBytes, remainingBytes,
// usedFraction, daysLeftAt incl. rounding and expiry, expiredAt), isEmpty,
// and the JSON round-trip.
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/subscription_info.dart';

void main() {
  group('SubscriptionInfo.fromHeaders', () {
    test('parses the full header set', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'subscription-userinfo':
              'upload=10; download=20; total=100; expire=1700000000',
          'profile-web-page-url': 'https://portal.example.com/user',
          'support-url': 'https://support.example.com',
        },
      );
      expect(info.upload, 10);
      expect(info.download, 20);
      expect(info.total, 100);
      expect(
        info.expire,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
      expect(info.portalUrl, 'https://portal.example.com/user');
      expect(info.supportUrl, 'https://support.example.com');
      expect(info.isEmpty, isFalse);
      expect(info.hasQuota, isTrue);
    });

    test('header lookup is case-insensitive', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'Subscription-Userinfo': 'upload=1; download=2; total=3',
          'Profile-Web-Page-Url': 'http://portal.example',
          'Support-Url': 'http://support.example',
        },
      );
      expect(info.upload, 1);
      expect(info.download, 2);
      expect(info.total, 3);
      expect(info.portalUrl, 'http://portal.example');
      expect(info.supportUrl, 'http://support.example');
    });

    test('missing headers leave every field null (isEmpty)', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{'content-type': 'application/json'},
      );
      expect(info.upload, isNull);
      expect(info.download, isNull);
      expect(info.total, isNull);
      expect(info.expire, isNull);
      expect(info.portalUrl, isNull);
      expect(info.supportUrl, isNull);
      expect(info.isEmpty, isTrue);
      expect(info.hasQuota, isFalse);
    });

    test('malformed pairs are ignored, well-formed ones still parsed', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'subscription-userinfo': 'garbage; =x; upload=; upload2x=5; upload=10; download=abc; download= 20 ; expire=',
        },
      );
      // `upload=` (empty value) is malformed -> the later `upload=10`
      // wins; `download=abc` malformed -> `download= 20 ` (trimmed)
      // parsed; unknown 'upload2x' ignored; 'garbage' and '=x' ignored;
      // 'expire=' malformed -> expire stays null.
      expect(info.upload, 10);
      expect(info.download, 20);
      expect(info.total, isNull);
      expect(info.expire, isNull);
    });

    test('unknown keys are ignored and values may carry whitespace', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'subscription-userinfo': '  upload = 7 ;  ip=1.2.3.4 ;  download = 8 ;  total = 9 ; cn=node ; expire = 1700000000  ',
        },
      );
      expect(info.upload, 7);
      expect(info.download, 8);
      expect(info.total, 9);
      expect(
        info.expire,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
    });

    test('a value containing "=" splits on the first "=" only', () {
      // Only the raw key=value format is expected, but a stray '=' in the
      // value must not corrupt the parse of the KNOWN keys it follows.
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{'subscription-userinfo': 'weird=a=b; upload=3'},
      );
      // 'weird' is unknown (ignored either way); upload parsed normally.
      expect(info.upload, 3);
    });

    test('expire >= 1e11 is treated as milliseconds, smaller as seconds', () {
      final SubscriptionInfo seconds = SubscriptionInfo.fromHeaders(
        <String, String>{'subscription-userinfo': 'expire=1700000000'},
      );
      expect(
        seconds.expire,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
      final SubscriptionInfo millis = SubscriptionInfo.fromHeaders(
        <String, String>{'subscription-userinfo': 'expire=1700000000000'},
      );
      expect(millis.expire, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      // The boundary itself (exactly 1e11) counts as milliseconds.
      final SubscriptionInfo boundary = SubscriptionInfo.fromHeaders(
        <String, String>{'subscription-userinfo': 'expire=100000000000'},
      );
      expect(
        boundary.expire,
        DateTime.fromMillisecondsSinceEpoch(100000000000),
      );
    });

    test('non-http(s) portal/support values are dropped, http(s) kept', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'profile-web-page-url': 'javascript:alert(1)',
          'support-url': 'ftp://files.example.com',
        },
      );
      expect(info.portalUrl, isNull);
      expect(info.supportUrl, isNull);
      final SubscriptionInfo ok = SubscriptionInfo.fromHeaders(<String, String>{
        'profile-web-page-url': 'HTTPS://Portal.Example',
        'support-url': 'http://support.example/path?q=1',
      });
      expect(ok.portalUrl, 'HTTPS://Portal.Example');
      expect(ok.supportUrl, 'http://support.example/path?q=1');
    });

    test('relative refs and unparseable junk never become portal/support', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'profile-web-page-url': '/relative/path',
          'support-url': ':: not a uri ::',
        },
      );
      expect(info.portalUrl, isNull);
      expect(info.supportUrl, isNull);
    });
  });

  group('SubscriptionInfo meta (profile-title / announce)', () {
    test('plain header values are used verbatim, trimmed', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'profile-title': '  Example VPN  ',
          'announce': 'Happ the best!',
        },
      );
      expect(info.title, 'Example VPN');
      expect(info.announce, 'Happ the best!');
      // Display-only metadata is still metadata: not "nothing known".
      expect(info.isEmpty, isFalse);
      expect(info.hasQuota, isFalse);
    });

    test('base64: prefixed header values are decoded as UTF-8', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{
          'profile-title': 'base64:RXhhbXBsZSBWUE4=',
          // The documented example, with the prefix in another case.
          'announce': 'BASE64:SGFwcCB0aGUgYmVzdCE=',
        },
      );
      expect(info.title, 'Example VPN');
      expect(info.announce, 'Happ the best!');
    });

    test('invalid base64 falls back to the raw payload', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{'announce': 'base64:!!!not-base64!!!'},
      );
      expect(info.announce, '!!!not-base64!!!');
    });

    test('blank and base64-only values become null', () {
      final SubscriptionInfo info = SubscriptionInfo.fromHeaders(
        <String, String>{'profile-title': '   ', 'announce': 'base64:   '},
      );
      expect(info.title, isNull);
      expect(info.announce, isNull);
      expect(info.isEmpty, isTrue);
    });

    test('body #key: value directives fill fields the headers left empty', () {
      final SubscriptionInfo info = SubscriptionInfo.none.mergedWithBody(
        'vless://70cc48c5-b2f4@example.com:443#node\n'
        '#announce: base64:SGFwcCB0aGUgYmVzdCE=\n'
        'vmess://zkIAU1JitkI\n',
      );
      expect(info.announce, 'Happ the best!');
      expect(info.title, isNull);
      expect(info.isEmpty, isFalse);
    });

    test('header values win over body directives', () {
      final SubscriptionInfo fromHeaders = SubscriptionInfo.fromHeaders(
        <String, String>{
          'profile-title': 'Header title',
          'announce': 'Header announce',
        },
      );
      final SubscriptionInfo merged = fromHeaders.mergedWithBody(
        '#profile-title: Body title\n#announce: Body announce\n',
      );
      expect(merged.title, 'Header title');
      expect(merged.announce, 'Header announce');
    });

    test('mergedWithBody only fills gaps, one directive per key', () {
      final SubscriptionInfo merged = SubscriptionInfo.none.mergedWithBody(
        '#announce: first\n#announce: second\n',
      );
      expect(merged.announce, 'first');
    });

    test('fromBody carries only body directives (no headers)', () {
      final SubscriptionInfo info = SubscriptionInfo.fromBody(
        '#profile-title: Example VPN\n#announce: Hello\n',
      );
      expect(info.title, 'Example VPN');
      expect(info.announce, 'Hello');
      expect(info.hasQuota, isFalse);
    });

    test('body parsing is case-insensitive and ignores other comments', () {
      final SubscriptionInfo info = SubscriptionInfo.none.mergedWithBody(
        '# Profile-Title :  Example VPN \n'
        '  #ANNOUNCE: Hi\n'
        '#unknown: ignored\n'
        '#nocolon\n',
      );
      expect(info.title, 'Example VPN');
      expect(info.announce, 'Hi');
    });

    test('a body without directives merges to the same value', () {
      final SubscriptionInfo original = SubscriptionInfo(upload: 1);
      final SubscriptionInfo merged = original.mergedWithBody('vless://x\n');
      expect(merged.upload, 1);
      expect(merged.title, isNull);
      expect(merged.announce, isNull);
    });

    test('display directives can be stripped without touching the payload', () {
      const String body =
          '#profile-title: Example VPN\n'
          '#announce: base64:SGVsbG8=\n'
          '# ordinary proxy comment\n'
          'vless://uuid@example.com:443#node\n';

      expect(
        stripSubscriptionMetaDirectives(body),
        '# ordinary proxy comment\n'
        'vless://uuid@example.com:443#node',
      );
    });

    test('display directives can precede a JSON config', () {
      expect(
        stripSubscriptionMetaDirectives(
          '#announce: maintenance\n{"route":{"final":"proxy"}}',
        ),
        '{"route":{"final":"proxy"}}',
      );
    });
  });

  group('SubscriptionInfo derived getters', () {
    test('usedBytes needs at least one direction', () {
      expect(SubscriptionInfo(upload: 10, download: 20).usedBytes, 30);
      expect(SubscriptionInfo(upload: 10).usedBytes, 10);
      expect(SubscriptionInfo(download: 20).usedBytes, 20);
      expect(SubscriptionInfo().usedBytes, isNull);
      expect(SubscriptionInfo.none.usedBytes, isNull);
    });

    test('remainingBytes with used directions', () {
      expect(
        SubscriptionInfo(upload: 10, download: 20, total: 100).remainingBytes,
        70,
      );
      // Over quota floors at zero.
      expect(
        SubscriptionInfo(upload: 90, download: 20, total: 100).remainingBytes,
        0,
      );
      // No usage reported despite a total: no "remaining" answer.
      expect(SubscriptionInfo(total: 100).remainingBytes, isNull);
      // Unlimited (total 0) and absent total: null.
      expect(SubscriptionInfo(upload: 1, total: 0).remainingBytes, isNull);
      expect(SubscriptionInfo(upload: 1).remainingBytes, isNull);
    });

    test('usedFraction clamps to 0..1', () {
      expect(
        SubscriptionInfo(upload: 10, download: 20, total: 100).usedFraction,
        closeTo(0.3, 1e-9),
      );
      // Over quota clamps to 1.
      expect(
        SubscriptionInfo(upload: 250, download: 250, total: 100).usedFraction,
        1.0,
      );
      // Under zero usage cannot happen (ints non-negative), but clamping
      // the low end is part of the contract.
      expect(SubscriptionInfo(total: 100).usedFraction, isNull);
      expect(SubscriptionInfo(upload: 1, total: 0).usedFraction, isNull);
    });

    test('daysLeftAt rounds partial days UP', () {
      final DateTime expire = DateTime(2024, 1, 10);
      // Full 4 days.
      expect(
        SubscriptionInfo(expire: expire).daysLeftAt(DateTime(2024, 1, 6)),
        4,
      );
      // 3 days + one hour: rounds up to 4.
      expect(
        SubscriptionInfo(expire: expire).daysLeftAt(DateTime(2024, 1, 6, 23)),
        4,
      );
      // Exactly zero difference: 0.
      expect(SubscriptionInfo(expire: expire).daysLeftAt(expire), 0);
      // No expire: null.
      expect(SubscriptionInfo().daysLeftAt(DateTime(2024, 1, 6)), isNull);
    });

    test('daysLeftAt past expiry is <= 0', () {
      final DateTime expire = DateTime(2024, 1, 10);
      expect(
        SubscriptionInfo(expire: expire).daysLeftAt(DateTime(2024, 1, 11)),
        lessThanOrEqualTo(0),
      );
      expect(
        SubscriptionInfo(expire: expire).daysLeftAt(DateTime(2024, 1, 10, 12)),
        lessThanOrEqualTo(0),
      );
    });

    test('expiredAt flips exactly at the expire instant', () {
      final DateTime expire = DateTime(2024, 1, 10);
      final SubscriptionInfo info = SubscriptionInfo(expire: expire);
      expect(info.expiredAt(DateTime(2024, 1, 9, 23)), isFalse);
      expect(info.expiredAt(expire), isTrue);
      expect(info.expiredAt(DateTime(2024, 1, 11)), isTrue);
      expect(SubscriptionInfo().expiredAt(expire), isFalse);
    });

    test('hasQuota is false without any counter', () {
      expect(SubscriptionInfo(expire: DateTime(2024)).hasQuota, isFalse);
      expect(
        SubscriptionInfo(portalUrl: 'https://x.example').hasQuota,
        isFalse,
      );
      expect(SubscriptionInfo(total: 0).hasQuota, isTrue);
    });
  });

  group('SubscriptionInfo JSON', () {
    test('round-trips a fully populated value', () {
      final SubscriptionInfo original = SubscriptionInfo(
        upload: 10,
        download: 20,
        total: 100,
        expire: DateTime(2024, 1, 10, 12, 30),
        portalUrl: 'https://portal.example',
        supportUrl: 'https://support.example',
        title: 'Example VPN',
        announce: 'Happ the best!',
      );
      final SubscriptionInfo back = SubscriptionInfo.fromJson(
        original.toJson(),
      );
      expect(back.upload, 10);
      expect(back.download, 20);
      expect(back.total, 100);
      expect(back.expire, original.expire);
      expect(back.portalUrl, 'https://portal.example');
      expect(back.supportUrl, 'https://support.example');
      expect(back.title, 'Example VPN');
      expect(back.announce, 'Happ the best!');
      expect(back.isEmpty, isFalse);
    });

    test('toJson omits nulls', () {
      final Map<String, Object?> encoded = SubscriptionInfo(upload: 10)
          .toJson();
      expect(encoded.keys, <String>['upload']);
    });

    test('fromJson of an empty map is isEmpty', () {
      expect(SubscriptionInfo.fromJson(<String, Object?>{}).isEmpty, isTrue);
    });

    test('fromJson is defensive against wrong types', () {
      // Wrong-typed numerics drop to null (never crash).
      expect(
        SubscriptionInfo.fromJson(<String, Object?>{
          'upload': 'ten',
          'total': 100.5,
        }).isEmpty,
        isTrue,
      );
      // Wrong-typed expire is dropped.
      expect(
        SubscriptionInfo.fromJson(<String, Object?>{
          'upload': 1,
          'expire': 12345,
        }).expire,
        isNull,
      );
      // A non-http URL inside stored JSON is dropped too (defense in
      // depth against hand-edited blobs).
      expect(
        SubscriptionInfo.fromJson(<String, Object?>{
          'portalUrl': 'file:///etc/passwd',
          'supportUrl': 'https://ok.example',
        }).portalUrl,
        isNull,
      );
    });

    test('fromJson drops non-string title/announce', () {
      expect(
        SubscriptionInfo.fromJson(<String, Object?>{
          'title': 42,
          'announce': <String>['x'],
        }).isEmpty,
        isTrue,
      );
    });
  });

  group('SubscriptionInfo.none', () {
    test('is the empty constant', () {
      expect(SubscriptionInfo.none.isEmpty, isTrue);
      expect(SubscriptionInfo.none.hasQuota, isFalse);
      expect(SubscriptionInfo.none.usedBytes, isNull);
      expect(SubscriptionInfo.none.remainingBytes, isNull);
      expect(SubscriptionInfo.none.usedFraction, isNull);
      expect(SubscriptionInfo.none.daysLeftAt(DateTime(2024)), isNull);
      expect(SubscriptionInfo.none.expiredAt(DateTime(2024)), isFalse);
      expect(SubscriptionInfo.none.toJson(), <String, Object?>{});
    });
  });
}
