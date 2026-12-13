import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/otp_account.dart';

/// Backup & sync state kept on the device.
class SyncState {
  SyncState({this.baseUrl, this.token, this.email, this.lastSyncedAt, Map<String, Map<String, dynamic>>? pending})
    : pending = pending ?? {};

  String? baseUrl;
  String? token;

  /// Kept after a session expires, to prefill the sign-in form.
  String? email;
  int? lastSyncedAt;

  /// Changes not yet confirmed by the server, newest per entry id: a full
  /// entry for an add/edit, or {id, deleted: true, updated_at} for a delete.
  final Map<String, Map<String, dynamic>> pending;

  bool get signedIn => token != null && baseUrl != null;

  Map<String, dynamic> toJson() => {
    'base_url': baseUrl,
    'token': token,
    'email': email,
    'last_synced_at': lastSyncedAt,
    'pending': pending,
  };

  factory SyncState.fromJson(Map<String, dynamic> j) => SyncState(
    baseUrl: j['base_url'] as String?,
    token: j['token'] as String?,
    email: j['email'] as String?,
    lastSyncedAt: j['last_synced_at'] as int?,
    pending: (j['pending'] as Map<String, dynamic>? ?? {}).map(
      (k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map)),
    ),
  );
}

/// Keeps accounts in the platform secure store (iOS Keychain, Android
/// Keystore-backed encrypted storage). Secrets leave the device only if the
/// user turns on backup & sync.
class AccountStore {
  AccountStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            // Only readable while the device is unlocked, and never
            // synced to iCloud or restored onto another device.
            iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device),
          );

  static const _key = 'otp_accounts_v1';
  static const _syncKey = 'cloud_sync_v1';
  final FlutterSecureStorage _storage;

  Future<List<OtpAccount>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => OtpAccount.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> save(List<OtpAccount> accounts) =>
      _storage.write(key: _key, value: jsonEncode(accounts.map((a) => a.toJson()).toList()));

  Future<SyncState> loadSync() async {
    final raw = await _storage.read(key: _syncKey);
    if (raw == null || raw.isEmpty) return SyncState();
    return SyncState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveSync(SyncState s) => _storage.write(key: _syncKey, value: jsonEncode(s.toJson()));
}
