import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'state/vault.dart';
import 'storage/account_store.dart';

void main() {
  // Vault.load() reads secure storage through a platform channel, which
  // needs the Flutter binding to exist before runApp.
  WidgetsFlutterBinding.ensureInitialized();
  runApp(AuthenticatorApp(vault: Vault(AccountStore())..load()));
}

class AuthenticatorApp extends StatelessWidget {
  const AuthenticatorApp({super.key, required this.vault});

  final Vault vault;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2F6FED);
    return MaterialApp(
      title: 'Authenticator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, useMaterial3: true),
      home: HomeScreen(vault: vault),
    );
  }
}
