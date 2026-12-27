import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../crypto/account_recovery_crypto.dart'
    hide decodeBase64Url, encodeBase64Url;
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'key_comparison.dart';

const _uuid = Uuid();

class AccountRecoverySetupResult {
  const AccountRecoverySetupResult({
    required this.recoveryCode,
    required this.status,
    required this.coveredContexts,
    required this.requiredContexts,
  });

  final String recoveryCode;
  final String status;
  final int coveredContexts;
  final int requiredContexts;
}

/// Manages the signed-in account's recovery identity and its vault coverage.
/// Epoch keys are borrowed from the workspace and never retained here.
class AccountRecoverySettings {
  AccountRecoverySettings({
    required this.crypto,
    required this.recoveryCrypto,
    required this.keysForVault,
  });

  final VaultCrypto crypto;
  final AccountRecoveryCrypto recoveryCrypto;
  final Map<String, Uint8List>? Function(String vaultId) keysForVault;

  RecoveryIdentity? _recoveryIdentity;
  String status = 'disabled';
  List<AccountRecoveryContext> requiredContexts = const [];
  List<AccountRecoveryContext> presentContexts = const [];

  /// Logout may have to wait for in-flight operations before disposal.
  RecoveryIdentity? detachIdentity() {
    final previous = _recoveryIdentity;
    _recoveryIdentity = null;
    return previous;
  }

  void clear() {
    _recoveryIdentity?.dispose();
    _recoveryIdentity = null;
    requiredContexts = const [];
    presentContexts = const [];
    status = 'disabled';
  }

  Future<void> refresh({
    required ApiClient currentApi,
    required AuthSession auth,
    required DeviceIdentity currentIdentity,
    required Uint8List currentAccountKey,
    required InstanceInfo? Function() instance,
    required bool Function() sessionIsCurrent,
    required bool Function() apiIsCurrent,
    required void Function() onChanged,
  }) async {
    final snapshot = await currentApi.accountRecoveryContexts();
    if (!sessionIsCurrent() || !apiIsCurrent()) return;
    requiredContexts = snapshot.required;
    presentContexts = snapshot.present;
    status = snapshot.status;
    if (snapshot.status == 'disabled') {
      clear();
      status = 'disabled';
      onChanged();
      return;
    }
    final envelope = snapshot.identityEnvelope;
    if (snapshot.generation < 1 || envelope == null) {
      throw FormatException(currentL10n.recoveryIdentityEnvelopeIsMissing);
    }
    RecoveryIdentity? opened;
    try {
      opened = await recoveryCrypto.openIdentityWithAccountKey(
        envelope: envelope,
        accountKey: currentAccountKey,
        accountId: auth.accountId,
        instanceId: instance()?.instanceId ?? '',
        serverSpaceId: instance()?.serverSpaceId ?? '',
        generation: snapshot.generation,
      );
      if (snapshot.recoveryPublicSigningKey != opened.signingPublicKey ||
          snapshot.recoveryPublicEncryptionKey != opened.encryptionPublicKey) {
        throw FormatException(currentL10n.recoveryDescriptorPublicKeysDoNot);
      }
      final expectedDescriptorHash = await recoveryCrypto
          .recoveryDescriptorHash(
            accountId: auth.accountId,
            instanceId: instance()?.instanceId ?? '',
            serverSpaceId: instance()?.serverSpaceId ?? '',
            generation: snapshot.generation,
            signingPublicKey: opened.signingPublicKey,
            encryptionPublicKey: opened.encryptionPublicKey,
          );
      if (snapshot.descriptorHash != expectedDescriptorHash) {
        throw FormatException(currentL10n.recoveryDescriptorHashIsInvalid);
      }
      final old = _recoveryIdentity;
      _recoveryIdentity = opened;
      opened = null;
      old?.dispose();
    } finally {
      opened?.dispose();
    }
    final recoveryIdentity = _recoveryIdentity!;
    final presentKeys = snapshot.present.map((item) => item.logicalKey).toSet();
    final keyEnvelopes = <Map<String, Object?>>[];
    for (final required in snapshot.required) {
      if (presentKeys.contains(required.logicalKey)) continue;
      final versions = keysForVault(required.vaultId);
      if (versions == null) continue;
      final candidates = versions.entries
          .where((entry) => entry.key.startsWith('${required.keyEpoch}:'))
          .map((entry) => entry.value)
          .toList(growable: false);
      if (candidates.isEmpty) continue;
      final vaultKey = candidates.first;
      if (candidates
          .skip(1)
          .any((candidate) => !constantTimeBytesEqual(vaultKey, candidate))) {
        continue;
      }
      keyEnvelopes.add(
        await recoveryCrypto.buildKeyEnvelope(
          identity: recoveryIdentity,
          uploaderDeviceId: currentIdentity.deviceId,
          vaultId: required.vaultId,
          keyEpoch: required.keyEpoch,
          vaultKey: vaultKey,
        ),
      );
    }
    if (keyEnvelopes.isNotEmpty &&
        sessionIsCurrent() &&
        identical(_recoveryIdentity, recoveryIdentity)) {
      final descriptorHash = await recoveryCrypto.recoveryDescriptorHash(
        accountId: recoveryIdentity.accountId,
        instanceId: recoveryIdentity.instanceId,
        serverSpaceId: recoveryIdentity.serverSpaceId,
        generation: recoveryIdentity.generation,
        signingPublicKey: recoveryIdentity.signingPublicKey,
        encryptionPublicKey: recoveryIdentity.encryptionPublicKey,
      );
      final result = await currentApi.uploadAccountRecoveryKeyEnvelopes({
        'operation_id': _uuid.v4().toLowerCase(),
        'recovery_generation': recoveryIdentity.generation,
        'recovery_descriptor_hash': descriptorHash,
        'key_envelopes': keyEnvelopes,
      });
      final reportedStatus = result['recovery_status'];
      if (reportedStatus is String &&
          const {'current', 'stale', 'incomplete'}.contains(reportedStatus)) {
        status = reportedStatus;
      }
      final newlyPresent = keyEnvelopes
          .map((item) => '${item['vault_id']}:${item['key_epoch']}')
          .toSet();
      final covered = presentKeys.union(newlyPresent);
      if (snapshot.required.every(
        (item) => covered.contains(item.logicalKey),
      )) {
        status = 'current';
      } else {
        status = 'stale';
      }
      presentContexts = [
        ...snapshot.present,
        ...keyEnvelopes.map(
          (item) => AccountRecoveryContext(
            vaultId: item['vault_id']! as String,
            keyEpoch: item['key_epoch']! as int,
          ),
        ),
      ];
    }
    onChanged();
  }

