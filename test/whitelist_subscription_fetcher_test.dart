// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Tests for the whitelist-mode subscription fetcher
// (lib/backend/whitelist_subscription_fetcher.dart), with a scripted
// http.MockClient ONLY - no real network, no Yandex, no Ghost server, no
// upstream fetch.
//
// Coverage: the single outgoing request is the Yandex Translate wrapper
// (translate.yandex.ru/translate, lang ru-en) whose `url` query decodes to
// the inner https://ghoststats.shareroute.org/gh request with even-length
// hex a/b/h; opening all three with the TEST server key pair recovers the
// resolved upstream URL (including crypt-link resolution), the exact
// identity/device header map in `h` (crypt-link UA swapping included) and
// the client RAW public key in `b`; the outer request carries no
// HWID/device headers and no plaintext upstream URL; the response is a
// sealed hex envelope (sealed with this Dart helper to exactly the `b`
// key) whose body, profile-title, announce, subscription-userinfo, portal
// and support metadata round-trip exactly; literal content needs no HTTP
// at all; outer non-2xx, encrypted upstream non-2xx, malformed/non-hex/
// HTML response bodies and tampered ciphertexts all throw; a
// caller-provided client stays open.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/subscription_fetcher.dart';
import 'package:ghost_proxy/backend/crypt_links.dart';
import 'package:ghost_proxy/backend/ghost_subscription_crypto.dart';
import 'package:ghost_proxy/backend/whitelist_subscription_fetcher.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const Map<String, String> _identityHeaders = <String, String>{
  'User-Agent': 'Ghost/9.9.9',
  'X-HWID': 'hwid-abc',
  'X-Device-Model': 'TestPhone',
  'X-Device-OS': 'Android',
  'x-ver-os': '14',
};

const String _upstreamUrl = 'https://upstream.example/sub';

/// The metadata headers the (simulated upstream) response carries inside
/// the envelope, mirroring the server's captured metadata headers.
const Map<String, String> _responseMetadata = <String, String>{
  'profile-title': 'Meta Provider',
  'announce': 'Happ the best!',
  'subscription-userinfo':
      'upload=10; download=20; total=100; expire=1700000000',
  'profile-web-page-url': 'https://portal.example',
  'support-url': 'https://support.example',
};

const String _responseBody = '{"outbounds":[],"route":{"final":"proxy"}}';

/// One recorded outer request as the MockClient saw it.
class RecordedRequest {
  const RecordedRequest(this.uri, this.headers);

  final Uri uri;
  final Map<String, String> headers;
}

/// Wrapper http.Client recording close() so a caller-provided client's
/// lifecycle can be asserted.
class _CloseRecordingClient extends http.BaseClient {
  _CloseRecordingClient(this.inner);

  final http.Client inner;
  int closeCalls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);

  @override
  void close() {
    closeCalls++;
    super.close();
  }
}

/// The TEST server key pair standing in for the sibling Ghost server
/// (generated fresh for this suite; NEVER production material).
class TestServerKey {
  TestServerKey._(this.keyPair, this.raw);

  final SimpleKeyPair keyPair;

  /// RAW 32-byte X25519 public key.
  final Uint8List raw;

  /// Standard base64 of [raw] (the shape of the production constant).
  String get rawBase64 => base64.encode(raw);

  /// Opens one hex sealed box the way the server would (server private
  /// key over a wire value).
  Future<Uint8List> openHex(String hex) => openGhostBoxHex(hex, keyPair);
}

/// Options for the scripted mock transport.
class Script {
  const Script({
    this.outerStatus,
    this.body,
    this.wrapInPre = false,
    this.envelopeStatus,
    this.envelopeHeaders = _responseMetadata,
    this.envelopeBody = _responseBody,
    this.tamper = false,
    this.expectNetwork = true,
  });

  /// Outer HTTP status (null => 200).
  final int? outerStatus;

  /// Raw outer body override (e.g. an HTML page); the normal path is the
  /// sealed hex envelope.
  final String? body;

  /// When true (and [body] is null) the mock wraps the sealed hex
  /// envelope in a Yandex-style HTML page
  /// `<html>...<pre>\n  HEX \n</pre>...</html>` to exercise the `<pre>`
  /// extraction path; the default stays the raw hex body.
  final bool wrapInPre;

  /// Upstream status inside the encrypted envelope.
  final int? envelopeStatus;
  final Map<String, String> envelopeHeaders;
  final String envelopeBody;
  final bool tamper;
  final bool expectNetwork;
}

