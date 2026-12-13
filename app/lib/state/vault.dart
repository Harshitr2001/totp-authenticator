import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/otp_account.dart';
import '../storage/account_store.dart';
import '../sync/cloud_api.dart';

/// The app's accounts plus optional backup & sync, like Google
/// Authenticator: everything works offline and without an account. After
/// signing in, every change is saved on the device first, queued, and sent
/// to the server; the server's merged list then becomes the local copy.
class Vault extends ChangeNotifier {
  Vault(this._store, {CloudApi? api}) : _api = api ?? CloudApi();

  final AccountStore _store;
  final CloudApi _api;

  List<OtpAccount> accounts = [];
  SyncState sync = SyncState();
  bool loaded = false;
  bool syncing = false;
  String? syncError;
  Future<void>? _running;
  bool _syncAgain = false;

  /// Linked to a cloud account, even if the session has expired: changes are
  /// queued so nothing is lost before the user signs in again.
  bool get _linked => sync.email != null;

  /// Signed in before, but the server no longer accepts the session.
  bool get sessionExpired => _linked && !sync.signedIn;

  /// Set if the accounts couldn't be read from secure storage.
  String? loadError;

  /// After a failed load, saving would overwrite the accounts that couldn't
  /// be read, so changes are refused.
  void _checkWritable() {
    if (!loaded || loadError != null) throw StateError('accounts are not loaded');
  }

  Future<void> load() async {
    try {
      accounts = await _store.load();
      sync = await _store.loadSync();
    } catch (e) {
      loadError = 'Could not read your accounts from secure storage: $e';
    }
    loaded = true;
    notifyListeners();
    if (loadError == null) unawaited(syncNow());
  }

  Future<void> add(OtpAccount account) async {
    _checkWritable();
    accounts = [...accounts, account];
    await _store.save(accounts);
    await _queue(account.toJson());
  }

  /// Adds transferred accounts, skipping ones already here (same secret,
  /// issuer and account). Returns how many were added.
  Future<int> importAccounts(List<OtpAccount> incoming) async {
    _checkWritable();
    final added = <OtpAccount>[];
    for (final a in incoming) {
      if (accounts.any(a.sameAs) || added.any(a.sameAs)) continue;
      added.add(a);
    }
    if (added.isEmpty) return 0;
    accounts = [...accounts, ...added];
    await _store.save(accounts);
    if (_linked) {
      for (final a in added) {
        sync.pending[a.id] = a.toJson();
      }
      await _store.saveSync(sync);
    }
    notifyListeners();
    unawaited(syncNow());
    return added.length;
  }

  Future<void> remove(String id) async {
    _checkWritable();
    accounts = accounts.where((a) => a.id != id).toList();
    await _store.save(accounts);
    await _queue({'id': id, 'deleted': true, 'updated_at': DateTime.now().millisecondsSinceEpoch});
  }

  Future<void> _queue(Map<String, dynamic> change) async {
    if (_linked) {
      sync.pending[change['id'] as String] = change;
      await _store.saveSync(sync);
    }
    notifyListeners();
    unawaited(syncNow());
  }

  /// Signs in (or creates the cloud account), uploads every account on this
  /// phone and downloads the ones backed up from other devices.
  /// Throws [CloudException] with a message for the sign-in form.
  Future<void> signIn(String baseUrl, String email, String password, {required bool createAccount}) async {
    final session = await _api.signIn(baseUrl, email, password, createAccount: createAccount);
    if (sync.email != null && sync.email != session.email) {
      sync.pending.clear(); // queued for a different cloud account
    }
    sync
      ..baseUrl = baseUrl
      ..token = session.token
      ..email = session.email;
    for (final a in accounts) {
      sync.pending.putIfAbsent(a.id, a.toJson);
    }
    syncError = null;
    await _store.saveSync(sync);
    notifyListeners();
    await syncNow();
  }

  /// Stops syncing. Accounts stay on this phone, and the backup stays on the
  /// server for the next sign-in.
  Future<void> signOut() async {
    final s = sync;
    if (s.signedIn) {
      try {
        await _api.signOut(s.baseUrl!, s.token!);
      } on CloudException {
        // Signing out locally is what matters; the token expires anyway.
      }
    }
    sync = SyncState(baseUrl: s.baseUrl);
    syncError = null;
    await _store.saveSync(sync);
    notifyListeners();
  }

  /// Pushes queued changes and pulls the merged list. Safe to call any time:
  /// does nothing when signed out. A call made while a sync is running waits
  /// for it plus one more round, so its own changes are included.
  Future<void> syncNow() {
    if (!sync.signedIn) return Future.value();
    if (_running != null) {
      _syncAgain = true;
      return _running!;
    }
    return _running = _syncLoop().whenComplete(() => _running = null);
  }

  Future<void> _syncLoop() async {
    syncing = true;
    notifyListeners();
    try {
      do {
        _syncAgain = false;
        await _syncOnce();
      } while (_syncAgain && sync.signedIn);
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  Future<void> _syncOnce() async {
    final sent = Map.of(sync.pending);
    try {
      final server = await _api.sync(sync.baseUrl!, sync.token!, sent.values.toList());
      // Drop what the server confirmed, unless it changed again meanwhile.
      sent.forEach((id, change) {
        if (sync.pending[id]?['updated_at'] == change['updated_at']) sync.pending.remove(id);
      });
      accounts = mergePending(server, sync.pending);
      sync.lastSyncedAt = DateTime.now().millisecondsSinceEpoch;
      syncError = null;
      await _store.save(accounts);
      await _store.saveSync(sync);
    } on CloudException catch (e) {
      syncError = e.message;
      _syncAgain = false; // don't hammer a server that just failed
      if (e.unauthorized) {
        sync.token = null;
        await _store.saveSync(sync);
      }
    }
  }

  /// The server's list with local changes it hasn't seen yet applied on top.
  @visibleForTesting
  static List<OtpAccount> mergePending(List<OtpAccount> server, Map<String, Map<String, dynamic>> pending) {
    final byId = {for (final a in server) a.id: a};
    for (final change in pending.values) {
      final id = change['id'] as String;
      if (change['deleted'] == true) {
        byId.remove(id);
      } else {
        byId[id] = OtpAccount.fromJson(change);
      }
    }
    return byId.values.toList();
  }
}
