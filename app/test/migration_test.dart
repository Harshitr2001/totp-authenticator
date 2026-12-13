import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:totp_authenticator/models/otp_account.dart';
import 'package:totp_authenticator/totp/base32.dart';
import 'package:totp_authenticator/totp/totp.dart';
import 'package:totp_authenticator/transfer/migration.dart';

OtpAccount acct(int i, {OtpAlgorithm alg = OtpAlgorithm.sha1, int digits = 6, int period = 30}) => OtpAccount(
  id: OtpAccount.newId(),
  issuer: 'Issuer $i',
  account: 'user$i@example.com',
  secret: base32Encode(List.generate(20, (j) => (i * 31 + j) & 0xff)),
  algorithm: alg,
  digits: digits,
  period: period,
);

void main() {
  test('base32 encode/decode round-trip', () {
    expect(base32Encode('Hello!\xde\xad\xbe\xef'.codeUnits), 'JBSWY3DPEHPK3PXP');
    for (var n = 0; n < 40; n++) {
      final bytes = List.generate(n, (i) => (i * 37 + 11) & 0xff);
      expect(base32Decode(base32Encode(bytes)), bytes);
    }
  });

  test('decodes a Google Authenticator export (negative batch id, label prefix)', () {
    const uri =
        'otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZSABKAEwAhABGAEgACjr4JKK%2Bv%2F%2F%2F%2F8B';
    final b = decodeMigration(uri);
    expect(b.batchSize, 1);
    expect(b.batchIndex, 0);
    expect(b.batchId, isNegative);
    final a = b.accounts.single;
    expect(a.issuer, 'Example');
    expect(a.account, 'alice@google.com');
    expect(a.secret, 'JBSWY3DPEHPK3PXP');
    expect(a.algorithm, OtpAlgorithm.sha1);
    expect(a.digits, 6);
  });

  test('export round-trips and splits into batches of 10', () {
    final accounts = [for (var i = 0; i < 23; i++) acct(i, alg: OtpAlgorithm.values[i % 3], digits: i.isEven ? 6 : 8)];
    final codes = encodeMigration(accounts, random: Random(1));
    expect(codes, hasLength(3));
    final batches = codes.map(decodeMigration).toList();
    expect(batches.map((b) => b.batchIndex), [0, 1, 2]);
    expect(batches.every((b) => b.batchSize == 3 && b.batchId == batches.first.batchId), isTrue);

    final back = batches.expand((b) => b.accounts).toList();
    expect(back, hasLength(23));
    final now = DateTime.utc(2026, 12, 14, 12);
    for (var i = 0; i < 23; i++) {
      expect(back[i].sameAs(accounts[i]), isTrue, reason: 'account $i');
      expect(back[i].algorithm, accounts[i].algorithm);
      expect(back[i].digits, accounts[i].digits);
      expect(back[i].codeAt(now), accounts[i].codeAt(now));
      expect(back[i].id, isNot(accounts[i].id)); // fresh ids on the new phone
    }
  });

  test('only 30 s, 6/8 digit accounts can be exported', () {
    expect(canExport(acct(1)), isTrue);
    expect(canExport(acct(1, digits: 8)), isTrue);
    expect(canExport(acct(1, digits: 7)), isFalse);
    expect(canExport(acct(1, period: 60)), isFalse);
  });

  test('rejects things that are not transfer codes', () {
    for (final bad in [
      'otpauth://totp/X?secret=JBSWY3DPEHPK3PXP',
      'otpauth-migration://offline',
      'otpauth-migration://offline?data=%%%',
      'otpauth-migration://offline?data=CjEKCkhl', // truncated
    ]) {
      expect(() => decodeMigration(bad), throwsFormatException, reason: bad);
    }
  });
}