/// Everything one test needs: the generated TEST server key pair, the
/// recorded outer request, the decoded inner query values and the
/// recovered client response key.
class Harness {
  Harness._(this.server);

  final TestServerKey server;

  RecordedRequest? request;
  Uri? inner;
  String? aHex;
  String? bHex;
  String? hHex;
  Uint8List? clientResponseKey;

  Future<SubscriptionFetchResult> fetch({
    String input = _upstreamUrl,
    Map<String, String>? headers = _identityHeaders,
    required Script script,
  }) {
    return fetchWhitelistSubscriptionInput(
      input,
      identityHeaders: headers ?? _identityHeaders,
      client: _client(script),
      serverPublicKeyBase64: server.rawBase64,
    );
  }

  http.Client _client(Script script) {
    assert(
      script.expectNetwork,
      'a network-never test asserts with fetchNever',
    );
    return MockClient((http.Request request) async {
      assert(request.method == 'GET');
      final Uri outer = request.url;
      this.request = RecordedRequest(
        outer,
        Map<String, String>.from(request.headers),
      );
      final Uri inner = Uri.parse(outer.queryParameters['url']!);
      this.inner = inner;
      aHex = inner.queryParameters['a'];
      bHex = inner.queryParameters['b'];
      hHex = inner.queryParameters['h'];
      // The server opens `b` to learn the client response key.
      clientResponseKey = await server.openHex(bHex!);

      final int status = script.outerStatus ?? 200;
      if (status != 200) {
        return http.Response('rejected', status);
      }
      if (script.body != null) {
        return http.Response(script.body!, 200);
      }
      String hex = await sealGhostBoxHex(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'status': script.envelopeStatus ?? 200,
            'body': script.envelopeBody,
            'headers': script.envelopeHeaders,
          }),
        ),
        importGhostRawPublicKey(clientResponseKey!),
      );
      if (script.tamper) {
        // Flip one hex nibble well past the 44-byte header (inside the
        // ciphertext), corrupting the MAC.
        final StringBuffer flipped = StringBuffer();
        if (hex.codeUnitAt(hex.length - 33) == 0x66) {
          flipped.write(hex.substring(0, hex.length - 33));
          flipped.write('e');
          flipped.write(hex.substring(hex.length - 32));
        } else {
          flipped.write(hex.substring(0, hex.length - 33));
          flipped.write('f');
          flipped.write(hex.substring(hex.length - 32));
        }
        hex = flipped.toString();
      }
      if (script.wrapInPre) {
        return http.Response(
          '<html><body><div>Yandex translated page</div>'
          '<pre>\n  $hex \n</pre><div>footer</div></body></html>',
          200,
        );
      }
      return http.Response(hex, 200);
    });
  }

  /// A client that FAILS the test if the fetcher ever performs HTTP.
  static http.Client neverClient() {
    return MockClient(
      (http.Request request) async => fail('must never hit the network'),
    );
  }
}

Future<Harness> makeHarness() async {
  final GhostRequestKeyPair pair = await generateGhostRequestKeyPair();
  return Harness._(
    TestServerKey._(pair.keyPair, ghostRawPublicKeyOf(pair.publicKey)),
  );
}

