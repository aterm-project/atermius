import 'dart:convert';
import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../vault/vault_key_store.dart';

typedef ActiveAccountState = ({
  ApiClient? client,
  AuthSession? session,
  Object scope,
  bool inWorkspace,
  bool workspaceLocked,
  bool isInstanceAdmin,
});

/// Token rotation may replace the session, but a change of account, device,
/// server or sign-in scope invalidates both the result and any pending retry.
class ActiveAccountRequests {
  const ActiveAccountRequests({
    required this.live,
    required this.refreshSession,
  });

  final ActiveAccountState Function() live;
  final Future<bool> Function() refreshSession;

  Future<T> run<T>(
    Future<T> Function(ApiClient client) request, {
    bool requiresInstanceAdmin = false,
    bool allowLockedWorkspace = false,
  }) async {
    final initial = live();
    final client = initial.client;
    if (client == null) {
      throw StateError(currentL10n.configureTheServerAddressFirst);
    }
    final current = initial.session;
    void requireActiveAccount() {
      final state = live();
      if (current == null ||
          !identical(state.client, client) ||
          state.scope != initial.scope ||
          state.session?.accountId != current.accountId ||
          state.session?.deviceId != current.deviceId ||
          !state.inWorkspace ||
          (state.workspaceLocked && !allowLockedWorkspace)) {
        throw StateError(currentL10n.theSignInStateExpiredSign);
      }
      if (requiresInstanceAdmin && !state.isInstanceAdmin) {
        throw StateError(currentL10n.theCurrentAccountDoesntHaveInstance);
      }
    }

    requireActiveAccount();
    late final T result;
    try {
      result = await request(client);
    } on ApiException catch (error) {
      if (error.statusCode != 401 || error.code != 'AUTH_REQUIRED') rethrow;
      requireActiveAccount();
      if (!await refreshSession()) rethrow;
      requireActiveAccount();
      final retried = await request(client);
      requireActiveAccount();
      return retried;
    }
    requireActiveAccount();
    return result;
  }
}

typedef CliEnrollmentContext = ({
  String? accountId,
  DeviceIdentity? approver,
  String? serverSpaceId,
  Iterable<VaultDescriptor> vaults,
  Map<String, Map<String, Uint8List>> epochKeys,
  int maxRecordSchema,
  List<int> attachmentManifestVersions,
  int maxAttachmentBytes,
});

class CliDeviceApproval {
  const CliDeviceApproval({
    required this.requests,
    required this.crypto,
    required this.enrollmentContext,
  });

  final ActiveAccountRequests requests;
  final VaultCrypto crypto;
  final CliEnrollmentContext Function() enrollmentContext;

  Future<Map<String, dynamic>> inspect(String code) => requests.run(
    (api) => api.post('/api/v1/auth/cli-device/inspect', {'user_code': code}),
    allowLockedWorkspace: true,
  );

  Future<void> approve({
    required String loginId,
    required String code,
    String? deviceName,
    String? encryptionPublicKey,
  }) async {
    // Prepare once so a token refresh resubmits the same certified identity.
    final body = <String, Object?>{
      'login_id': loginId,
      'user_code': code,
      if (encryptionPublicKey != null)
        ..._enroll(loginId, deviceName ?? 'Linux CLI', encryptionPublicKey),
    };
    await requests.run(
      (api) => api.post('/api/v1/auth/cli-device/approve', body),
      allowLockedWorkspace: encryptionPublicKey == null,
    );
  }

  String _signature(Map<String, Object?> payload, DeviceIdentity signer) =>
      encodeBase64Url(
        crypto.sodium.crypto.sign.detached(
          message: utf8.encode(canonicalJson(payload)),
          secretKey: signer.signing.secretKey,
        ),
      );

  Map<String, Object?> _enroll(
    String loginId,
    String deviceName,
    String encryptionPublicKey,
  ) {
    if (requests.live().workspaceLocked) {
      throw StateError(currentL10n.unlockTheVaultFirst);
    }
    final context = enrollmentContext();
    final accountId = context.accountId;
    final approver = context.approver;
    if (accountId == null || approver == null) {
      throw StateError(currentL10n.unlockTheVaultFirst);
    }
    final recipient = decodeBase64Url(encryptionPublicKey);
    if (recipient.length != 32) {
      throw const FormatException('Invalid terminal encryption key.');
    }
    final sodium = crypto.sodium;
    final device = DeviceIdentity.create(sodium);
    try {
      final proof = device.registrationProof(
        sodium,
        accountId: accountId,
        name: deviceName,
      )..remove('account_id');
      final certificate = _signature({
        'account_id': accountId,
        'approver_device_id': approver.deviceId,
        'device': proof,
      }, approver);
      final envelopes = <Map<String, Object?>>[];
      final vaults = <Map<String, Object?>>[];
      for (final vault in context.vaults) {
        if (vault.status != 'active') continue;
        final keys = <Map<String, Object?>>[];
        for (final held in vault.keyEnvelopes) {
          if (held['recipient_device_id'] != approver.deviceId) continue;
          final epoch = held['key_epoch'].toString();
          final membership = held['membership_version'].toString();
          final key =
              context.epochKeys[vault.id]?[vaultVersionKey(epoch, membership)];
          if (key == null) {
            throw StateError(currentL10n.thisDeviceDoesntHaveKeysFor);
          }
          envelopes.add(
            crypto.createDeviceKeyEnvelope(
              vaultId: vault.id,
              vaultKey: key,
              keyEpoch: int.parse(epoch),
              membershipVersion: int.parse(membership),
              recipientDeviceId: device.deviceId,
              recipientEncryptionPublicKey: device.encryption.publicKey,
              signer: approver,
            ),
          );
          keys.add({
            'key_epoch': epoch,
            'membership_version': membership,
            'key': encodeBase64Url(key),
          });
        }
        vaults.add({'vault_id': vault.id, 'keys': keys});
      }
      final capability = <String, Object?>{
        'account_id': accountId,
        'device_id': device.deviceId,
        'revision': 1,
        'max_record_schema': context.maxRecordSchema,
        'host_attachment_manifest_versions': context.attachmentManifestVersions,
        'max_attachment_bytes': context.maxAttachmentBytes,
      };
      final enrollment = {
        'device': proof,
        'approver_device_id': approver.deviceId,
        'certificate_signature': certificate,
        'vault_key_envelopes': envelopes,
        'capability_report': {
          ...capability,
          'signature': _signature(capability, device),
        },
      };
      final clear = utf8.encode(
        canonicalJson({
          'format': 'atermius-cli-access-v1',
          'login_id': loginId,
          'account_id': accountId,
          'server_space_id': context.serverSpaceId!,
          'device': device.toStorageJson(),
          'vaults': vaults,
        }),
      );
      try {
        return {
          'enrollment': enrollment,
          'cli_bundle': encodeBase64Url(
            sodium.crypto.box.seal(message: clear, publicKey: recipient),
          ),
        };
      } finally {
        clear.fillRange(0, clear.length, 0);
      }
    } finally {
      device.dispose();
    }
  }
}
