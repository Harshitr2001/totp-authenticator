import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/otp_account.dart';
import '../security/device_auth.dart';
import '../state/vault.dart';
import '../transfer/migration.dart';

/// Export: pick accounts, confirm the phone's screen lock, then show them as
/// one or more QR codes for the new phone to scan with "Import accounts"
/// (here or in Google Authenticator).
class ExportScreen extends StatefulWidget {
  const ExportScreen({super.key, required this.vault, this.auth});
  final Vault vault;

  /// Screen lock check; defaults to the phone's own (fingerprint, face, PIN).
  final DeviceAuth? auth;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  late final List<OtpAccount> _exportable = widget.vault.accounts.where(canExport).toList();
  late final int _unsupported = widget.vault.accounts.length - _exportable.length;
  late final Set<String> _selected = {for (final a in _exportable) a.id};
  List<String>? _codes;
  int _page = 0;

  bool _checking = false;

  /// The QR codes reveal secret keys, so the owner must unlock first, as in
  /// Google Authenticator. A phone with no screen lock gets a warning instead.
  Future<void> _export() async {
    setState(() => _checking = true);
    final result = await (widget.auth ?? LocalDeviceAuth()).confirmOwner("Confirm it's you to export your accounts");
    if (!mounted) return;
    setState(() => _checking = false);
    switch (result) {
      case OwnerCheck.passed:
        break;
      case OwnerCheck.failed:
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text("Couldn't confirm it's you. Export cancelled.")));
        return;
      case OwnerCheck.noScreenLock:
        if (!await _confirmWithoutLock()) return;
    }
    if (!mounted) return;
    final chosen = _exportable.where((a) => _selected.contains(a.id)).toList();
    setState(() {
      _codes = encodeMigration(chosen);
      _page = 0;
    });
  }

  Future<bool> _confirmWithoutLock() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('No screen lock'),
        content: const Text(
          "This phone has no screen lock, so anyone holding it could export your accounts. "
          'Setting a PIN or fingerprint in Settings is strongly recommended.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Export anyway')),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Export accounts')),
      body: _codes == null ? _picker(context) : _qr(context),
    );
  }

  Widget _picker(BuildContext context) {
    final theme = Theme.of(context);
    if (_exportable.isEmpty) {
      return const Center(child: Text('No accounts to export.'));
    }
    final allSelected = _selected.length == _exportable.length;
    return Column(
      children: [
        CheckboxListTile(
          title: Text('${_selected.length} of ${_exportable.length} selected'),
          value: allSelected ? true : (_selected.isEmpty ? false : null),
          tristate: true,
          onChanged: (_) => setState(() {
            allSelected ? _selected.clear() : _selected.addAll(_exportable.map((a) => a.id));
          }),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            children: [
              for (final a in _exportable)
                CheckboxListTile(
                  title: Text(a.issuer.isNotEmpty ? a.issuer : a.account),
                  subtitle: a.issuer.isNotEmpty ? Text(a.account) : null,
                  value: _selected.contains(a.id),
                  onChanged: (v) => setState(() => v! ? _selected.add(a.id) : _selected.remove(a.id)),
                ),
              if (_unsupported > 0)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '$_unsupported account${_unsupported == 1 ? '' : 's'} with a non-standard period or digit count '
                    "can't be transferred this way. Re-add ${_unsupported == 1 ? 'it' : 'them'} on the new phone "
                    'with the setup key.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _selected.isEmpty || _checking ? null : _export,
                child: const Text('Export'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _qr(BuildContext context) {
    final theme = Theme.of(context);
    final codes = _codes!;
    final last = _page == codes.length - 1;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'On the new phone, open the authenticator and choose Import accounts, then scan '
            '${codes.length == 1 ? 'this QR code' : 'each QR code'}.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          Center(
            child: Container(
              color: Colors.white, // scanners need a light background, also in dark mode
              padding: const EdgeInsets.all(16),
              child: QrImageView(data: codes[_page], size: 280, errorCorrectionLevel: QrErrorCorrectLevel.L),
            ),
          ),
          const SizedBox(height: 16),
          if (codes.length > 1)
            Text(
              'QR code ${_page + 1} of ${codes.length}',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          const SizedBox(height: 16),
          Row(
            children: [
              if (_page > 0)
                Expanded(
                  child: OutlinedButton(onPressed: () => setState(() => _page--), child: const Text('Back')),
                ),
              if (_page > 0) const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: last ? () => Navigator.of(context).pop() : () => setState(() => _page++),
                  child: Text(last ? 'Done' : 'Next'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'These codes contain your secret keys. Anyone who scans them can generate your codes. '
                  "Don't screenshot or share them.",
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Import: scan the export QR codes shown on the old phone. For a multi-code
/// export it waits until every code of the batch has been scanned.
/// Pops with the list of accounts found.
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final _controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  int? _batchId;
  int _batchSize = 0;
  final Map<int, MigrationBatch> _scanned = {};
  String? _lastRejected;
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toast(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final code in capture.barcodes) {
      final raw = code.rawValue;
      if (raw == null || raw == _lastRejected) continue;
      try {
        final batch = decodeMigration(raw);
        if (_batchId != null && batch.batchId != _batchId) {
          _lastRejected = raw;
          _toast('That code is from a different export. Keep scanning the same set.');
          continue;
        }
        if (_scanned.containsKey(batch.batchIndex)) continue;
        setState(() {
          _batchId = batch.batchId;
          _batchSize = batch.batchSize;
          _scanned[batch.batchIndex] = batch;
        });
        if (_scanned.length == _batchSize) _finish();
      } on FormatException catch (e) {
        _lastRejected = raw;
        _toast(
          raw.startsWith('otpauth://') ? 'This is a single-account code. Use "Scan a QR code" to add it.' : e.message,
        );
      }
    }
  }

  void _finish() {
    _done = true;
    final batches = _scanned.values.toList();
    final skipped = batches.fold<int>(0, (n, b) => n + b.skipped);
    if (skipped > 0) {
      _toast('$skipped counter-based (HOTP) account${skipped == 1 ? ' was' : 's were'} skipped: not supported.');
    }
    Navigator.of(context).pop(batches.expand((b) => b.accounts).toList());
  }

  @override
  Widget build(BuildContext context) {
    final progress = _batchSize == 0
        ? 'On the old phone choose Export accounts, then scan the QR code it shows'
        : 'Scanned ${_scanned.length} of $_batchSize. Show the next QR code on the old phone.';
    return Scaffold(
      appBar: AppBar(title: const Text('Import accounts')),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  error.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'Camera permission is needed to scan. Enable it in Settings.'
                      : 'Camera error: ${error.errorDetails?.message ?? error.errorCode.name}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 3),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Text(
              progress,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
        ],
      ),
    );
  }
}

/// Explains what was imported, after [ImportScreen] returns.
Future<void> showImportResult(BuildContext context, int found, int added) {
  final dupes = found - added;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(added == 0 ? 'Nothing new to import' : 'Imported $added account${added == 1 ? '' : 's'}'),
      content: Text(
        dupes > 0
            ? '$dupes account${dupes == 1 ? ' was' : 's were'} already on this phone.'
            : 'You can now remove the accounts from the old phone if you no longer use it.',
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
}
