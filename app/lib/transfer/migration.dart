import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../models/otp_account.dart';
import '../totp/base32.dart';
import '../totp/totp.dart';

/// Account transfer in Google Authenticator's format, so this app can move
/// accounts to and from another phone running this app or Google
/// Authenticator itself:
///
/// ```text
/// otpauth-migration://offline?data=<base64 of a MigrationPayload protobuf>
///
/// message MigrationPayload {
///   repeated OtpParameters otp_parameters = 1;
///   int32 version = 2; int32 batch_size = 3; int32 batch_index = 4; int32 batch_id = 5;
/// }
/// message OtpParameters {
///   bytes secret = 1; string name = 2; string issuer = 3;
///   Algorithm algorithm = 4;   // 1 SHA1, 2 SHA256, 3 SHA512
///   DigitCount digits = 5;     // 1 six, 2 eight
///   OtpType type = 6;          // 1 HOTP, 2 TOTP
///   int64 counter = 7;
/// }
/// ```
///
/// Many accounts are split across several QR codes (a "batch"); all codes of
/// one export share a batch id.

const migrationScheme = 'otpauth-migration';

/// Accounts per QR code. Google Authenticator uses 10, which keeps each code
/// small enough to scan easily from another phone's screen.
const accountsPerQr = 10;

/// The format has no period field (always 30 s) and only 6 or 8 digits.
bool canExport(OtpAccount a) => a.period == 30 && (a.digits == 6 || a.digits == 8);

/// One scanned transfer QR code.
class MigrationBatch {
  MigrationBatch({
    required this.accounts,
    required this.batchId,
    required this.batchIndex,
    required this.batchSize,
    required this.skipped,
  });

  final List<OtpAccount> accounts;
  final int batchId;
  final int batchIndex;
  final int batchSize;

  /// Entries in the code that this app can't use (counter-based HOTP).
  final int skipped;
}

/// Builds the QR payloads for exporting [accounts], [accountsPerQr] per code.
/// Callers should drop accounts failing [canExport] first.
List<String> encodeMigration(List<OtpAccount> accounts, {Random? random}) {
  assert(accounts.every(canExport));
  final batchId = (random ?? Random.secure()).nextInt(1 << 31);
  final chunks = <List<OtpAccount>>[
    for (var i = 0; i < accounts.length; i += accountsPerQr)
      accounts.sublist(i, min(i + accountsPerQr, accounts.length)),
  ];
  return [
    for (var i = 0; i < chunks.length; i++)
      '$migrationScheme://offline?data=${Uri.encodeQueryComponent(base64Encode(_payload(chunks[i], chunks.length, i, batchId)))}',
  ];
}

Uint8List _payload(List<OtpAccount> accounts, int batchSize, int batchIndex, int batchId) {
  final w = _ProtoWriter();
  for (final a in accounts) {
    final p = _ProtoWriter()
      ..bytes(1, base32Decode(a.secret))
      ..string(2, a.account)
      ..string(3, a.issuer)
      ..varint(4, switch (a.algorithm) {
        OtpAlgorithm.sha1 => 1,
        OtpAlgorithm.sha256 => 2,
        OtpAlgorithm.sha512 => 3,
      })
      ..varint(5, a.digits == 8 ? 2 : 1)
      ..varint(6, 2); // TOTP
    w.bytes(1, p.toBytes());
  }
  w
    ..varint(2, 1) // version
    ..varint(3, batchSize)
    ..varint(4, batchIndex)
    ..varint(5, batchId);
  return w.toBytes();
}

