import 'package:flutter/material.dart';

import '../state/vault.dart';
import '../sync/cloud_api.dart';

/// "Backup & sync": sign in to keep accounts backed up and synced across
/// phones, like signing in to Google Authenticator. Optional: the app works
/// fully without it.
class BackupScreen extends StatelessWidget {
  const BackupScreen({super.key, required this.vault});

  final Vault vault;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Backup & sync')),
      body: ListenableBuilder(
        listenable: vault,
        builder: (context, _) => vault.sync.signedIn ? _SignedIn(vault: vault) : _SignInForm(vault: vault),
      ),
    );
  }
}

class _SignedIn extends StatelessWidget {
  const _SignedIn({required this.vault});
  final Vault vault;

  String _lastSynced() {
    final t = vault.sync.lastSyncedAt;
    if (t == null) return 'Not synced yet';
    final d = DateTime.fromMillisecondsSinceEpoch(t);
    final ago = DateTime.now().difference(d);
    if (ago.inMinutes < 1) return 'Synced just now';
    if (ago.inHours < 1) return 'Synced ${ago.inMinutes} min ago';
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Synced ${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _signOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Turn off backup?'),
        content: const Text(
          'Your accounts stay on this phone, but changes will no longer be backed up or synced. '
          'The backup on the server is kept for the next time you sign in.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) await vault.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = vault.sync.pending.length;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(Icons.cloud_done_outlined, size: 64, color: theme.colorScheme.primary),
        const SizedBox(height: 16),
        Text('Backed up to', textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
        Text(vault.sync.email ?? '', textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(vault.sync.baseUrl ?? '', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
        const SizedBox(height: 24),
        ListTile(
          leading: const Icon(Icons.shield_outlined),
          title: Text('${vault.accounts.length} account${vault.accounts.length == 1 ? '' : 's'}'),
          subtitle: Text(
            vault.syncing
                ? 'Syncing…'
                : pending > 0
                ? '$pending change${pending == 1 ? '' : 's'} waiting to upload'
                : _lastSynced(),
          ),
        ),
        if (vault.syncError != null)
          ListTile(
            leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
            title: Text(vault.syncError!, style: TextStyle(color: theme.colorScheme.error)),
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: vault.syncing ? null : vault.syncNow,
          icon: const Icon(Icons.sync),
          label: const Text('Sync now'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: () => _signOut(context), child: const Text('Sign out')),
        const SizedBox(height: 24),
        Text(
          'Codes are always generated on this phone, so they work offline. '
          'The server only keeps a copy of your accounts to restore them on a new phone.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _SignInForm extends StatefulWidget {
  const _SignInForm({required this.vault});
  final Vault vault;

  @override
  State<_SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<_SignInForm> {
  final _form = GlobalKey<FormState>();
  late final _server = TextEditingController(text: widget.vault.sync.baseUrl ?? CloudApi.defaultBaseUrl);
  late final _email = TextEditingController(text: widget.vault.sync.email ?? '');
  final _password = TextEditingController();
  bool _createAccount = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.vault.signIn(_server.text.trim(), _email.text.trim(), _password.text, createAccount: _createAccount);
    } on CloudException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Icon(Icons.cloud_outlined, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 16),
          Text(
            widget.vault.sessionExpired ? 'Sign in again to resume backup' : 'Back up your accounts',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          const Text(
            'Sign in to keep your accounts safe if you lose this phone and to use them on other phones. '
            'Without signing in, accounts are stored only on this phone.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Sign in')),
              ButtonSegment(value: true, label: Text('Create account')),
            ],
            selected: {_createAccount},
            onSelectionChanged: _busy ? null : (s) => setState(() => _createAccount = s.first),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _email,
            decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            autofillHints: const [AutofillHints.email],
            validator: (v) => (v == null || !v.contains('@')) ? 'Enter your email' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _password,
            decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
            obscureText: true,
            autofillHints: [_createAccount ? AutofillHints.newPassword : AutofillHints.password],
            validator: (v) => (v == null || v.length < 8) ? 'At least 8 characters' : null,
            onFieldSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _server,
            decoration: const InputDecoration(
              labelText: 'Server address',
              helperText: "On a real phone use your computer's LAN address, e.g. http://192.168.1.20:8080",
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
            validator: (v) {
              final u = Uri.tryParse(v?.trim() ?? '');
              return (u == null || !u.hasScheme || u.host.isEmpty) ? 'Enter a URL like http://host:8080' : null;
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_createAccount ? 'Create account and back up' : 'Sign in and back up'),
          ),
        ],
      ),
    );
  }
}
