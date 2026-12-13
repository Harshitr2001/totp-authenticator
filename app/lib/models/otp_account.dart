import 'dart:math';
import 'dart:typed_data';

import '../totp/base32.dart';
import '../totp/totp.dart';

/// One entry in the authenticator: what a scanned otpauth:// URI describes.
class OtpAccount {
  OtpAccount({
    required this.id,
    required this.issuer,
    required this.account,
    required this.secret,
    this.algorithm = OtpAlgorithm.sha1,
    this.digits = 6,
    this.period = 30,
    int? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch,
       _key = base32Decode(secret);

  final String id;
  final String issuer;
  final String account;

  /// Base32 secret, normalised (upper case, no spaces or padding).
  final String secret;
  final OtpAlgorithm algorithm;
  final int digits;
  final int period;

  /// When this entry was last added or changed (Unix ms, this device's
  /// clock). Backup & sync keeps the newest version of each entry.
  final int updatedAt;
  final Uint8List _key;

  String codeAt(DateTime t) => totp(_key, time: t, algorithm: algorithm, digits: digits, period: period);

  static String newId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static String normaliseSecret(String s) => s.toUpperCase().replaceAll(RegExp(r'[\s=-]'), '');

  /// Parses a Key URI as defined at
  /// https://github.com/google/google-authenticator/wiki/Key-Uri-Format
  /// e.g. otpauth://totp/ACME:alice@acme.com?secret=JBSW...&issuer=ACME
  /// Throws [FormatException] with a user-readable message if it is not usable.
  factory OtpAccount.fromUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'otpauth') {
      throw const FormatException('Not an authenticator QR code (expected otpauth://).');
    }
    if (uri.host != 'totp') {
      throw FormatException('Only time-based (TOTP) codes are supported, got "${uri.host}".');
    }
    final q = uri.queryParameters;

    final secret = normaliseSecret(q['secret'] ?? '');
    if (secret.isEmpty || !isValidBase32(secret)) {
      throw const FormatException('The QR code has a missing or invalid secret.');
    }

    // Label is "Issuer:account" or just "account". Dart leaves the path
    // percent-encoded, so decode it here.
    final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
    final label = Uri.decodeComponent(path);
    String? labelIssuer;
    var account = label;
    final colon = label.indexOf(':');
    if (colon >= 0) {
      labelIssuer = label.substring(0, colon).trim();
      account = label.substring(colon + 1).trim();
    }
    // The issuer parameter wins over the label prefix, per the spec.
    final issuer = (q['issuer']?.trim().isNotEmpty ?? false) ? q['issuer']!.trim() : (labelIssuer ?? '');

    final digits = int.tryParse(q['digits'] ?? '') ?? 6;
    final period = int.tryParse(q['period'] ?? '') ?? 30;
    if (digits < 6 || digits > 8) {
      throw FormatException('Unsupported digit count: $digits.');
    }
    if (period <= 0 || period > 300) {
      throw FormatException('Unsupported period: $period seconds.');
    }

    return OtpAccount(
      id: newId(),
      issuer: issuer,
      account: account,
      secret: secret,
      algorithm: OtpAlgorithm.parse(q['algorithm']),
      digits: digits,
      period: period,
    );
  }

  /// Also the wire format of the backup & sync API (POST /api/app/sync).
  Map<String, dynamic> toJson() => {
    'id': id,
    'issuer': issuer,
    'account': account,
    'secret': secret,
    'algorithm': algorithm.label,
    'digits': digits,
    'period': period,
    'updated_at': updatedAt,
  };

  factory OtpAccount.fromJson(Map<String, dynamic> j) => OtpAccount(
    id: j['id'] as String,
    issuer: j['issuer'] as String? ?? '',
    account: j['account'] as String? ?? '',
    secret: j['secret'] as String,
    algorithm: OtpAlgorithm.parse(j['algorithm'] as String?),
    digits: j['digits'] as int? ?? 6,
    period: j['period'] as int? ?? 30,
    updatedAt: j['updated_at'] as int?,
  );

  /// Same secret, issuer and account means the same entry scanned twice.
  bool sameAs(OtpAccount o) => secret == o.secret && issuer == o.issuer && account == o.account;
}
