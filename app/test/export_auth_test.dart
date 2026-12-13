import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:totp_authenticator/models/otp_account.dart';
import 'package:totp_authenticator/screens/transfer_screens.dart';
import 'package:totp_authenticator/security/device_auth.dart';
import 'package:totp_authenticator/state/vault.dart';

import 'vault_test.dart' show MemoryStore;

class FakeAuth implements DeviceAuth {
  FakeAuth(this.result);
  final OwnerCheck result;
  int calls = 0;
  @override
  Future<OwnerCheck> confirmOwner(String reason) async {
    calls++;
    return result;
  }
}

Future<FakeAuth> openExportAndTap(WidgetTester tester, OwnerCheck result) async {
  final vault = Vault(
    MemoryStore()
      ..accounts = [OtpAccount(id: OtpAccount.newId(), issuer: 'GitHub', account: 'alice', secret: 'JBSWY3DPEHPK3PXP')],
  );
  await vault.load();
  final auth = FakeAuth(result);
  await tester.pumpWidget(
    MaterialApp(
      home: ExportScreen(vault: vault, auth: auth),
    ),
  );
  await tester.tap(find.widgetWithText(FilledButton, 'Export'));
  await tester.pumpAndSettle();
  return auth;
}

void main() {
  testWidgets('shows QR codes only after the screen lock is confirmed', (tester) async {
    final auth = await openExportAndTap(tester, OwnerCheck.passed);
    expect(auth.calls, 1);
    expect(find.byType(QrImageView), findsOneWidget);
  });

  testWidgets('failed or cancelled check shows no QR codes', (tester) async {
    await openExportAndTap(tester, OwnerCheck.failed);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.textContaining("Couldn't confirm it's you"), findsOneWidget);
  });

  testWidgets('no screen lock: warns, and Cancel shows nothing', (tester) async {
    await openExportAndTap(tester, OwnerCheck.noScreenLock);
    expect(find.text('No screen lock'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
  });

  testWidgets('no screen lock: Export anyway shows the QR codes', (tester) async {
    await openExportAndTap(tester, OwnerCheck.noScreenLock);
    await tester.tap(find.text('Export anyway'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
  });
}
