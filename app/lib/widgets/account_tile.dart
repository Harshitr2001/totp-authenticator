import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/otp_account.dart';
import '../totp/totp.dart';

/// One row: issuer, account, the current code and a countdown ring.
/// [now] is passed in from the parent's 1-second ticker.
class AccountTile extends StatelessWidget {
  const AccountTile({super.key, required this.account, required this.now, required this.onDelete});

  final OtpAccount account;
  final DateTime now;
  final VoidCallback onDelete;

  String _format(String code) {
    // 123 456 / 1234 5678, like Google Authenticator.
    final half = code.length ~/ 2;
    return '${code.substring(0, half)} ${code.substring(half)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = account.codeAt(now);
    final remaining = secondsRemaining(now, account.period);
    final expiring = remaining <= 5;
    final title = account.issuer.isNotEmpty ? account.issuer : account.account;
    final subtitle = account.issuer.isNotEmpty ? account.account : null;

    return InkWell(
      onTap: () {
        Clipboard.setData(ClipboardData(text: code));
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Code copied'), duration: Duration(seconds: 1)));
      },
      onLongPress: onDelete,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    subtitle == null ? title : '$title ($subtitle)',
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _format(code),
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w500,
                      color: expiring ? theme.colorScheme.error : theme.colorScheme.primary,
                      letterSpacing: 2,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 32,
              height: 32,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CircularProgressIndicator(
                    value: remaining / account.period,
                    strokeWidth: 3,
                    color: expiring ? theme.colorScheme.error : theme.colorScheme.primary,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  ),
                  Text('$remaining', style: theme.textTheme.labelSmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