/// Parses one transfer QR code. Throws [FormatException] with a message for
/// the user if it isn't one, or is damaged.
MigrationBatch decodeMigration(String raw) {
  final s = raw.trim();
  if (!s.startsWith('$migrationScheme://')) {
    throw const FormatException('Not an account transfer QR code.');
  }
  // Read data= by hand: Uri.queryParameters turns '+' into a space, which
  // would corrupt base64 from exporters that don't percent-encode it.
  final query = s.contains('?') ? s.substring(s.indexOf('?') + 1) : '';
  final data = query.split('&').firstWhere((p) => p.startsWith('data='), orElse: () => '').replaceFirst('data=', '');
  if (data.isEmpty) throw const FormatException('The transfer QR code has no data.');

  final Uint8List bytes;
  try {
    var b64 = Uri.decodeComponent(data).replaceAll('-', '+').replaceAll('_', '/').replaceAll(' ', '+');
    b64 = b64.padRight((b64.length + 3) ~/ 4 * 4, '=');
    bytes = base64Decode(b64);
  } catch (_) {
    throw const FormatException('The transfer QR code is damaged.');
  }

  try {
    final accounts = <OtpAccount>[];
    var skipped = 0, batchSize = 1, batchIndex = 0, batchId = 0;
    final r = _ProtoReader(bytes);
    while (!r.done) {
      final (field, wire) = r.tag();
      switch ((field, wire)) {
        case (1, 2):
          final a = _account(r.lengthDelimited());
          a == null ? skipped++ : accounts.add(a);
        case (3, 0):
          batchSize = r.varint();
        case (4, 0):
          batchIndex = r.varint();
        case (5, 0):
          batchId = r.varint().toSigned(32);
        default:
          r.skip(wire);
      }
    }
    if (batchSize < 1 || batchIndex < 0 || batchIndex >= batchSize) {
      throw const FormatException('bad batch numbers');
    }
    return MigrationBatch(
      accounts: accounts,
      batchId: batchId,
      batchIndex: batchIndex,
      batchSize: batchSize,
      skipped: skipped,
    );
  } on RangeError {
    throw const FormatException('The transfer QR code is damaged.');
  } on FormatException {
    throw const FormatException('The transfer QR code is damaged.');
  }
}

/// One OtpParameters message, or null for an entry this app can't use.
OtpAccount? _account(Uint8List bytes) {
  Uint8List secret = Uint8List(0);
  var name = '', issuer = '';
  var algorithm = OtpAlgorithm.sha1;
  var digits = 6;
  var type = 2;
  final r = _ProtoReader(bytes);
  while (!r.done) {
    final (field, wire) = r.tag();
    switch ((field, wire)) {
      case (1, 2):
        secret = r.lengthDelimited();
      case (2, 2):
        name = utf8.decode(r.lengthDelimited());
      case (3, 2):
        issuer = utf8.decode(r.lengthDelimited());
      case (4, 0):
        algorithm = switch (r.varint()) {
          2 => OtpAlgorithm.sha256,
          3 => OtpAlgorithm.sha512,
          _ => OtpAlgorithm.sha1,
        };
      case (5, 0):
        digits = r.varint() == 2 ? 8 : 6;
      case (6, 0):
        type = r.varint();
      default:
        r.skip(wire);
    }
  }
  if (type == 1 || secret.isEmpty) return null; // HOTP isn't supported
  // Some exporters put the full "Issuer:account" label in name.
  var account = name.trim();
  final colon = account.indexOf(':');
  if (colon >= 0) {
    final prefix = account.substring(0, colon).trim();
    if (issuer.isEmpty || prefix == issuer) {
      issuer = issuer.isEmpty ? prefix : issuer;
      account = account.substring(colon + 1).trim();
    }
  }
  return OtpAccount(
    id: OtpAccount.newId(),
    issuer: issuer.trim(),
    account: account,
    secret: base32Encode(secret),
    algorithm: algorithm,
    digits: digits,
  );
}

class _ProtoWriter {
  final _b = BytesBuilder();

  void _raw(int v) {
    while (v >= 0x80) {
      _b.addByte((v & 0x7f) | 0x80);
      v >>= 7;
    }
    _b.addByte(v);
  }

  void varint(int field, int v) {
    _raw(field << 3);
    _raw(v);
  }

  void bytes(int field, List<int> v) {
    _raw(field << 3 | 2);
    _raw(v.length);
    _b.add(v);
  }

  void string(int field, String v) => bytes(field, utf8.encode(v));

  Uint8List toBytes() => _b.toBytes();
}

class _ProtoReader {
  _ProtoReader(this._b);
  final Uint8List _b;
  int _i = 0;

  bool get done => _i >= _b.length;

  int varint() {
    var result = 0;
    for (var shift = 0; shift < 64; shift += 7) {
      final byte = _b[_i++];
      result |= (byte & 0x7f) << shift;
      if (byte < 0x80) return result;
    }
    throw const FormatException('varint too long');
  }

  (int, int) tag() {
    final t = varint();
    return (t >> 3, t & 7);
  }

  Uint8List lengthDelimited() {
    final n = varint();
    if (n < 0 || _i + n > _b.length) throw const FormatException('truncated');
    final out = Uint8List.sublistView(_b, _i, _i + n);
    _i += n;
    return out;
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        _i += 8;
      case 2:
        lengthDelimited();
      case 5:
        _i += 4;
      default:
        throw FormatException('unsupported wire type $wire');
    }
    if (_i > _b.length) throw const FormatException('truncated');
  }
}
