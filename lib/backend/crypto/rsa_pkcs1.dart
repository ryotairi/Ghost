// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

/// One RSA private key, reduced to the three values needed for PKCS#1 v1.5
/// decryption: modulus, public exponent and private exponent.
///
/// The CRT components (p, q, dP, dQ, qInv) are parsed away on purpose; this
/// decoder is used for one-off link decryption, where correctness matters more
/// than the speed the CRT factors would buy.
class RsaPrivateKey {
  const RsaPrivateKey({
    required this.modulus,
    required this.publicExponent,
    required this.privateExponent,
  });

  /// n, big-endian two's-complement-free positive integer.
  final BigInt modulus;

  /// e (usually 65537).
  final BigInt publicExponent;

  /// d.
  final BigInt privateExponent;

  /// Block size in bytes: `ceil(bits(n) / 8)` - 128 for RSA-1024 and 512 for
  /// RSA-4096. Link payloads are split into blocks of exactly this size.
  int get byteLength => (modulus.bitLength + 7) ~/ 8;
}

/// Parses a PEM encoded RSA private key.
///
/// Supports both armour labels:
///  - `-----BEGIN PRIVATE KEY-----` (PKCS#8):
///    `SEQUENCE { version, AlgorithmIdentifier, OCTET STRING -> PKCS#1 }`
///  - `-----BEGIN RSA PRIVATE KEY-----` (PKCS#1 directly):
///    `SEQUENCE { version, n, e, d, p, q, ... }`
///
/// The base64 body tolerates whitespace and missing padding. Anything else
/// (non-RSA structure, other algorithm versions, truncated data, other tags)
/// throws [FormatException].
RsaPrivateKey parseRsaPrivateKeyPem(String pem) {
  const String pkcs8Label = '-----BEGIN PRIVATE KEY-----';
  const String pkcs1Label = '-----BEGIN RSA PRIVATE KEY-----';
  if (pem.contains(pkcs1Label)) {
    final Uint8List der = _decodeTolerantBase64(_pemBody(pem, pkcs1Label));
    return _parsePkcs1Sequence(_rootSequenceView(der));
  }
  if (pem.contains(pkcs8Label)) {
    final Uint8List der = _decodeTolerantBase64(_pemBody(pem, pkcs8Label));
    final Uint8List rootContent = _rootSequenceView(der);
    final List<_Tlv> children = _Der(rootContent).readChildren();
    if (children.length < 3) {
      throw const FormatException('PKCS#8 structure is incomplete');
    }
    if (children[0].tag != _tagInteger) {
      throw const FormatException('PKCS#8 version must be an INTEGER');
    }
    if (_readIntegerContent(_view(rootContent, children[0])) != BigInt.zero) {
      throw const FormatException('unsupported PKCS#8 version');
    }
    if (children[1].tag != _tagSequence) {
      throw const FormatException('PKCS#8 AlgorithmIdentifier missing');
    }
    if (children[2].tag != _tagOctetString) {
      throw const FormatException('PKCS#8 private key OCTET STRING missing');
    }
    final Uint8List pkcs1Der = _view(rootContent, children[2]);
    return _parsePkcs1Sequence(_rootSequenceView(pkcs1Der));
  }
  throw const FormatException('not a PEM RSA private key (missing armour)');
}

/// Decrypts a single PKCS#1 v1.5 type 2 ciphertext block.
///
/// [cipherBlock] is interpreted as an unsigned big-endian integer, must be
/// smaller than the modulus, and is typically exactly [RsaPrivateKey.byteLength]
/// bytes long. The result is `c^d mod n`, re-encoded to exactly
/// [RsaPrivateKey.byteLength] EM bytes, with the layout
/// `0x00 || 0x02 || PS || 0x00 || message`. Any padding violation (EM bytes 0
/// and 1, missing separators, fewer than 8 padding bytes) throws
/// [FormatException], which is how a wrong key is detected.
Uint8List rsaDecryptPkcs1V15(RsaPrivateKey key, Uint8List cipherBlock) {
  if (cipherBlock.isEmpty) {
    throw const FormatException('empty RSA ciphertext block');
  }
  final BigInt cipher = _beBytesToBigInt(cipherBlock);
  if (cipher >= key.modulus) {
    throw const FormatException(
      'RSA ciphertext is not smaller than the modulus',
    );
  }
  final BigInt messageInt = cipher.modPow(key.privateExponent, key.modulus);
  final Uint8List em = _bigIntToFixedBytes(messageInt, key.byteLength);
  if (em.length < 11 || em[0] != 0x00 || em[1] != 0x02) {
    throw const FormatException('bad PKCS#1 v1.5 padding');
  }
  int separator = -1;
  for (var i = 2; i < em.length; i++) {
    if (em[i] == 0x00) {
      separator = i;
      break;
    }
  }
  if (separator < 10) {
    throw const FormatException('bad PKCS#1 v1.5 padding');
  }
  return Uint8List.fromList(em.sublist(separator + 1));
}

