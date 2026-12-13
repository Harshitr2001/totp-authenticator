# Authenticator app (Flutter)

Google Authenticator–style TOTP app. Scans `otpauth://` QR codes (or takes a
setup key by hand), keeps secrets in the iOS Keychain / Android encrypted
storage, and shows rolling codes. Works fully offline.

```bash
flutter pub get
flutter run      # on a phone; scanning needs a camera
flutter test
```

See the [root README](../README.md) for the full setup with the backend and demo site.
