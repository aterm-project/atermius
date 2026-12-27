import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';

/// Device and account key transfer at different workspace load barriers.
/// Anything not transferred is still owned by the registration.
class RegisteredAccount {
  RegisteredAccount._(
    this.session,
    this.params,
    this._device,
    this._accountKey,
  );

  final AuthSession session;
  final KdfParameters params;
  DeviceIdentity? _device;
  Uint8List? _accountKey;

  DeviceIdentity takeDevice() {
    final device = _device!;
    _device = null;
    return device;
  }

  Uint8List takeAccountKey() {
    final key = _accountKey!;
    _accountKey = null;
    return key;
  }

  void dispose() {
    _device?.dispose();
    _device = null;
    final key = _accountKey;
    key?.fillRange(0, key.length, 0);
    _accountKey = null;
  }
}

Future<RegisteredAccount> registerAccount({
  required ApiClient client,
  required VaultCrypto crypto,
  required ClientSecureStore secureStore,
  required InstanceInfo instanceInfo,
  required String username,
  required String password,
  required String? bootstrapToken,
  required String? instanceInvitationToken,
  required String deviceName,
  required String vaultName,
}) async {
  final sodium = crypto.sodium;
  DeviceIdentity? newIdentity;
  InitialVaultMaterial? initialVault;
  Uint8List? loginVerifier;
  Uint8List? accountKey;
  try {
    final params = KdfParameters.defaults(sodium);
    final accountId = const Uuid().v4();
    newIdentity = DeviceIdentity.create(sodium);
    loginVerifier = await crypto.deriveLoginVerifier(password, params);
    accountKey = crypto.randomBytes(32);
    final accountEnvelope = await crypto.wrapAccountKey(
      password: password,
      params: params,
      accountKey: accountKey,
    );
    final createdVault = await crypto.createInitialVault(
      accountId: accountId,
      name: vaultName.trim().isEmpty
          ? currentL10n.personalVault
          : vaultName.trim(),
      identity: newIdentity,
    );
    initialVault = createdVault;
    final registered = await client.register(
      accountId: accountId,
      username: username.trim(),
      bootstrapToken: instanceInfo.setupRequired
          ? bootstrapToken!.trim()
          : null,
      instanceInvitationToken: instanceInfo.setupRequired
          ? null
          : instanceInvitationToken!.trim(),
      kdf: params.toJson(),
      loginVerifier: encodeBase64Url(loginVerifier),
      accountKeyEnvelope: accountEnvelope,
      device: newIdentity.registrationProof(
        sodium,
        accountId: accountId,
        name: deviceName,
      ),
      initialVault: {
        ...createdVault.payload,
        'key_envelope': {
          ...Map<String, Object?>.from(
            createdVault.payload['key_envelope'] as Map,
          ),
          'password_envelope': await crypto.wrapPasswordVaultKey(
            accountKey: accountKey,
            accountId: accountId,
            vaultId: createdVault.vaultId,
            keyEpoch: 1,
            vaultKey: createdVault.vaultKey,
          ),
        },
      },
    );
    loginVerifier.fillRange(0, loginVerifier.length, 0);
    loginVerifier = null;
    await secureStore.saveDevice(client.baseUrl, newIdentity);

    final result = RegisteredAccount._(
      registered,
      params,
      newIdentity,
      accountKey,
    );
    newIdentity = null;
    accountKey = null;
    return result;
  } finally {
    loginVerifier?.fillRange(0, loginVerifier.length, 0);
    accountKey?.fillRange(0, accountKey.length, 0);
    final createdVault = initialVault;
    if (createdVault != null) {
      createdVault.vaultKey.fillRange(0, createdVault.vaultKey.length, 0);
    }
    newIdentity?.dispose();
  }
}