/// Decrypts a multi-block PKCS#1 v1.5 payload and concatenates the results.
///
/// This mirrors how Happ and v2RayTun handle payloads that exceed one RSA
/// block: the ciphertext byte string is cut into chunks of exactly
/// [RsaPrivateKey.byteLength] bytes, each chunk is run through
/// [rsaDecryptPkcs1V15] on its own (a fresh random padding per block), and the
/// plaintext fragments are appended in order. The length must be a positive
/// multiple of the block size, otherwise [FormatException] is thrown.
Uint8List rsaDecryptPkcs1V15Blocks(RsaPrivateKey key, Uint8List ciphertext) {
  final int blockSize = key.byteLength;
  if (ciphertext.isEmpty || ciphertext.length % blockSize != 0) {
    throw const FormatException(
      'RSA ciphertext length must be a positive multiple of the block size',
    );
  }
  final BytesBuilder plaintext = BytesBuilder(copy: false);
  for (var offset = 0; offset < ciphertext.length; offset += blockSize) {
    plaintext.add(
      rsaDecryptPkcs1V15(
        key,
        Uint8List.sublistView(ciphertext, offset, offset + blockSize),
      ),
    );
  }
  return plaintext.toBytes();
}

// ---------------------------------------------------------------------------
// ASN.1 DER reading (only what RSA keys need: SEQUENCE / INTEGER / lengths).
// ---------------------------------------------------------------------------

const int _tagInteger = 0x02;
const int _tagOctetString = 0x04;
const int _tagSequence = 0x30;

class _Tlv {
  const _Tlv(this.tag, this.start, this.length);

  final int tag;
  final int start;
  final int length;
}

class _Der {
  _Der(this.bytes);

  final Uint8List bytes;
  int offset = 0;

  List<_Tlv> readChildren() {
    final List<_Tlv> result = <_Tlv>[];
    while (offset < bytes.length) {
      result.add(_readTlv());
    }
    return result;
  }

  _Tlv _readTlv() {
    final int tag = _byte(offset);
    var index = offset + 1;
    final int firstLengthByte = _byte(index);
    index++;
    int length;
    if (firstLengthByte < 0x80) {
      length = firstLengthByte;
    } else {
      final int count = firstLengthByte & 0x7f;
      if (count == 0 || count > 4) {
        throw const FormatException('unsupported DER length form');
      }
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | _byte(index + i);
      }
      index += count;
    }
    if (index + length > bytes.length) {
      throw const FormatException('DER length extends past the end of data');
    }
    final _Tlv result = _Tlv(tag, index, length);
    offset = index + length;
    return result;
  }

  int _byte(int index) {
    if (index < 0 || index >= bytes.length) {
      throw const FormatException('truncated DER data');
    }
    return bytes[index];
  }
}

/// Views the content bytes of the root SEQUENCE of a DER key structure,
/// expecting the leading tag to be an actual SEQUENCE.
Uint8List _rootSequenceView(Uint8List der) {
  final _Tlv root = _Der(der)._readTlv();
  if (root.tag != _tagSequence) {
    throw const FormatException('expected DER SEQUENCE at the start');
  }
  return _view(der, root);
}

Uint8List _view(Uint8List bytes, _Tlv tlv) {
  if (tlv.start + tlv.length > bytes.length) {
    throw const FormatException('truncated DER content');
  }
  return Uint8List.sublistView(bytes, tlv.start, tlv.start + tlv.length);
}

