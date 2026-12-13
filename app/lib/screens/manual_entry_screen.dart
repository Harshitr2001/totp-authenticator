import 'package:flutter/material.dart';

import '../models/otp_account.dart';
import '../totp/base32.dart';
import '../totp/totp.dart';

/// "Enter a setup key": for when the QR code can't be scanned.
class ManualEntryScreen extends StatefulWidget {
  const ManualEntryScreen({super.key});

  @override
  State<ManualEntryScreen> createState() => _ManualEntryScreenState();
}

class _ManualEntryScreenState extends State<ManualEntryScreen> {
  final _form = GlobalKey<FormState>();
  final _issuer = TextEditingController();
  final _account = TextEditingController();
  final _secret = TextEditingController();
  OtpAlgorithm _algorithm = OtpAlgorithm.sha1;
  int _digits = 6;
  int _period = 30;

  @override
  void dispose() {
    _issuer.dispose();
    _account.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.of(context).pop(
      OtpAccount(
        id: OtpAccount.newId(),
        issuer: _issuer.text.trim(),
        account: _account.text.trim(),
        secret: OtpAccount.normaliseSecret(_secret.text),
        algorithm: _algorithm,
        digits: _digits,
        period: _period,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Enter setup key')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _account,
              decoration: const InputDecoration(labelText: 'Account name', hintText: 'alice@example.com'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter an account name' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _issuer,
              decoration: const InputDecoration(labelText: 'Issuer (optional)', hintText: 'TOTP Demo'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _secret,
              decoration: const InputDecoration(labelText: 'Your key', hintText: 'JBSW Y3DP EHPK 3PXP'),
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              validator: (v) => isValidBase32(v ?? '') ? null : 'Not a valid key (letters A-Z and digits 2-7)',
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Advanced'),
              children: [
                DropdownButtonFormField<OtpAlgorithm>(
                  initialValue: _algorithm,
                  decoration: const InputDecoration(labelText: 'Algorithm'),
                  items: [for (final a in OtpAlgorithm.values) DropdownMenuItem(value: a, child: Text(a.label))],
                  onChanged: (v) => setState(() => _algorithm = v!),
                ),
                DropdownButtonFormField<int>(
                  initialValue: _digits,
                  decoration: const InputDecoration(labelText: 'Digits'),
                  items: const [
                    DropdownMenuItem(value: 6, child: Text('6')),
                    DropdownMenuItem(value: 8, child: Text('8')),
                  ],
                  onChanged: (v) => setState(() => _digits = v!),
                ),
                DropdownButtonFormField<int>(
                  initialValue: _period,
                  decoration: const InputDecoration(labelText: 'Period (seconds)'),
                  items: const [
                    DropdownMenuItem(value: 30, child: Text('30')),
                    DropdownMenuItem(value: 60, child: Text('60')),
                  ],
                  onChanged: (v) => setState(() => _period = v!),
                ),
              ],
            ),
            const SizedBox(height: 24),
            FilledButton(onPressed: _submit, child: const Text('Add')),
          ],
        ),
      ),
    );
  }
}
