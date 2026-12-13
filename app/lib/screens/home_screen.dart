import 'dart:async';

import 'package:flutter/material.dart';

import '../models/otp_account.dart';
import '../state/vault.dart';
import '../widgets/account_tile.dart';
import 'backup_screen.dart';
import 'manual_entry_screen.dart';
import 'scan_screen.dart';
import 'transfer_screens.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.vault});

  final Vault vault;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  DateTime _now = DateTime.now();
  Timer? _timer;

  Vault get _vault => widget.vault;
  List<OtpAccount> get _accounts => _vault.accounts;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTicker();
  }

  /// Pick up changes made on other devices whenever the app comes back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _vault.syncNow();
  }

  /// Ticks on each whole second so codes flip exactly at the period boundary.
  void _startTicker() {
    final delay = Duration(milliseconds: 1000 - DateTime.now().millisecond);
    _timer = Timer(delay, () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _now = DateTime.now());
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _add(Widget screen) async {
    final account = await Navigator.of(context).push<OtpAccount>(MaterialPageRoute(builder: (_) => screen));
    if (account == null) return;
    if (_accounts.any((a) => a.sameAs(account))) {
      _toast('This account is already added');
      return;
    }
    await _vault.add(account);
    _toast('Added ${account.issuer.isNotEmpty ? account.issuer : account.account}');
  }

  Future<void> _confirmDelete(OtpAccount account) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove account?'),
        content: Text(
          'Removing ${account.issuer.isNotEmpty ? '${account.issuer} (${account.account})' : account.account} '
          'does not turn off two-factor auth on the website. Without it you may be locked out.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await _vault.remove(account.id);
  }

  Future<void> _import() async {
    final found = await Navigator.of(
      context,
    ).push<List<OtpAccount>>(MaterialPageRoute(builder: (_) => const ImportScreen()));
    if (found == null || !mounted) return;
    final added = await _vault.importAccounts(found);
    if (mounted) await showImportResult(context, found.length, added);
  }

  void _showTransferSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text('Move accounts to or from another phone by scanning QR codes. Works offline.'),
            ),
            ListTile(
              leading: const Icon(Icons.upload_outlined),
              title: const Text('Export accounts'),
              subtitle: const Text('Show QR codes for the new phone'),
              enabled: _accounts.isNotEmpty,
              onTap: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExportScreen(vault: _vault)));
              },
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('Import accounts'),
              subtitle: const Text('Scan QR codes from the old phone'),
              onTap: () {
                Navigator.pop(ctx);
                _import();
              },
            ),
          ],
        ),
      ),
    );
  }

  void _openBackup() =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BackupScreen(vault: _vault)));

  void _showAddSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.qr_code_scanner),
              title: const Text('Scan a QR code'),
              onTap: () {
                Navigator.pop(ctx);
                _add(const ScanScreen());
              },
            ),
            ListTile(
              leading: const Icon(Icons.keyboard),
              title: const Text('Enter a setup key'),
              onTap: () {
                Navigator.pop(ctx);
                _add(const ManualEntryScreen());
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(listenable: _vault, builder: (context, _) => _build(context));
  }

  Widget _build(BuildContext context) {
    final theme = Theme.of(context);
    final list = _accounts.isEmpty
        ? _EmptyState(onAdd: _showAddSheet)
        : ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: _accounts.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) =>
                AccountTile(account: _accounts[i], now: _now, onDelete: () => _confirmDelete(_accounts[i])),
          );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Authenticator'),
        actions: [
          IconButton(
            tooltip: 'Backup & sync',
            onPressed: _openBackup,
            icon: _SyncIcon(vault: _vault),
          ),
          if (_vault.loaded && _vault.loadError == null)
            IconButton(tooltip: 'Transfer accounts', onPressed: _showTransferSheet, icon: const Icon(Icons.swap_horiz)),
        ],
      ),
      body: !_vault.loaded
          ? const Center(child: CircularProgressIndicator())
          : _vault.loadError != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(_vault.loadError!, textAlign: TextAlign.center),
              ),
            )
          : Column(
              children: [
                if (_vault.sessionExpired)
                  MaterialBanner(
                    backgroundColor: theme.colorScheme.errorContainer,
                    content: const Text('Backup is paused. Sign in again to keep your accounts synced.'),
                    actions: [TextButton(onPressed: _openBackup, child: const Text('Sign in'))],
                  ),
                Expanded(
                  child: _vault.sync.signedIn ? RefreshIndicator(onRefresh: _vault.syncNow, child: list) : list,
                ),
              ],
            ),
      floatingActionButton: !_vault.loaded || _vault.loadError != null
          ? null
          : FloatingActionButton(tooltip: 'Add account', onPressed: _showAddSheet, child: const Icon(Icons.add)),
    );
  }
}

/// App bar status: not backed up, syncing, synced, or a problem.
class _SyncIcon extends StatelessWidget {
  const _SyncIcon({required this.vault});
  final Vault vault;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    if (vault.syncing) return const Icon(Icons.cloud_sync_outlined);
    if (vault.sessionExpired || (vault.sync.signedIn && vault.syncError != null)) {
      return Icon(Icons.cloud_off_outlined, color: error);
    }
    if (vault.sync.signedIn) {
      return Icon(vault.sync.pending.isEmpty ? Icons.cloud_done_outlined : Icons.cloud_upload_outlined);
    }
    return const Icon(Icons.cloud_outlined);
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shield_outlined, size: 72, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text('No accounts yet', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text(
              'Turn on two-factor auth on a website, then scan the QR code it shows.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Add account')),
            const SizedBox(height: 12),
            Text('Tap a code to copy it. Long-press to remove.', style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
