import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';

/// Bind a reauthentication to the signed-in account, including after a rename.
Future<T> withAccountVerifier<T>({
  required ApiClient client,
  required String accountId,
  required VaultCrypto crypto,
  required String password,
  required Future<Map<String, dynamic>> Function(ApiClient) prelogin,
  required Future<T> Function(ApiClient client, String verifier) action,
}) async {
  KdfParameters? params;
  Uint8List? verifierBytes;
  try {
    final response = await prelogin(client);
    if (response['account_id'] != accountId) {
      throw FormatException(
        currentL10n.theCurrentAccountVerificationDetailsDont,
      );
    }
    params = KdfParameters.fromJson(
      Map<String, dynamic>.from(response['kdf'] as Map),
    );
    verifierBytes = await crypto.deriveLoginVerifier(password, params);
    return await action(client, encodeBase64Url(verifierBytes));
  } finally {
    verifierBytes?.fillRange(0, verifierBytes.length, 0);
    params?.salt.fillRange(0, params.salt.length, 0);
  }
}
