import 'package:flutter_test/flutter_test.dart';
import 'package:totp_authenticator/models/otp_account.dart';
import 'package:totp_authenticator/totp/base32.dart';
import 'package:totp_authenticator/totp/totp.dart';

void main() {
  group('RFC 6238 test vectors', () {
    final seeds = {
      OtpAlgorithm.sha1: '12345678901234567890'.codeUnits,
      OtpAlgorithm.sha256: '12345678901234567890123456789012'.codeUnits,
      OtpAlgorithm.sha512: '1234567890123456789012345678901234567890123456789012345678901234'.codeUnits,
    };
    const cases = [
      (59, OtpAlgorithm.sha1, '94287082'),
      (59, OtpAlgorithm.sha256, '46119246'),
      (59, OtpAlgorithm.sha512, '90693936'),
      (1111111109, OtpAlgorithm.sha1, '07081804'),
      (1111111109, OtpAlgorithm.sha256, '68084774'),
      (1111111109, OtpAlgorithm.sha512, '25091201'),
      (1111111111, OtpAlgorithm.sha1, '14050471'),
      (1111111111, OtpAlgorithm.sha256, '67062674'),
      (1111111111, OtpAlgorithm.sha512, '99943326'),
      (1234567890, OtpAlgorithm.sha1, '89005924'),
      (1234567890, OtpAlgorithm.sha256, '91819424'),
      (1234567890, OtpAlgorithm.sha512, '93441116'),
      (2000000000, OtpAlgorithm.sha1, '69279037'),
      (2000000000, OtpAlgorithm.sha256, '90698825'),
      (2000000000, OtpAlgorithm.sha512, '38618901'),
      (20000000000, OtpAlgorithm.sha1, '65353130'),
      (20000000000, OtpAlgorithm.sha256, '77737706'),
      (20000000000, OtpAlgorithm.sha512, '47863826'),
    ];
    for (final (unix, alg, want) in cases) {
      test('${alg.label} @ $unix', () {
        final t = DateTime.fromMillisecondsSinceEpoch(unix * 1000, isUtc: true);
        expect(totp(seeds[alg]!, time: t, algorithm: alg, digits: 8), want);
      });
    }
  });

  test('base32 decodes with spaces, lower case and padding', () {
    expect(String.fromCharCodes(base32Decode('jbsw y3dp ehpk 3pxp')), 'Hello!Þ­¾ï');
    expect(base32Decode('MZXW6==='), 'foo'.codeUnits);
    expect(() => base32Decode('ABC1'), throwsFormatException);
  });

  group('otpauth URI parsing', () {
    test('parses the URI the Go backend generates', () {
      final a = OtpAccount.fromUri(
        'otpauth://totp/TOTP%20Demo:alice@example.com?algorithm=SHA1&digits=6&issuer=TOTP%20Demo&period=30&secret=JBSWY3DPEHPK3PXP',
      );
      expect(a.issuer, 'TOTP Demo');
      expect(a.account, 'alice@example.com');
      expect(a.secret, 'JBSWY3DPEHPK3PXP');
      expect(a.algorithm, OtpAlgorithm.sha1);
      expect(a.digits, 6);
      expect(a.period, 30);
      expect(a.codeAt(DateTime.now()), hasLength(6));
    });

    test('defaults and issuer from label', () {
      final a = OtpAccount.fromUri('otpauth://totp/ACME:bob?secret=jbswy3dpehpk3pxp');
      expect(a.issuer, 'ACME');
      expect(a.account, 'bob');
      expect(a.secret, 'JBSWY3DPEHPK3PXP');
      expect((a.digits, a.period, a.algorithm), (6, 30, OtpAlgorithm.sha1));
    });

    test('rejects non-TOTP and bad secrets', () {
      expect(() => OtpAccount.fromUri('https://example.com'), throwsFormatException);
      expect(() => OtpAccount.fromUri('otpauth://hotp/x?secret=JBSWY3DP&counter=0'), throwsFormatException);
      expect(() => OtpAccount.fromUri('otpauth://totp/x?secret=not-base32!'), throwsFormatException);
      expect(() => OtpAccount.fromUri('otpauth://totp/x'), throwsFormatException);
    });

    test('JSON round trip keeps the same codes', () {
      final a = OtpAccount.fromUri('otpauth://totp/X:y?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=60');
      final b = OtpAccount.fromJson(a.toJson());
      final t = DateTime.utc(2026, 1, 1);
      expect(b.codeAt(t), a.codeAt(t));
      expect(b.sameAs(a), isTrue);
    });
  });
}
