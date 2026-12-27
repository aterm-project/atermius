import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';

/// A single deletion or cancellation. Server acceptance and validity of the
/// receipt are separate facts. An accepted request always requires sign-out.
class AccountDeletionRequest {
  AccountDeletionRequest(this.crypto, {this.checkCurrent});
  final void Function()? checkCurrent;
  final VaultCrypto crypto;

  bool _accepted = false;
  bool get accepted => _accepted;
  AccountDeletionState? _lifecycle;
  AccountDeletionState? get lifecycle => _lifecycle;

  Future<AccountDeletionState> schedule({
    required ApiClient client,
    required String normalizedUsername,
    required String password,
    required String accountId,
    required Future<Map<String, dynamic>> Function(ApiClient)? prelogin,
  }) async {
    KdfParameters? params;
    Uint8List? verifier;
    try {
      final responseData = prelogin == null
          ? await client.prelogin(normalizedUsername)
          : await prelogin(client);
      if (responseData['account_id'] != accountId) {
        throw FormatException(currentL10n.thisAccountNameDoesntMatchThe);
      }
      checkCurrent?.call();
      params = KdfParameters.fromJson(
        Map<String, dynamic>.from(responseData['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(password, params);
      checkCurrent?.call();
      final response = await client.deleteAccount({
        'login_verifier': encodeBase64Url(verifier),
      });
      // A successful HTTP response means the server has already revoked this
      // session, even if its lifecycle DTO is malformed.
      final lifecycle = _accept(response);
      if (lifecycle.status != 'deleting' ||
          !lifecycle.canCancel ||
          !_validRfc3339(lifecycle.requestedAt) ||
          !_validRfc3339(lifecycle.purgeAfter)) {
        throw FormatException(currentL10n.theServerAcceptedTheDeletionRequest2);
      }
      return lifecycle;
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
      params?.salt.fillRange(0, params.salt.length, 0);
    }
  }

  Future<AccountDeletionState> cancel({
    required ApiClient client,
    required String normalizedUsername,
    required String password,
  }) async {
    KdfParameters? params;
    Uint8List? verifier;
    try {
      final prelogin = await client.prelogin(normalizedUsername);
      checkCurrent?.call();
      params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(password, params);
      checkCurrent?.call();
      final response = await client.cancelAccountDeletion(
        username: normalizedUsername,
        body: {'login_verifier': encodeBase64Url(verifier)},
      );
      final lifecycle = _accept(response);
      if (lifecycle.status != 'active' ||
          lifecycle.requestedAt != null ||
          lifecycle.purgeAfter != null ||
          lifecycle.canCancel) {
        throw FormatException(currentL10n.theAccountRevocationStateReturnedBy);
      }
      return lifecycle;
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
      params?.salt.fillRange(0, params.salt.length, 0);
    }
  }

  AccountDeletionState _accept(Map<String, dynamic> response) {
    _accepted = true;
    return _lifecycle = AccountDeletionState.fromJson(response);
  }

  bool _validRfc3339(String? value) =>
      value != null && DateTime.tryParse(value)?.isUtc == true;
}
