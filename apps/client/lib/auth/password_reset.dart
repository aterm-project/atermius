import 'dart:convert';
import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../storage/secure_store.dart';

const passwordResetCapability = 'admin_password_reset_v1';
const directPasswordCapability = 'admin_set_password_v1';

bool isPasswordResetCode(String value) =>
    RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(value);

class ResetDeviceRequired implements Exception {
  const ResetDeviceRequired();
}

/// Shared by administrator-set passwords and user-completed resets. Only
/// the client-derived verifier and encrypted account key leave this device.
Future<Map<String, Object?>> newPasswordCredentials(
  VaultCrypto crypto,
  String password,
) async {
  final params = KdfParameters.defaults(crypto.sodium);
  final accountKey = crypto.randomBytes(32);
  Uint8List? verifier;
  try {
    verifier = await crypto.deriveLoginVerifier(password, params);
    return {
      'new_kdf': params.toJson(),
      'new_login_verifier': encodeBase64Url(verifier),
      'account_key_envelope': await crypto.wrapAccountKey(
        password: password,
        params: params,
        accountKey: accountKey,
      ),
    };
  } finally {
    accountKey.fillRange(0, accountKey.length, 0);
    verifier?.fillRange(0, verifier.length, 0);
  }
}

/// A reset never enrolls a device. Its existing Vault envelopes are the
/// source of the new password keyring on the first ordinary sign-in.
Future<void> resetPasswordOnDevice({
  required ApiClient client,
  required VaultCrypto crypto,
  required ClientSecureStore store,
  required String username,
  required String code,
  required String password,
  required bool Function() isCurrent,
}) async {
  final device = await store.loadDevice(client.baseUrl, crypto);
  if (device == null) throw const ResetDeviceRequired();
  try {
    // A valid signing key alone says nothing about whether this installation
    // still has the private key needed to open its sealed Vault envelopes.
    final derived = crypto.sodium.crypto.scalarmult.base(
      n: device.encryption.secretKey,
    );
    if (encodeBase64Url(derived) != device.encryptionPublicKey) {
      throw const ResetDeviceRequired();
    }
    final owner = await store.deviceAccountId(client.baseUrl);
    final prelogin = await client.prelogin(username);
    final id = prelogin['account_id'] as String;
    if (owner != null && owner != id) throw const ResetDeviceRequired();
    if (!isCurrent()) return;
    final reset = {
      'account_id': id,
      'device_id': device.deviceId,
      'encryption_public_key': device.encryptionPublicKey,
      'reset_code': code,
      ...await newPasswordCredentials(crypto, password),
    };
    final payload = canonicalJson({
      'protocol': passwordResetCapability,
      'reset': reset,
    });
    final signature = crypto.sodium.crypto.sign.detached(
      message: Uint8List.fromList(utf8.encode(payload)),
      secretKey: device.signing.secretKey,
    );
    if (!isCurrent()) return;
    final result = await client.postPublic('/api/v1/auth/password-reset', {
      'reset': reset,
      'signature': encodeBase64Url(signature),
    });
    if (result['status'] != 'reset' || result['account_id'] != id) {
      throw const FormatException('Invalid password reset receipt');
    }
  } finally {
    device.dispose();
  }
}
