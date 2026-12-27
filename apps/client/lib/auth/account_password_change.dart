import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';

class _PendingAccountPasswordChange {
  const _PendingAccountPasswordChange({
    required this.accountId,
    required this.deviceId,
    required this.previousCredentialVersion,
    required this.operationId,
    required this.request,
  });

  final String accountId;
  final String deviceId;
  final int previousCredentialVersion;
  final String operationId;
  final Map<String, Object?> request;
}

/// Keeps the original immutable request on uncertain outcomes. Never derive
/// another envelope or operation ID for a retry.
class AccountPasswordChange {
  AccountPasswordChange({
    required this.crypto,
    required this.requireApi,
    required this.preloginCurrentAccount,
    required this.onCommitted,
  });

  final VaultCrypto crypto;
  final ApiClient Function() requireApi;
  final Future<Map<String, dynamic>> Function(ApiClient) preloginCurrentAccount;
  final Future<void> Function(ApiClient, AccountProfile, PasswordChangeReceipt)
  onCommitted;

  _PendingAccountPasswordChange? _pending;
  bool get hasPending => _pending != null;
  void clear() => _pending = null;

  Future<void> change({
    required AccountProfile currentAccount,
    required AuthSession currentSession,
    required String currentPassword,
    required String newPassword,
    required void Function() onPrepared,
  }) async {
    final sodium = crypto.sodium;
    KdfParameters? currentParams;
    KdfParameters? newParams;
    Uint8List? currentVerifier;
    Uint8List? newVerifier;
    Uint8List? accountKey;
    try {
      final client = requireApi();
      final prelogin = await preloginCurrentAccount(client);
      if (prelogin['account_id'] != currentAccount.accountId) {
        throw FormatException(currentL10n.thisAccountNameDoesntMatchThe);
      }
      currentParams = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      currentVerifier = await crypto.deriveLoginVerifier(
        currentPassword,
        currentParams,
      );
      try {
        accountKey = await crypto.unwrapAccountKey(
          password: currentPassword,
          params: currentParams,
          envelope: currentAccount.accountKeyEnvelope,
        );
      } catch (_) {
        throw FormatException(currentL10n.theCurrentMasterPasswordOrAccount);
      }
      if (accountKey.length != 32) {
        throw FormatException(currentL10n.invalidAccountKeyLengthTheMaster);
      }

      newParams = KdfParameters.defaults(sodium);
      newVerifier = await crypto.deriveLoginVerifier(newPassword, newParams);
      final newEnvelope = await crypto.wrapAccountKey(
        password: newPassword,
        params: newParams,
        accountKey: accountKey,
      );
      final operationId = const Uuid().v4().toLowerCase();
      final request = Map<String, Object?>.unmodifiable({
        'operation_id': operationId,
        'current_login_verifier': encodeBase64Url(currentVerifier),
        'new_kdf': Map<String, Object?>.unmodifiable(newParams.toJson()),
        'new_login_verifier': encodeBase64Url(newVerifier),
        'account_key_envelope': Map<String, Object?>.unmodifiable(
          Map<String, Object?>.from(newEnvelope),
        ),
      });
      final pending = _PendingAccountPasswordChange(
        accountId: currentAccount.accountId,
        deviceId: currentSession.deviceId,
        previousCredentialVersion: currentAccount.accountKeyEnvelopeVersion,
        operationId: operationId,
        request: request,
      );
      _pending = pending;
      onPrepared();
      await _submit(pending);
    } finally {
      currentVerifier?.fillRange(0, currentVerifier.length, 0);
      newVerifier?.fillRange(0, newVerifier.length, 0);
      accountKey?.fillRange(0, accountKey.length, 0);
      if (currentParams != null) {
        currentParams.salt.fillRange(0, currentParams.salt.length, 0);
      }
      if (newParams != null) {
        newParams.salt.fillRange(0, newParams.salt.length, 0);
      }
    }
  }

  /// Capture before notifying listeners, then check ownership again on send.
  Future<void> Function() retryFor(String? accountId, String? deviceId) {
    final pending = _pending;
    if (pending == null) {
      throw StateError(currentL10n.theresNoMasterPasswordChangeWaiting);
    }
    if (accountId != pending.accountId || deviceId != pending.deviceId) {
      throw StateError(currentL10n.theSignedInAccountChangedSign);
    }
    return () => _submit(pending);
  }

  Future<void> _submit(_PendingAccountPasswordChange pending) async {
    if (!identical(_pending, pending)) {
      throw StateError(currentL10n.thePendingMasterPasswordChangeRequest);
    }
    final apiClient = requireApi();
    final receipt = await apiClient.changePassword(pending.request);
    if (receipt.operationId != pending.operationId ||
        receipt.credentialVersion <= pending.previousCredentialVersion) {
      throw FormatException(currentL10n.theServerReturnedAnInvalidMaster);
    }
    final refreshedProfile = await apiClient.accountProfile();
    if (refreshedProfile.accountId != pending.accountId ||
        refreshedProfile.deviceId != pending.deviceId ||
        refreshedProfile.accountKeyEnvelopeVersion !=
            receipt.credentialVersion) {
      throw FormatException(currentL10n.theMasterPasswordWasCommittedBut);
    }
    if (!identical(_pending, pending)) {
      throw StateError(currentL10n.thePendingMasterPasswordChangeRequest);
    }
    _pending = null;
    await onCommitted(apiClient, refreshedProfile, receipt);
  }
}
