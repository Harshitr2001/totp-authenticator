import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:totp_authenticator/models/otp_account.dart';
import 'package:totp_authenticator/state/vault.dart';
import 'package:totp_authenticator/storage/account_store.dart';
import 'package:totp_authenticator/sync/cloud_api.dart';

class MemoryStore implements AccountStore {
  List<OtpAccount> accounts = [];
  SyncState sync = SyncState();
  @override
  Future<List<OtpAccount>> load() async => accounts;
  @override
  Future<void> save(List<OtpAccount> a) async => accounts = a;
  @override
  Future<SyncState> loadSync() async => SyncState.fromJson(jsonDecode(jsonEncode(sync.toJson())));
  @override
  Future<void> saveSync(SyncState s) async => sync = SyncState.fromJson(jsonDecode(jsonEncode(s.toJson())));
}

/// A tiny stand-in for the Go backend's /api/app/* (newest write wins).
class FakeServer {
  final rows = <String, Map<String, dynamic>>{};
  bool online = true;
  bool rejectToken = false;

  late final client = MockClient((req) async {
    if (!online) throw http.ClientException('offline');
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    switch (req.url.path) {
      case '/api/app/login':
        return http.Response(jsonEncode({'token': 't1', 'email': body['email']}), 200);
      case '/api/app/logout':
        return http.Response('', 204);
      case '/api/app/sync':
        if (rejectToken) return http.Response(jsonEncode({'error': 'session expired, sign in again'}), 401);
        for (final c in (body['changes'] as List).cast<Map<String, dynamic>>()) {
          final old = rows[c['id']];
          if (old == null || (old['updated_at'] as int) < (c['updated_at'] as int)) rows[c['id'] as String] = c;
        }
        final live = rows.values.where((r) => r['deleted'] != true).toList();
        return http.Response(jsonEncode({'accounts': live}), 200);
    }
    return http.Response('', 404);
  });
}

OtpAccount acct(String issuer, {String secret = 'JBSWY3DPEHPK3PXP'}) =>
    OtpAccount(id: OtpAccount.newId(), issuer: issuer, account: 'alice', secret: secret);

Future<Vault> phone(FakeServer server, {List<OtpAccount> accounts = const []}) async {
  final v = Vault(MemoryStore()..accounts = [...accounts], api: CloudApi(client: server.client));
  await v.load();
  return v;
}

void main() {
  test('works offline without signing in', () async {
    final server = FakeServer();
    final v = await phone(server);
    await v.add(acct('GitHub'));
    expect(v.accounts, hasLength(1));
    expect(v.sync.pending, isEmpty); // nothing queued when not backed up
    expect(server.rows, isEmpty);
  });

  test('sign-in uploads local accounts and restores them on a new phone', () async {
    final server = FakeServer();
    final p1 = await phone(server, accounts: [acct('GitHub')]);
    await p1.signIn('http://x', 'alice@example.com', 'password1', createAccount: false);
    expect(server.rows, hasLength(1));
    expect(p1.sync.pending, isEmpty);

    final p2 = await phone(server, accounts: [acct('Google', secret: 'KRSXG5CTMVRXEZLU')]);
    await p2.signIn('http://x', 'alice@example.com', 'password1', createAccount: false);
    expect(p2.accounts.map((a) => a.issuer), unorderedEquals(['GitHub', 'Google']));

    await p1.syncNow();
    expect(p1.accounts.map((a) => a.issuer), unorderedEquals(['GitHub', 'Google']));
  });

  test('deletes sync to other phones', () async {
    final server = FakeServer();
    final p1 = await phone(server, accounts: [acct('GitHub'), acct('Google')]);
    await p1.signIn('http://x', 'a@b.co', 'password1', createAccount: false);
    final p2 = await phone(server);
    await p2.signIn('http://x', 'a@b.co', 'password1', createAccount: false);

    await p2.remove(p2.accounts.firstWhere((a) => a.issuer == 'GitHub').id);
    await p1.syncNow();
    expect(p1.accounts.map((a) => a.issuer), ['Google']);
  });

  test('changes made offline are queued and sent later', () async {
    final server = FakeServer();
    final v = await phone(server);
    await v.signIn('http://x', 'a@b.co', 'password1', createAccount: false);

    server.online = false;
    await v.add(acct('GitHub'));
    await v.syncNow();
    expect(v.accounts, hasLength(1)); // still usable offline
    expect(v.sync.pending, hasLength(1));
    expect(v.syncError, isNotNull);

    server.online = true;
    await v.syncNow();
    expect(v.sync.pending, isEmpty);
    expect(server.rows, hasLength(1));
    expect(v.accounts, hasLength(1));
  });

  test('expired session pauses backup but keeps queuing changes', () async {
    final server = FakeServer();
    final v = await phone(server, accounts: [acct('GitHub')]);
    await v.signIn('http://x', 'a@b.co', 'password1', createAccount: false);

    server.rejectToken = true;
    await v.syncNow();
    expect(v.sessionExpired, isTrue);

    await v.remove(v.accounts.single.id); // must not come back after re-sign-in
    server.rejectToken = false;
    await v.signIn('http://x', 'a@b.co', 'password1', createAccount: false);
    expect(v.accounts, isEmpty);
    expect(server.rows.values.single['deleted'], isTrue);
  });

  test('sign out keeps accounts on the phone', () async {
    final server = FakeServer();
    final v = await phone(server, accounts: [acct('GitHub')]);
    await v.signIn('http://x', 'a@b.co', 'password1', createAccount: false);
    await v.signOut();
    expect(v.sync.signedIn, isFalse);
    expect(v.sessionExpired, isFalse);
    expect(v.accounts, hasLength(1));
  });

  test('import skips accounts already on the phone and queues new ones for sync', () async {
    final server = FakeServer();
    final existing = acct('GitHub');
    final v = await phone(server, accounts: [existing]);
    await v.signIn('http://x', 'a@b.co', 'password1', createAccount: false);
    final copy = OtpAccount(id: OtpAccount.newId(), issuer: 'GitHub', account: 'alice', secret: existing.secret);
    final added = await v.importAccounts([copy, acct('Google', secret: 'KRSXG5CTMVRXEZLU')]);
    await v.syncNow();
    expect(added, 1);
    expect(v.accounts.map((a) => a.issuer), ['GitHub', 'Google']);
    expect(server.rows, hasLength(2));
  });

  test('mergePending applies unsent local changes over the server list', () {
    final a = acct('A'), b = acct('B'), c = acct('C');
    final merged = Vault.mergePending(
      [a, b],
      {
        a.id: {'id': a.id, 'deleted': true, 'updated_at': 1},
        c.id: c.toJson(),
      },
    );
    expect(merged.map((x) => x.issuer), ['B', 'C']);
  });
}