/// Builds a deterministic FORGED sealed-hex response the way an attacker can
/// WITHOUT the client's private key: the 32-byte all-zero (RFC 7748
/// low-order) ephemeral public key yields an all-zero X25519 shared secret
/// for every recipient, so the attacker derives the same HKDF-SHA256 key
/// and ChaCha20-Poly1305 seals any plaintext. Fixed nonce; no randomness.
Future<String> forgeAllZeroSharedSecretEnvelopeHex(String plaintext) async {
  final SecretKey key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32)
      .deriveKey(
        secretKey: SecretKey(List<int>.filled(32, 0)),
        nonce: const <int>[],
        info: utf8.encode(ghostSubscriptionHkdfInfo),
      );
  final SecretBox box = await Chacha20.poly1305Aead().encrypt(
    utf8.encode(plaintext),
    secretKey: key,
    nonce: Uint8List.fromList(List<int>.generate(12, (int index) => index)),
    aad: const <int>[],
  );
  return bytesToLowercaseHex(<int>[
    ...Uint8List(32), // all-zero low-order ephemeral public key
    ...box.nonce,
    ...box.cipherText,
    ...box.mac.bytes,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Harness harness;

  setUpAll(() async {
    harness = await makeHarness();
  });

  setUp(() async {
    await makeHarnessReset(harness);
  });

  group('extractGhostCiphertext', () {
    // 160 hex characters = 80 decoded bytes: comfortably past the 60-byte
    // sealed-box minimum.
    final String hex = '0123456789abcdef' * 10;

    test('plain hex passes through (trimmed) as-is', () {
      expect(extractGhostCiphertext('  $hex\n'), hex);
    });

    test('hex inside a <pre> is extracted from surrounding HTML', () {
      expect(
        extractGhostCiphertext(
          '<html><body><p>Translated title</p>'
          '<pre>$hex</pre>'
          '<p>footer</p></body></html>',
        ),
        hex,
      );
    });

    test('hex wrapped across lines and spaces inside <pre> is stripped', () {
      expect(
        extractGhostCiphertext(
          '<pre>\n  ${hex.substring(0, 80)} \n  ${hex.substring(80)} \n</pre>',
        ),
        hex,
      );
    });

    test('<PRE class="x"> matches case-insensitively (uppercase hex)', () {
      expect(
        extractGhostCiphertext('<PRE class="x">${hex.toUpperCase()}</PRE>'),
        hex.toUpperCase(),
      );
    });

    test('a junk-text <pre> never wins; a later qualifying <pre> does', () {
      expect(
        extractGhostCiphertext(
          '<html><pre>Yandex page furniture, not hex</pre>'
          '<pre>aabbccdd</pre>' // valid hex, but under 60 bytes
          '<pre>$hex</pre></html>',
        ),
        hex,
      );
    });

    test('a plain-hex <pre> at exactly the 60-byte minimum wins', () {
      final String minimumHex = 'ab' * 60; // 120 chars = 60 bytes
      expect(extractGhostCiphertext('<pre>\n$minimumHex\n</pre>'), minimumHex);
    });

    test('an HTML page with no <pre> throws', () {
      expect(
        () => extractGhostCiphertext(
          '<html><body><div>translated page</div>0123abcd</body></html>',
        ),
        throwsFormatException,
      );
    });

    test('a <pre> containing non-hex throws', () {
      expect(
        () => extractGhostCiphertext(
          '<html><pre>not the ciphertext at all</pre></html>',
        ),
        throwsFormatException,
      );
    });

    test('a <pre> with hex shorter than 60 decoded bytes throws', () {
      expect(
        () => extractGhostCiphertext('<html><pre>${'ab' * 59}</pre></html>'),
        throwsFormatException,
      );
    });

    test('multiple short hex-fragment <pre> blocks never win', () {
      expect(
        () => extractGhostCiphertext(
          '<html><pre>aabbccdd</pre><pre>0123</pre>'
          '<pre>deadbeef</pre></html>',
        ),
        throwsFormatException,
      );
    });

    test('a body that is neither plain hex nor <pre>-wrapped throws', () {
      expect(
        () => extractGhostCiphertext('rejected for unknown reasons'),
        throwsFormatException,
      );
    });
  });

  group('outer Yandex request shape', () {
    test('the outgoing request is the Yandex Translate wrapper', () async {
      await harness.fetch(script: const Script());

      final Uri outer = harness.request!.uri;
      expect(outer.scheme, 'https');
      expect(outer.host, 'translate.yandex.ru');
      expect(outer.path, '/translate');
      expect(outer.queryParameters['lang'], 'ru-en');

      final Uri inner = harness.inner!;
      expect(inner.scheme, 'https');
      expect(inner.host, 'ghoststats.shareroute.org');
      expect(inner.path, '/gh');

      // No plaintext upstream URL anywhere in the outer request.
      expect(outer.toString(), isNot(contains('upstream.example')));
      expect(outer.query, isNot(contains('upstream')));
      // ... while a/b/h are all even-length hex.
      for (final String? value in <String?>[
        harness.aHex,
        harness.bHex,
        harness.hHex,
      ]) {
        expect(value, matches(RegExp(r'^[0-9a-fA-F]+$')));
        expect(value!.length.remainder(2), 0);
      }
    });

    test('the outer request carries only Accept: text/plain', () async {
      await harness.fetch(script: const Script());
      final Map<String, String> sent = harness.request!.headers;
      for (final String key in sent.keys) {
        expect(
          key.toLowerCase(),
          isNot(anyOf('x-hwid', 'x-device-model', 'x-device-os', 'x-ver-os')),
        );
      }
      // The header map keeps the package's own casing ('Accept'); verify
      // case-insensitively that exactly one header was sent.
      final String acceptValue = sent.entries
          .firstWhere(
            (MapEntry<String, String> entry) =>
                entry.key.toLowerCase() == 'accept',
          )
          .value;
      expect(acceptValue, 'text/plain');
      expect(sent, hasLength(1));
      // No HWID value leak either.
      for (final String value in sent.values) {
        expect(value, isNot(contains('hwid-abc')));
      }
    });
  });

  group('inner request decryption', () {
    test('a is the resolved upstream URL', () async {
      await harness.fetch(script: const Script());
      expect(
        utf8.decode(await harness.server.openHex(harness.aHex!)),
        _upstreamUrl,
      );
    });

    test('h is the exact final resolved header map', () async {
      await harness.fetch(script: const Script());
      final Map<String, dynamic> decrypted = jsonDecode(
        utf8.decode(await harness.server.openHex(harness.hHex!)),
      ) as Map<String, dynamic>;
      expect(Map<String, String>.from(decrypted), _identityHeaders);
      // And the values never ride the outer request in plaintext.
      final String outerText = harness.request!.uri.toString();
      expect(outerText, isNot(contains('hwid-abc')));
      expect(outerText, isNot(contains('TestPhone')));
    });

    test('b is exactly the 32-byte client response public key', () async {
      await harness.fetch(script: const Script());
      final Uint8List clientKey = harness.clientResponseKey!;
      expect(clientKey, hasLength(32));
      // The response the client could open was sealed to EXACTLY this
      // key (proven by the successful metadata round-trip below; a key
      // mismatch fails authentication inside the fetcher).
      final String probe = await sealGhostBoxHex(
        utf8.encode('probe'),
        importGhostRawPublicKey(clientKey),
      );
      // 32-byte ephemeral header + 12-byte nonce + 5 bytes + 16-byte tag.
      expect(probe.length, (32 + 12 + 5 + 16) * 2);
    });

    test(
      'a happ crypt-link wrapper resolves and swaps the User-Agent',
      () async {
        final String wrapped =
            'happ://add/${base64.encode(utf8.encode(_upstreamUrl))}';
        await harness.fetch(input: wrapped, script: const Script());
        // `a` carries the DECRYPTED (resolved) URL, not the wrapper.
        expect(
          utf8.decode(await harness.server.openHex(harness.aHex!)),
          _upstreamUrl,
        );
        // The header map inside `h` carries the Happ client UA instead of
        // the identity one; every other identity header is untouched.
        final Map<String, dynamic> decrypted = jsonDecode(
          utf8.decode(await harness.server.openHex(harness.hHex!)),
        ) as Map<String, dynamic>;
        expect(decrypted['User-Agent'], happUserAgent);
        expect(decrypted['X-HWID'], _identityHeaders['X-HWID']);
        expect(decrypted['X-Device-Model'], _identityHeaders['X-Device-Model']);
        expect(decrypted['X-Device-OS'], _identityHeaders['X-Device-OS']);
        expect(decrypted['x-ver-os'], _identityHeaders['x-ver-os']);
      },
    );
  });

  group('response opening', () {
    test(
      'the sealed envelope round-trips body and every metadata header',
      () async {
        final SubscriptionFetchResult result = await harness.fetch(
          script: const Script(),
        );
        expect(result.body, _responseBody);
        expect(result.info.title, 'Meta Provider');
        expect(result.info.announce, 'Happ the best!');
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
        expect(harness.clientResponseKey, hasLength(32));
      },
    );

    test(
      'a Yandex <pre>-wrapped HTML body still round-trips the envelope',
      () async {
        // The mock answers with the full translated page whose <pre>
        // holds the sealed hex envelope: the full pipeline (plain-hex
        // fast path skipped, regex <pre> extraction, whitespace
        // stripping, strict validation) must return the envelope with
        // its metadata.
        final SubscriptionFetchResult result = await harness.fetch(
          script: const Script(wrapInPre: true),
        );
        expect(result.body, _responseBody);
        expect(result.info.title, 'Meta Provider');
        expect(result.info.announce, 'Happ the best!');
        expect(result.info.upload, 10);
        expect(result.info.download, 20);
        expect(result.info.total, 100);
        expect(result.info.portalUrl, 'https://portal.example');
        expect(result.info.supportUrl, 'https://support.example');
      },
    );

    test('body directives fill missing header metadata', () async {
      final SubscriptionFetchResult result = await harness.fetch(
        script: const Script(
          envelopeHeaders: <String, String>{},
          envelopeBody:
              '#profile-title: Body Title\n#announce: Body announce\nvless://x',
        ),
      );
      expect(
        result.body,
        '#profile-title: Body Title\n#announce: Body announce\nvless://x',
      );
      expect(result.info.title, 'Body Title');
      expect(result.info.announce, 'Body announce');
    });
  });

  group('literal payloads', () {
    test('literal content is returned without any HTTP request', () async {
      const String payload =
          '#announce: base64:SGFwcCB0aGUgYmVzdCE=\n'
          'vless://uuid@host:443?type=tcp#node';
      final SubscriptionFetchResult result =
          await fetchWhitelistSubscriptionInput(
            'happ://add/${base64.encode(utf8.encode(payload))}',
            identityHeaders: _identityHeaders,
            client: Harness.neverClient(),
            serverPublicKeyBase64: harness.server.rawBase64,
          );
      expect(result.body, payload);
      // The body directive still describes the subscription; no fetch
      // happened so no envelope metadata exists.
      expect(result.info.announce, 'Happ the best!');
      expect(result.info.title, isNull);
      expect(harness.request, isNull);
    });
  });

  group('failure handling', () {
    test('an outer non-2xx throws Exception(HTTP <status>)', () async {
      try {
        await harness.fetch(script: const Script(outerStatus: 404));
        fail('expected the outer non-2xx to throw');
      } on Exception catch (error) {
        expect(error.toString(), 'Exception: HTTP 404');
      }
    });

    test(
      'an encrypted upstream non-2xx throws Exception(HTTP <status>)',
      () async {
        // The server itself answers 200; the upstream status travels INSIDE
        // the envelope.
        try {
          await harness.fetch(script: const Script(envelopeStatus: 403));
          fail('expected the envelope non-2xx to throw');
        } on Exception catch (error) {
          expect(error.toString(), 'Exception: HTTP 403');
        }
      },
    );

    test('a non-hex / HTML response body throws', () async {
      await expectLater(
        harness.fetch(
          script: const Script(
            body:
                '<html><body><div>translated page</div>0123abcd</body></html>',
          ),
        ),
        throwsFormatException,
      );
    });

    test('an odd-length hex response body throws', () async {
      await expectLater(
        harness.fetch(script: Script(body: 'a' * 121)),
        throwsFormatException,
      );
    });

    test('a tampered response body fails authentication', () async {
      await expectLater(
        harness.fetch(script: const Script(tamper: true)),
        throwsFormatException,
      );
    });

    test(
      'an all-zero shared-secret forged envelope is rejected, never returned',
      () async {
        // The attacker cannot read `b`, but does not need to: sealing to a
        // zero ephemeral X25519 public key reproduces the all-zero shared
        // secret under ANY client private key. The plaintext is a fully
        // valid envelope, so only the shared-secret guard can stop it.
        const String marker = 'whitelist-forgery-attacker-marker';
        final String forgedHex = await forgeAllZeroSharedSecretEnvelopeHex(
          jsonEncode(<String, Object?>{
            'status': 200,
            'body': marker,
            'headers': <String, String>{},
          }),
        );
        SubscriptionFetchResult? forgedResult;
        Object? thrown;
        try {
          forgedResult = await harness.fetch(script: Script(body: forgedHex));
        } catch (error) {
          thrown = error;
        }
        expect(thrown, isA<FormatException>());
        expect(forgedResult, isNull);
        expect(forgedResult?.body ?? '', isNot(contains(marker)));
        expect(forgedResult?.info.title ?? '', isNot(contains(marker)));
      },
    );
  });

  group('client lifecycle', () {
    test('a caller-provided client stays open', () async {
      final _CloseRecordingClient wrapper = _CloseRecordingClient(
        harness._client(const Script()),
      );
      await fetchWhitelistSubscriptionInput(
        _upstreamUrl,
        identityHeaders: _identityHeaders,
        client: wrapper,
        serverPublicKeyBase64: harness.server.rawBase64,
      );
      expect(wrapper.closeCalls, 0);
    });
  });
}

/// Resets the recorded artifacts between tests.
Future<void> makeHarnessReset(Harness harness) async {
  harness.request = null;
  harness.inner = null;
  harness.aHex = harness.bHex = harness.hHex = null;
  harness.clientResponseKey = null;
}
