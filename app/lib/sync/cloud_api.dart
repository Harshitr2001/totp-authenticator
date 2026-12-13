import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/otp_account.dart';

/// A failed call to the backup server. [unauthorized] means the session is
/// gone and the user has to sign in again.
class CloudException implements Exception {
  const CloudException(this.message, {this.unauthorized = false});
  final String message;
  final bool unauthorized;
  @override
  String toString() => message;
}

class CloudSession {
  const CloudSession(this.token, this.email);
  final String token;
  final String email;
}

/// Talks to the authenticator cloud (/api/app/* on the Go backend). It only
/// stores and syncs the account list; codes are always made on the phone.
class CloudApi {
  CloudApi({http.Client? client}) : _http = client ?? http.Client();

  final http.Client _http;
  static const _timeout = Duration(seconds: 15);

  /// The Android emulator reaches the host machine at 10.0.2.2; the iOS
  /// simulator and desktop at localhost. A real phone needs the computer's
  /// LAN address, typed in on the sign-in screen.
  static String get defaultBaseUrl =>
      defaultTargetPlatform == TargetPlatform.android ? 'http://10.0.2.2:8080' : 'http://localhost:8080';

  Future<CloudSession> signIn(String baseUrl, String email, String password, {required bool createAccount}) async {
    final body = await _post(baseUrl, createAccount ? '/api/app/register' : '/api/app/login', null, {
      'email': email,
      'password': password,
    });
    return CloudSession(body['token'] as String, body['email'] as String);
  }

  Future<void> signOut(String baseUrl, String token) => _post(baseUrl, '/api/app/logout', token, {});

  /// Sends pending changes; returns the merged account list from the server.
  Future<List<OtpAccount>> sync(String baseUrl, String token, List<Map<String, dynamic>> changes) async {
    final body = await _post(baseUrl, '/api/app/sync', token, {'changes': changes});
    return (body['accounts'] as List<dynamic>).map((e) => OtpAccount.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<Map<String, dynamic>> _post(String baseUrl, String path, String? token, Map<String, dynamic> body) async {
    final http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse(baseUrl.replaceAll(RegExp(r'/+$'), '') + path),
            headers: {'Content-Type': 'application/json', if (token != null) 'Authorization': 'Bearer $token'},
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw const CloudException('The backup server did not respond.');
    } catch (_) {
      throw const CloudException("Can't reach the backup server. Check the address and your connection.");
    }
    if (res.statusCode == 204) return {};
    Map<String, dynamic> json;
    try {
      json = jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      json = {};
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return json;
    throw CloudException(
      json['error'] as String? ?? 'Backup server error (${res.statusCode}).',
      unauthorized: res.statusCode == 401 && token != null,
    );
  }
}
