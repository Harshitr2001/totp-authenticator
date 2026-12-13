import 'dart:async';

import 'package:flutter/material.dart';

import '../models/otp_account.dart';
import '../storage/account_store.dart';
import '../widgets/account_tile.dart';
import 'manual_entry_screen.dart';
import 'scan_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store});

  final AccountStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<OtpAccount> _accounts = [];
  bool _loading = true;
  DateTime _now = DateTime.now();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _startTicker();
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
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final accounts = await widget.store.load();
      setState(() => _accounts = accounts);
    } catch (e) {
      _toast('Could not load accounts: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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
    final next = [..._accounts, account];
    await widget.store.save(next);
    setState(() => _accounts = next);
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
    final next = _accounts.where((a) => a.id != account.id).toList();
    await widget.store.save(next);
    setState(() => _accounts = next);
  }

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
    return Scaffold(
      appBar: AppBar(title: const Text('Authenticator')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _accounts.isEmpty
          ? _EmptyState(onAdd: _showAddSheet)
          : ListView.separated(
              itemCount: _accounts.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) =>
                  AccountTile(account: _accounts[i], now: _now, onDelete: () => _confirmDelete(_accounts[i])),
            ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add account',
        onPressed: _showAddSheet,
        child: const Icon(Icons.add),
      ),
    );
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
