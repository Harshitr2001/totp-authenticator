import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'storage/account_store.dart';

void main() {
  runApp(AuthenticatorApp(store: AccountStore()));
}

class AuthenticatorApp extends StatelessWidget {
  const AuthenticatorApp({super.key, required this.store});

  final AccountStore store;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2F6FED);
    return MaterialApp(
      title: 'Authenticator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, useMaterial3: true),
      home: HomeScreen(store: store),
    );
  }
}
