import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';

/// Temporary owner of the keys obtained when resuming a locked session.
/// The workspace can take ownership only after all reads have succeeded.
class WorkspaceUnlock {
  WorkspaceUnlock(this.client, this.crypto, this.store);

  final ApiClient client;
  final VaultCrypto crypto;
  final ClientSecureStore store;
  DeviceIdentity? _device;
  Uint8List? _key;
  KdfParameters? _params;

  KdfParameters get params => _params!;

  Future<AccountProfile> load({
    required AuthSession auth,
    required String password,
    required Future<Map<String, dynamic>> Function(ApiClient) prelogin,
    required void Function() checkSession,
  }) async {
    final login = await prelogin(client);
    checkSession();
    if (login['account_id'] != null && login['account_id'] != auth.accountId) {
      throw FormatException(
        currentL10n.theCurrentAccountVerificationDetailsDont,
      );
    }
    _params = KdfParameters.fromJson(
      Map<String, dynamic>.from(login['kdf'] as Map),
    );
    final profile = await client.accountProfile();
    checkSession();
    if (profile.accountId != auth.accountId ||
        profile.deviceId != auth.deviceId) {
      throw FormatException(currentL10n.theAccountResponseDoesntMatchThe);
    }
    _key = await crypto.unwrapAccountKey(
      password: password,
      params: params,
      envelope: profile.accountKeyEnvelope,
    );
    checkSession();
    if (_key!.length != 32) {
      throw FormatException(currentL10n.invalidAccountKeyLength);
    }
    _device = await store.loadDevice(client.baseUrl, crypto);
    checkSession();
    if (_device?.deviceId != auth.deviceId) {
      throw FormatException(currentL10n.theCurrentDeviceKeyIsMissing);
    }
    return profile;
  }

  ({DeviceIdentity device, Uint8List key}) takeKeys() {
    final result = (device: _device!, key: _key!);
    _device = null;
    _key = null;
    return result;
  }

  void dispose() {
    _device?.dispose();
    _device = null;
    final key = _key;
    key?.fillRange(0, key.length, 0);
    _key = null;
    final salt = _params?.salt;
    salt?.fillRange(0, salt.length, 0);
    _params = null;
  }
}