  Future<AccountRecoverySetupResult> configure({
    required ApiClient client,
    required AccountProfile currentAccount,
    required DeviceIdentity currentDevice,
    required Uint8List accountKey,
    required InstanceInfo instanceInfo,
    required String currentPassword,
    required Future<Map<String, dynamic>> Function(ApiClient)
    preloginCurrentAccount,
    required void Function() onInstalled,
  }) async {
    final sodium = crypto.sodium;
    KdfParameters? params;
    Uint8List? verifier;
    RecoveryIdentity? nextIdentity;
    RecoveryIdentity? oldIdentity;
    var installed = false;
    try {
      final prelogin = await preloginCurrentAccount(client);
      if (prelogin['account_id'] != currentAccount.accountId) {
        throw FormatException(
          currentL10n.theCurrentAccountVerificationDetailsDont,
        );
      }
      params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(currentPassword, params);
      final snapshot = await client.accountRecoveryContexts();
      if (snapshot.status != 'disabled') {
        if (snapshot.generation < 1) {
          throw FormatException(currentL10n.theEnabledRecoveryIdentityHasAn);
        }
        oldIdentity = _recoveryIdentity;
        if (oldIdentity == null ||
            oldIdentity.generation != snapshot.generation) {
          final oldEnvelope = snapshot.identityEnvelope;
          if (oldEnvelope == null) {
            throw FormatException(currentL10n.theServerIsMissingTheExisting);
          }
          oldIdentity = await recoveryCrypto.openIdentityWithAccountKey(
            envelope: oldEnvelope,
            accountKey: accountKey,
            accountId: currentAccount.accountId,
            instanceId: instanceInfo.instanceId,
            serverSpaceId: instanceInfo.serverSpaceId,
            generation: snapshot.generation,
          );
        }
        final oldDescriptorHash = await recoveryCrypto.recoveryDescriptorHash(
          accountId: oldIdentity.accountId,
          instanceId: oldIdentity.instanceId,
          serverSpaceId: oldIdentity.serverSpaceId,
          generation: oldIdentity.generation,
          signingPublicKey: oldIdentity.signingPublicKey,
          encryptionPublicKey: oldIdentity.encryptionPublicKey,
        );
        if (snapshot.recoveryPublicSigningKey != oldIdentity.signingPublicKey ||
            snapshot.recoveryPublicEncryptionKey !=
                oldIdentity.encryptionPublicKey ||
            snapshot.descriptorHash != oldDescriptorHash) {
          throw FormatException(
            currentL10n.theExistingRecoveryDescriptorDoesNot,
          );
        }
      } else if (snapshot.identityEnvelope != null ||
          snapshot.recoveryPublicSigningKey != null ||
          snapshot.recoveryPublicEncryptionKey != null ||
          snapshot.descriptorHash != null ||
          snapshot.present.isNotEmpty ||
          snapshot.keyEnvelopes.isNotEmpty) {
        throw FormatException(
          currentL10n.aDisabledRecoveryAccountReturnedActive,
        );
      }
      final nextGeneration = snapshot.generation + 1;
      nextIdentity = recoveryCrypto.createIdentity(
        accountId: currentAccount.accountId,
        instanceId: instanceInfo.instanceId,
        serverSpaceId: instanceInfo.serverSpaceId,
        generation: nextGeneration,
      );
      final recoveryCode = recoveryCrypto.createRecoveryCode();
      final codeEnvelope = await recoveryCrypto.sealIdentityWithRecoveryCode(
        identity: nextIdentity,
        recoveryCode: recoveryCode,
      );
      final identityEnvelope = await recoveryCrypto.sealIdentityWithAccountKey(
        identity: nextIdentity,
        accountKey: accountKey,
      );
      final keyEnvelopes = await _buildRecoveryBoxesForSetup(
        snapshot: snapshot,
        nextIdentity: nextIdentity,
        oldIdentity: oldIdentity,
        deviceId: currentDevice.deviceId,
      );
      final nextDescriptorHash = await recoveryCrypto.recoveryDescriptorHash(
        accountId: nextIdentity.accountId,
        instanceId: nextIdentity.instanceId,
        serverSpaceId: nextIdentity.serverSpaceId,
        generation: nextIdentity.generation,
        signingPublicKey: nextIdentity.signingPublicKey,
        encryptionPublicKey: nextIdentity.encryptionPublicKey,
      );
      final codeEnvelopeHash = await recoveryCrypto.sha256Hex(
        Uint8List.fromList(utf8.encode(canonicalJson(codeEnvelope))),
      );
      final identityEnvelopeHash = await recoveryCrypto.sha256Hex(
        Uint8List.fromList(utf8.encode(canonicalJson(identityEnvelope))),
      );
      final selfProof = recoveryCrypto.detachedSignature(
        identity: nextIdentity,
        payload: {
          'protocol': 'atermius-account-recovery-identity-v1',
          'account_id': nextIdentity.accountId,
          'instance_id': nextIdentity.instanceId,
          'server_space_id': nextIdentity.serverSpaceId,
          'recovery_generation': nextIdentity.generation,
          'recovery_descriptor_hash': nextDescriptorHash,
          'recovery_envelope_sha256': codeEnvelopeHash,
          'recovery_identity_envelope_sha256': identityEnvelopeHash,
        },
      );
      String? previousProof;
      if (oldIdentity != null) {
        final oldDescriptorHash = await recoveryCrypto.recoveryDescriptorHash(
          accountId: oldIdentity.accountId,
          instanceId: oldIdentity.instanceId,
          serverSpaceId: oldIdentity.serverSpaceId,
          generation: oldIdentity.generation,
          signingPublicKey: oldIdentity.signingPublicKey,
          encryptionPublicKey: oldIdentity.encryptionPublicKey,
        );
        previousProof = encodeBase64Url(
          recoveryCrypto.detachedSignature(
            identity: oldIdentity,
            payload: {
              'protocol': 'atermius-account-recovery-rotate-v1',
              'account_id': oldIdentity.accountId,
              'instance_id': oldIdentity.instanceId,
              'server_space_id': oldIdentity.serverSpaceId,
              'old_recovery_generation': oldIdentity.generation,
              'new_recovery_generation': nextIdentity.generation,
              'old_recovery_descriptor_hash': oldDescriptorHash,
              'new_recovery_descriptor_hash': nextDescriptorHash,
            },
          ),
        );
      }
      final unsigned = <String, Object?>{
        'operation_id': _uuid.v4().toLowerCase(),
        'current_login_verifier': encodeBase64Url(verifier),
        'recovery_generation': nextGeneration,
        'recovery_public_signing_key': nextIdentity.signingPublicKey,
        'recovery_public_encryption_key': nextIdentity.encryptionPublicKey,
        'recovery_identity_proof_signature': encodeBase64Url(selfProof),
        'previous_recovery_signature': ?previousProof,
        'recovery_envelope': codeEnvelope,
        'recovery_identity_envelope': identityEnvelope,
        'key_envelopes': keyEnvelopes,
      };
      final proof = sodium.crypto.sign.detached(
        message: Uint8List.fromList(utf8.encode(canonicalJson(unsigned))),
        secretKey: currentDevice.signing.secretKey,
      );
      final receipt = await client.configureAccountRecovery({
        ...unsigned,
        'proof_signature': encodeBase64Url(proof),
      });
      if (receipt['recovery_generation'] != nextGeneration ||
          !const {
            'current',
            'stale',
            'incomplete',
          }.contains(receipt['recovery_status'])) {
        throw FormatException(currentL10n.theServerReturnedAnInvalidRecovery);
      }
      final previousIdentity = _recoveryIdentity;
      _recoveryIdentity = nextIdentity;
      nextIdentity = null;
      if (!identical(previousIdentity, oldIdentity)) {
        previousIdentity?.dispose();
      }
      if (!identical(oldIdentity, _recoveryIdentity)) oldIdentity?.dispose();
      status = receipt['recovery_status'] as String;
      requiredContexts = snapshot.required;
      presentContexts = keyEnvelopes
          .map(
            (item) => AccountRecoveryContext(
              vaultId: item['vault_id']! as String,
              keyEpoch: item['key_epoch']! as int,
            ),
          )
          .toList(growable: false);
      installed = true;
      onInstalled();
      return AccountRecoverySetupResult(
        recoveryCode: recoveryCode,
        status: status,
        coveredContexts: keyEnvelopes.length,
        requiredContexts: snapshot.required.length,
      );
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
      params?.salt.fillRange(0, params.salt.length, 0);
      nextIdentity?.dispose();
      if (!installed && !identical(oldIdentity, _recoveryIdentity)) {
        oldIdentity?.dispose();
      }
    }
  }

