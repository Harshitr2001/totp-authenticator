import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

enum OtpAlgorithm {
  sha1('SHA1'),
  sha256('SHA256'),
  sha512('SHA512');

  const OtpAlgorithm(this.label);
  final String label;

  crypto.Hash get hash => switch (this) {
    OtpAlgorithm.sha1 => crypto.sha1,
    OtpAlgorithm.sha256 => crypto.sha256,
    OtpAlgorithm.sha512 => crypto.sha512,
  };

  static OtpAlgorithm parse(String? s) => switch (s?.toUpperCase()) {
    'SHA256' => OtpAlgorithm.sha256,
    'SHA512' => OtpAlgorithm.sha512,
    _ => OtpAlgorithm.sha1,
  };
}

/// RFC 4226 HOTP: the code for a single counter value.
String hotp(List<int> key, int counter, {OtpAlgorithm algorithm = OtpAlgorithm.sha1, int digits = 6}) {
  // 8-byte big-endian counter. Written as two 32-bit halves so it also works
  // where ints are 53-bit (Flutter web).
  final msg = ByteData(8)
    ..setUint32(0, counter ~/ 0x100000000)
    ..setUint32(4, counter % 0x100000000);
  final mac = crypto.Hmac(algorithm.hash, key).convert(msg.buffer.asUint8List()).bytes;

  // Dynamic truncation (RFC 4226 section 5.3).
  final offset = mac.last & 0x0f;
  final bin = ((mac[offset] & 0x7f) << 24) | (mac[offset + 1] << 16) | (mac[offset + 2] << 8) | mac[offset + 3];

  var mod = 1;
  for (var i = 0; i < digits; i++) {
    mod *= 10;
  }
  return (bin % mod).toString().padLeft(digits, '0');
}

/// RFC 6238 TOTP: the code valid at [time] (UTC seconds since epoch).
String totp(
  List<int> key, {
  required DateTime time,
  OtpAlgorithm algorithm = OtpAlgorithm.sha1,
  int digits = 6,
  int period = 30,
}) {
  final step = (time.millisecondsSinceEpoch ~/ 1000) ~/ period;
  return hotp(key, step, algorithm: algorithm, digits: digits);
}

/// Seconds left before the code at [time] rolls over.
int secondsRemaining(DateTime time, int period) => period - (time.millisecondsSinceEpoch ~/ 1000) % period;
