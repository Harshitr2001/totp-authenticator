import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/otp_account.dart';

/// Keeps accounts in the platform secure store (iOS Keychain, Android
/// Keystore-backed encrypted storage). Secrets never leave the device.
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
  final FlutterSecureStorage _storage;

  Future<List<OtpAccount>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => OtpAccount.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> save(List<OtpAccount> accounts) =>
      _storage.write(key: _key, value: jsonEncode(accounts.map((a) => a.toJson()).toList()));
}
