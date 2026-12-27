import 'dart:convert';
import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../platform/device_name.dart';
import '../storage/secure_store.dart';

/// One password submission or MFA completion. Only a validated login may
/// transfer its device to the workspace, after credential persistence.
class SignInAttempt {
  SignInAttempt(this.client, this.crypto, this.secureStore);

  final ApiClient client;
  final VaultCrypto crypto;
  final ClientSecureStore secureStore;
  DeviceIdentity? _device;
  KdfParameters? _params;
  bool mfaChallengeRejected = false;

  KdfParameters get params => _params!;

  DeviceIdentity takeDevice() {
    final device = _device!;
    _device = null;
    return device;
  }

  void dispose() {
    _device?.dispose();
    _device = null;
    final salt = _params?.salt;
    salt?.fillRange(0, salt.length, 0);
    _params = null;
  }

  Future<AuthLoginResult> password({
    required String username,
    required String password,
    required bool Function() supportsEnrollment,
    bool signDeviceLogin = false,
  }) async {
    final sodium = crypto.sodium;
    Uint8List? verifier;
    DeviceIdentity? loadedIdentity;
    try {
      final prelogin = await client.prelogin(username.trim());
      _params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(password, params);
      final preloginAccountId = prelogin['account_id'] as String;
      final canEnrollByPassword = supportsEnrollment();
      loadedIdentity = await secureStore.loadDevice(client.baseUrl, crypto);
      // The stored device belongs to whichever account last enrolled on this
      // server address. Presenting it for another account (a second user of
      // this browser, or an account recreated on the server) can only be
      // rejected, and the rejection is indistinguishable from a wrong
      // password, so decide here instead of asking the server.
      final deviceOwner = loadedIdentity == null
          ? null
          : await secureStore.deviceAccountId(client.baseUrl);
      if (loadedIdentity != null &&
          canEnrollByPassword &&
          deviceOwner != null &&
          deviceOwner != preloginAccountId) {
        loadedIdentity.dispose();
        loadedIdentity = null;
      }
      var isNewDevice = loadedIdentity == null;
      loadedIdentity ??= DeviceIdentity.create(sodium);
      var enrollmentName = 'Atermius';
      if (isNewDevice || (canEnrollByPassword && deviceOwner == null)) {
        try {
          final payload = await deviceActivityPayload();
          final reported = (payload['device_name'] as String?)?.trim();
          if (reported != null && reported.isNotEmpty) {
            enrollmentName = reported;
          }
        } on Object {
          // Keep the fallback enrollment label when OS info is unavailable.
        }
      }
      final encodedVerifier = encodeBase64Url(verifier);
      Future<AuthLoginResult> attempt(DeviceIdentity device, bool enroll) =>
          client.login(
            username: username.trim(),
            loginVerifier: encodedVerifier,
            deviceId: device.deviceId,
            deviceSignature: !enroll && signDeviceLogin
                ? encodeBase64Url(
                    sodium.crypto.sign.detached(
                      message: Uint8List.fromList(
                        utf8.encode(
                          canonicalJson({
                            'protocol': 'atermius-device-login-v1',
                            'account_id': preloginAccountId,
                            'device_id': device.deviceId,
                            'login_verifier': encodedVerifier,
                          }),
                        ),
                      ),
                      secretKey: device.signing.secretKey,
                    ),
                  )
                : null,
            newDevice: enroll
                ? device.registrationProof(
                    sodium,
                    accountId: preloginAccountId,
                    name: enrollmentName,
                  )
                : null,
          );
      AuthLoginResult loginResult;
      try {
        loginResult = await attempt(loadedIdentity, isNewDevice);
      } on ApiException catch (error) {
        // A device stored before the owner was recorded may also be someone
        // else's. Retry once as a fresh enrollment; a wrong password fails
        // again and nothing stored is replaced.
        if (isNewDevice ||
            !canEnrollByPassword ||
            deviceOwner != null ||
            error.code != 'AUTH_REQUIRED') {
          rethrow;
        }
        loadedIdentity.dispose();
        loadedIdentity = DeviceIdentity.create(sodium);
        isNewDevice = true;
        loginResult = await attempt(loadedIdentity, true);
      }
      // Persist only after the server accepted the password. MFA completion
      // needs the same identity, but no vault key is returned before MFA.
      if (isNewDevice) {
        await secureStore.saveDevice(client.baseUrl, loadedIdentity);
      }
      if (deviceOwner != preloginAccountId) {
        await secureStore.saveDeviceAccountId(
          client.baseUrl,
          preloginAccountId,
        );
      }
      verifier.fillRange(0, verifier.length, 0);
      verifier = null;
      if (loginResult is MfaLoginChallenge) {
        client.accessToken = null;
        return loginResult;
      }
      final loggedIn = (loginResult as AuthenticatedLogin).session;
      if (loggedIn.accountId != prelogin['account_id'] ||
          loggedIn.deviceId != loadedIdentity.deviceId) {
        client.accessToken = null;
        throw FormatException(currentL10n.theSignInResponseDoesntMatch);
      }

      _device = loadedIdentity;
      loadedIdentity = null;
      return loginResult;
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
      loadedIdentity?.dispose();
    }
  }

  Future<AuthSession> completeMfa({
    required String username,
    required MfaLoginChallenge challenge,
    required String code,
    required bool useRecoveryCode,
  }) async {
    DeviceIdentity? loadedIdentity;
    try {
      final prelogin = await client.prelogin(username.trim());
      _params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      loadedIdentity = await secureStore.loadDevice(client.baseUrl, crypto);
      if (loadedIdentity == null) {
        throw StateError(currentL10n.thisBrowserHasNoRegisteredDevice);
      }
      late final AuthSession loggedIn;
      try {
        loggedIn = await client.completeMfaLogin(
          challengeId: challenge.challengeId,
          totpCode: useRecoveryCode ? null : code,
          recoveryCode: useRecoveryCode ? code : null,
        );
      } on ApiException catch (error) {
        mfaChallengeRejected = error.code == 'AUTH_REQUIRED';
        rethrow;
      }
      if (loggedIn.deviceId != loadedIdentity.deviceId ||
          loggedIn.accountId != prelogin['account_id']) {
        client.accessToken = null;
        throw FormatException(currentL10n.theMfaSignInResponseDoesnt);
      }

      _device = loadedIdentity;
      loadedIdentity = null;
      return loggedIn;
    } finally {
      loadedIdentity?.dispose();
    }
  }
}