RsaPrivateKey _parsePkcs1Sequence(Uint8List pkcs1Der) {
  final _Der der = _Der(pkcs1Der);
  final List<_Tlv> children = der.readChildren();
  if (children.length < 4) {
    throw const FormatException('PKCS#1 key needs at least 4 INTEGERs');
  }
  final List<String> names = <String>[
    'version',
    'modulus',
    'public exponent',
    'private exponent',
  ];
  for (var i = 0; i < 4; i++) {
    if (children[i].tag != _tagInteger) {
      throw FormatException('PKCS#1 ${names[i]} must be an INTEGER');
    }
  }
  if (_readIntegerContent(_view(pkcs1Der, children[0])) != BigInt.zero) {
    throw const FormatException('unsupported PKCS#1 key version');
  }
  final BigInt modulus = _readIntegerContent(_view(pkcs1Der, children[1]));
  final BigInt publicExponent = _readIntegerContent(
    _view(pkcs1Der, children[2]),
  );
  final BigInt privateExponent = _readIntegerContent(
    _view(pkcs1Der, children[3]),
  );
  if (modulus <= BigInt.one ||
      publicExponent <= BigInt.one ||
      privateExponent <= BigInt.one ||
      publicExponent >= modulus ||
      privateExponent >= modulus) {
    throw const FormatException('PKCS#1 integers are out of range');
  }
  return RsaPrivateKey(
    modulus: modulus,
    publicExponent: publicExponent,
    privateExponent: privateExponent,
  );
}

/// Parses an already-extracted DER INTEGER content (big-endian, two's
/// complement convention - RSA integers must be positive, so a set sign bit
/// is rejected).
BigInt _readIntegerContent(Uint8List content) {
  if (content.isEmpty) {
    throw const FormatException('expected a non-empty DER INTEGER');
  }
  if (content.first & 0x80 != 0) {
    throw const FormatException('unexpected negative DER INTEGER');
  }
  BigInt value = BigInt.zero;
  for (var i = 0; i < content.length; i++) {
    value = (value << 8) | BigInt.from(content[i]);
  }
  return value;
}

// ---------------------------------------------------------------------------
// PEM body extraction and tolerant base64.
// ---------------------------------------------------------------------------

String _pemBody(String pem, String beginMarker) {
  final int begin = pem.indexOf(beginMarker);
  if (begin < 0) {
    throw const FormatException('PEM begin marker not found');
  }
  final int bodyStart = begin + beginMarker.length;
  final int end = pem.indexOf('-----END', bodyStart);
  if (end < 0) {
    throw const FormatException('PEM end marker not found');
  }
  return _stripWhitespace(pem.substring(bodyStart, end));
}

String _stripWhitespace(String input) {
  final StringBuffer buffer = StringBuffer();
  for (final int rune in input.runes) {
    if (rune == 0x20 ||
        rune == 0x09 ||
        rune == 0x0a ||
        rune == 0x0d ||
        rune == 0x0b ||
        rune == 0x0c) {
      continue;
    }
    buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

/// Standard or URL-safe base64, whitespace stripped, missing padding added.
Uint8List _decodeTolerantBase64(String input) {
  String normalized = _stripWhitespace(input).replaceAll('=', '');
  normalized = normalized.replaceAll('-', '+').replaceAll('_', '/');
  final int missing = (4 - normalized.length % 4) % 4;
  return base64.decode(normalized + '=' * missing);
}

// ---------------------------------------------------------------------------
// Byte helpers.
// ---------------------------------------------------------------------------

BigInt _beBytesToBigInt(Uint8List bytes) {
  BigInt value = BigInt.zero;
  for (final int byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  if (value.isNegative || value.bitLength > length * 8) {
    throw const FormatException('integer does not fit the requested width');
  }
  final Uint8List result = Uint8List(length);
  BigInt remaining = value;
  for (var i = length - 1; i >= 0; i--) {
    result[i] = (remaining & BigInt.from(0xff)).toInt();
    remaining >>= 8;
  }
  return result;
}
