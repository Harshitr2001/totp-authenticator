import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

enum OwnerCheck {
  /// The user unlocked with fingerprint, face, PIN, pattern or password.
  passed,

  /// Cancelled, wrong credentials, or the prompt couldn't be shown.
  failed,

  /// The phone has no screen lock set, so there is nothing to check against.
  noScreenLock,
}

/// Confirms the person holding the phone is its owner, using the phone's
/// own screen lock (like Google Authenticator before an export).
abstract class DeviceAuth {
  Future<OwnerCheck> confirmOwner(String reason);
}

class LocalDeviceAuth implements DeviceAuth {
  LocalDeviceAuth([LocalAuthentication? auth]) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  Future<OwnerCheck> confirmOwner(String reason) async {
    try {
      // False when the phone has neither biometrics nor a PIN/passcode set.
      if (!await _auth.isDeviceSupported()) return OwnerCheck.noScreenLock;
      final ok = await _auth.authenticate(
        localizedReason: reason,
        // PIN, pattern or password count too, not only biometrics.
        biometricOnly: false,
        // Don't fail if the user briefly leaves the app during the prompt.
        persistAcrossBackgrounding: true,
      );
      return ok ? OwnerCheck.passed : OwnerCheck.failed;
    } on LocalAuthException catch (e) {
      return e.code == LocalAuthExceptionCode.noCredentialsSet ? OwnerCheck.noScreenLock : OwnerCheck.failed;
    } on PlatformException {
      return OwnerCheck.failed;
    } on MissingPluginException {
      return OwnerCheck.failed; // fail closed on platforms without the plugin
    }
  }
}