  Future<List<Map<String, Object?>>> _buildRecoveryBoxesForSetup({
    required AccountRecoveryContexts snapshot,
    required RecoveryIdentity nextIdentity,
    required RecoveryIdentity? oldIdentity,
    required String deviceId,
  }) async {
    final oldBoxes = <String, List<Map<String, dynamic>>>{};
    for (final box in snapshot.keyEnvelopes) {
      final vaultId = box['vault_id'];
      final epoch = box['key_epoch'];
      if (vaultId is String && epoch is num) {
        oldBoxes.putIfAbsent('$vaultId:${epoch.toInt()}', () => []).add(box);
      }
    }
    final output = <Map<String, Object?>>[];
    final previouslyPresent = snapshot.present
        .map((item) => item.logicalKey)
        .toSet();
    for (final context in snapshot.required) {
      Uint8List? vaultKey;
      final localVersions = keysForVault(context.vaultId);
      final local = localVersions?.entries
          .where((entry) => entry.key.startsWith('${context.keyEpoch}:'))
          .map((entry) => entry.value)
          .toList(growable: false);
      if (local != null && local.isNotEmpty) {
        if (!local
            .skip(1)
            .any(
              (candidate) => !constantTimeBytesEqual(local.first, candidate),
            )) {
          vaultKey = Uint8List.fromList(local.first);
        }
      }
      if (vaultKey == null && oldIdentity != null) {
        final oldCandidates = oldBoxes[context.logicalKey] ?? const [];
        for (final oldBox in oldCandidates) {
          if (oldBox['envelope'] is! Map ||
              oldBox['uploader_device_id'] is! String ||
              oldBox['recovery_signature'] is! String) {
            continue;
          }
          Uint8List? candidateKey;
          try {
            candidateKey = await recoveryCrypto.openKeyEnvelope(
              identity: oldIdentity,
              vaultId: context.vaultId,
              keyEpoch: context.keyEpoch,
              envelope: Map<String, dynamic>.from(oldBox['envelope'] as Map),
              uploaderDeviceId: oldBox['uploader_device_id'] as String,
              recoverySignature: oldBox['recovery_signature'] as String,
              expectedEnvelopeSha256: oldBox['envelope_sha256'] as String?,
            );
          } catch (_) {
            // A context may have more than one candidate. Ignore malformed
            // candidates only when another candidate opens and verifies.
            continue;
          }
          if (vaultKey == null) {
            vaultKey = candidateKey;
          } else {
            final matches = constantTimeBytesEqual(vaultKey, candidateKey);
            candidateKey.fillRange(0, candidateKey.length, 0);
            if (!matches) {
              vaultKey.fillRange(0, vaultKey.length, 0);
              vaultKey = null;
              throw FormatException(
                currentL10n.conflictingSignedRecoveryKeyboxesExistFor,
              );
            }
          }
        }
      }
      if (vaultKey == null) {
        if (previouslyPresent.contains(context.logicalKey)) {
          throw FormatException(currentL10n.anExistingRecoveryKeyboxCouldNot);
        }
        continue;
      }
      try {
        output.add(
          await recoveryCrypto.buildKeyEnvelope(
            identity: nextIdentity,
            uploaderDeviceId: deviceId,
            vaultId: context.vaultId,
            keyEpoch: context.keyEpoch,
            vaultKey: vaultKey,
          ),
        );
      } finally {
        vaultKey.fillRange(0, vaultKey.length, 0);
      }
    }
    return output;
  }
}
