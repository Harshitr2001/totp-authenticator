import 'dart:typed_data';

const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// Decodes RFC 4648 base32. Spaces, dashes, padding and lower case are
/// tolerated, since people type secrets in by hand.
/// Throws [FormatException] on any other character.
Uint8List base32Decode(String input) {
  final s = input.toUpperCase().replaceAll(RegExp(r'[\s=-]'), '');
  final out = BytesBuilder();
  var buffer = 0;
  var bits = 0;
  for (final ch in s.split('')) {
    final v = _alphabet.indexOf(ch);
    if (v < 0) throw FormatException('Invalid base32 character "$ch"');
    buffer = (buffer << 5) | v;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.addByte((buffer >> bits) & 0xff);
    }
    buffer &= (1 << bits) - 1;
  }
  return out.toBytes();
}

/// True if [input] is non-empty valid base32 (after the same normalisation).
bool isValidBase32(String input) {
  try {
    return base32Decode(input).isNotEmpty;
  } on FormatException {
    return false;
  }
}

/// Encodes bytes as RFC 4648 base32 without padding (how secrets are written
/// in otpauth:// URIs).
String base32Encode(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final b in bytes) {
    buffer = (buffer << 8) | (b & 0xff);
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(_alphabet[(buffer >> bits) & 31]);
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) out.write(_alphabet[(buffer << (5 - bits)) & 31]);
  return out.toString();
}
