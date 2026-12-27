import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../crypto/account_recovery_crypto.dart'
    hide decodeBase64Url, encodeBase64Url;
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../domain/canonical_uuid.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';
import 'key_comparison.dart';

const _uuid = Uuid();

class AccountRecoveryPreparation {
  const AccountRecoveryPreparation({
    required this.recoveryCode,
    required this.recoveredContexts,
  });

  final String recoveryCode;
  final int recoveredContexts;
}

class _PendingFullAccountRecovery {
  _PendingFullAccountRecovery({
    required this.request,
    required this.device,
    required this.baseUrl,
    required this.challengeExpiresAt,
  });

  final Map<String, Object?> request;
  final DeviceIdentity device;
  final String baseUrl;
  final DateTime challengeExpiresAt;

  void dispose() {
    device.dispose();
    request.clear();
  }
}

/// Owns the one pending signed request and its device until completion or
/// cancellation. Only an attempted request can survive a restart.
class FullAccountRecovery {
  FullAccountRecovery({
    required this.crypto,
    required this.recoveryCrypto,
    required this.secureStore,
  });

  final VaultCrypto crypto;
  final AccountRecoveryCrypto recoveryCrypto;
  final ClientSecureStore secureStore;

  _PendingFullAccountRecovery? _pending;
  bool _completionAttempted = false;
  bool get hasPending => _pending != null;

  Future<AccountRecoveryPreparation> prepare({
    required ApiClient client,
    required InstanceInfo? Function() currentInstance,
    required String normalizedUsername,
    required String recoveryCode,
    required String newPassword,
    required String deviceName,
  }) async {
    final sodium = crypto.sodium;
    RecoveryIdentity? oldIdentity;
    RecoveryIdentity? nextIdentity;
    DeviceIdentity? newDevice;
    Uint8List? newAccountKey;
    Uint8List? newVerifier;
    KdfParameters? newParams;
    final recoveredVaultKeys = <String, Uint8List>{};
    try {
      final start = await client.startAccountRecovery(normalizedUsername);
      final accountId = start['account_id'];
      final instanceId = start['instance_id'];
      final serverSpaceId = start['server_space_id'];
      final generationValue = start['recovery_generation'];
      final challengeId = start['challenge_id'];
      final challenge = start['challenge'];
      final expiresAtText = start['expires_at'];
      final recoverySigningPublic = start['recovery_public_signing_key'];
      final recoveryEncryptionPublic = start['recovery_public_encryption_key'];
      final recoveryEnvelope = start['recovery_envelope'];
      if (accountId is! String ||
          !isCanonicalUuid(accountId) ||
          instanceId is! String ||
          !isCanonicalUuid(instanceId) ||
          serverSpaceId is! String ||
          !isCanonicalUuid(serverSpaceId) ||
          generationValue is! num ||
          generationValue < 1 ||
          challengeId is! String ||
          !isCanonicalUuid(challengeId) ||
          challenge is! String ||
          expiresAtText is! String ||
          recoverySigningPublic is! String ||
          recoveryEncryptionPublic is! String ||
          recoveryEnvelope is! Map) {
        throw FormatException(currentL10n.recoveryCouldNotBeStartedCheck);
      }
      final generation = generationValue.toInt();
      final challengeBytes = decodeBase64Url(challenge);
      if (challengeBytes.length != 32 ||
          encodeBase64Url(challengeBytes) != challenge) {
        challengeBytes.fillRange(0, challengeBytes.length, 0);
        throw FormatException(currentL10n.recoveryCouldNotBeStartedCheck);
      }
      challengeBytes.fillRange(0, challengeBytes.length, 0);
      final expiry = DateTime.tryParse(expiresAtText)?.toUtc();
      if (expiry == null || !expiry.isAfter(DateTime.now().toUtc())) {
        throw FormatException(
          currentL10n.theRecoveryChallengeExpiredStartAgain,
        );
      }
      final configuredInstance = currentInstance();
      if (configuredInstance == null ||
          configuredInstance.instanceId != instanceId ||
          configuredInstance.serverSpaceId != serverSpaceId) {
        throw FormatException(currentL10n.thisRecoveryCodeBelongsToAnother);
      }
      final descriptorHash = await recoveryCrypto.recoveryDescriptorHash(
        accountId: accountId,
        instanceId: instanceId,
        serverSpaceId: serverSpaceId,
        generation: generation,
        signingPublicKey: recoverySigningPublic,
        encryptionPublicKey: recoveryEncryptionPublic,
      );
      oldIdentity = await recoveryCrypto.openIdentityWithRecoveryCode(
        envelope: Map<String, dynamic>.from(recoveryEnvelope),
        recoveryCode: recoveryCode,
        accountId: accountId,
        instanceId: instanceId,
        serverSpaceId: serverSpaceId,
        generation: generation,
      );
      if (oldIdentity.signingPublicKey != recoverySigningPublic ||
          oldIdentity.encryptionPublicKey != recoveryEncryptionPublic) {
        throw FormatException(currentL10n.theRecoveryCodeOrServerDescriptor);
      }
      final inspectPayload = <String, Object?>{
        'protocol': 'atermius-account-recovery-inspect-v1',
        'account_id': accountId,
        'instance_id': instanceId,
        'server_space_id': serverSpaceId,
        'recovery_generation': generation,
        'challenge_id': challengeId,
        'challenge': challenge,
        'recovery_descriptor_hash': descriptorHash,
      };
      final inspectSignature = recoveryCrypto.detachedSignature(
        identity: oldIdentity,
        payload: inspectPayload,
      );
      final inspected = await client.inspectAccountRecovery({
        'account_id': accountId,
        'instance_id': instanceId,
        'server_space_id': serverSpaceId,
        'recovery_generation': generation,
        'challenge_id': challengeId,
        'challenge': challenge,
        'recovery_signature': encodeBase64Url(inspectSignature),
      });
      if (inspected['account_id'] != accountId ||
          inspected['recovery_generation'] != generation ||
          inspected['recovery_descriptor_hash'] != descriptorHash ||
          inspected['recovery_status'] is! String ||
          inspected['required_contexts'] is! List ||
          inspected['present_contexts'] is! List) {
        throw FormatException(currentL10n.theRecoveryResponseDidNotMatch);
      }
      final requiredContexts = (inspected['required_contexts'] as List)
          .map(
            (item) => AccountRecoveryContext.fromJson(
              Map<String, dynamic>.from(item as Map),
            ),
          )
          .toList(growable: false);
      final candidates = (inspected['present_contexts'] as List)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList(growable: false);
      for (final context in requiredContexts) {
        final matching = candidates.where((candidate) {
          return candidate['vault_id'] == context.vaultId &&
              (candidate['key_epoch'] as num?)?.toInt() == context.keyEpoch;
        });
        Uint8List? openedKey;
        for (final candidate in matching) {
          try {
            final box = candidate['envelope'];
            if (box is! Map ||
                candidate['uploader_device_id'] is! String ||
                candidate['recovery_signature'] is! String) {
              continue;
            }
            openedKey = await recoveryCrypto.openKeyEnvelope(
              identity: oldIdentity,
              vaultId: context.vaultId,
              keyEpoch: context.keyEpoch,
              envelope: Map<String, dynamic>.from(box),
              uploaderDeviceId: candidate['uploader_device_id'] as String,
              recoverySignature: candidate['recovery_signature'] as String,
              expectedEnvelopeSha256: candidate['envelope_sha256'] as String?,
            );
            break;
          } catch (_) {
            // Try the next signed candidate for this logical context.
          }
        }
        if (openedKey == null) {
          throw FormatException(currentL10n.aRequiredVaultKeyCouldNot);
        }
        recoveredVaultKeys[context.logicalKey] = openedKey;
      }

      newParams = KdfParameters.defaults(sodium);
      newVerifier = await crypto.deriveLoginVerifier(newPassword, newParams);
      newAccountKey = crypto.randomBytes(32);
      final accountKeyEnvelope = await crypto.wrapAccountKey(
        password: newPassword,
        params: newParams,
        accountKey: newAccountKey,
      );
      newDevice = DeviceIdentity.create(sodium);
      final deviceProof = newDevice.registrationProof(
        sodium,
        accountId: accountId,
        name: deviceName.trim().isEmpty
            ? currentL10n.recoveredDevice
            : deviceName.trim(),
      );
      // CompletionDevice is a strict server DTO. The device self-proof is
      // still signed over account_id, but that account binding is supplied by
      // the top-level completion request and must not be repeated in the
      // nested device object.
      final completionDevice = <String, Object?>{
        'device_id': deviceProof['device_id'],
        'name': deviceProof['name'],
        'signing_public_key': deviceProof['signing_public_key'],
        'encryption_public_key': deviceProof['encryption_public_key'],
        'signature': deviceProof['signature'],
      };
      final nextGeneration = generation + 1;
      nextIdentity = recoveryCrypto.createIdentity(
        accountId: accountId,
        instanceId: instanceId,
        serverSpaceId: serverSpaceId,
        generation: nextGeneration,
      );
      final nextCode = recoveryCrypto.createRecoveryCode();
      final nextCodeEnvelope = await recoveryCrypto
          .sealIdentityWithRecoveryCode(
            identity: nextIdentity,
            recoveryCode: nextCode,
          );
      final nextIdentityEnvelope = await recoveryCrypto
          .sealIdentityWithAccountKey(
            identity: nextIdentity,
            accountKey: newAccountKey,
          );
      final nextDescriptorHash = await recoveryCrypto.recoveryDescriptorHash(
        accountId: accountId,
        instanceId: instanceId,
        serverSpaceId: serverSpaceId,
        generation: nextGeneration,
        signingPublicKey: nextIdentity.signingPublicKey,
        encryptionPublicKey: nextIdentity.encryptionPublicKey,
      );
      final nextCodeEnvelopeHash = await recoveryCrypto.sha256Hex(
        Uint8List.fromList(utf8.encode(canonicalJson(nextCodeEnvelope))),
      );
      final nextIdentityEnvelopeHash = await recoveryCrypto.sha256Hex(
        Uint8List.fromList(utf8.encode(canonicalJson(nextIdentityEnvelope))),
      );
      final identityProof = recoveryCrypto.detachedSignature(
        identity: nextIdentity,
        payload: {
          'protocol': 'atermius-account-recovery-identity-v1',
          'account_id': accountId,
          'instance_id': instanceId,
          'server_space_id': serverSpaceId,
          'recovery_generation': nextGeneration,
          'recovery_descriptor_hash': nextDescriptorHash,
          'recovery_envelope_sha256': nextCodeEnvelopeHash,
          'recovery_identity_envelope_sha256': nextIdentityEnvelopeHash,
        },
      );
      final nextBoxes = <Map<String, Object?>>[];
      final deviceBoxes = <Map<String, Object?>>[];
      for (final context in requiredContexts) {
        final vaultKey = recoveredVaultKeys[context.logicalKey]!;
        final membershipVersion = context.membershipVersion;
        if (membershipVersion == null || membershipVersion < 1) {
          throw FormatException(currentL10n.aVaultRecoveryContextHasNo);
        }
        final deviceBox = crypto.createDeviceKeyEnvelope(
          vaultId: context.vaultId,
          vaultKey: vaultKey,
          keyEpoch: context.keyEpoch,
          membershipVersion: membershipVersion,
          recipientDeviceId: newDevice.deviceId,
          recipientEncryptionPublicKey: newDevice.encryption.publicKey,
          signer: newDevice,
        );
        final roundTripDeviceKey = await crypto.openVaultKeyEnvelope(
          vaultId: context.vaultId,
          deviceId: newDevice.deviceId,
          identity: newDevice,
          keyEnvelope: Map<String, dynamic>.from(deviceBox),
          signerPublicKey: newDevice.signing.publicKey,
        );
        if (!constantTimeBytesEqual(vaultKey, roundTripDeviceKey)) {
          roundTripDeviceKey.fillRange(0, roundTripDeviceKey.length, 0);
          throw FormatException(currentL10n.aNewDeviceKeyEnvelopeFailed);
        }
        roundTripDeviceKey.fillRange(0, roundTripDeviceKey.length, 0);
        deviceBoxes.add(Map<String, Object?>.from(deviceBox));
        final recoveryBox = await recoveryCrypto.buildKeyEnvelope(
          identity: nextIdentity,
          uploaderDeviceId: newDevice.deviceId,
          vaultId: context.vaultId,
          keyEpoch: context.keyEpoch,
          vaultKey: vaultKey,
        );
        final roundTripRecoveryKey = await recoveryCrypto.openKeyEnvelope(
          identity: nextIdentity,
          vaultId: context.vaultId,
          keyEpoch: context.keyEpoch,
          envelope: Map<String, dynamic>.from(recoveryBox['envelope']! as Map),
          uploaderDeviceId: newDevice.deviceId,
          recoverySignature: recoveryBox['recovery_signature']! as String,
          expectedEnvelopeSha256: recoveryBox['envelope_sha256']! as String,
        );
        if (!constantTimeBytesEqual(vaultKey, roundTripRecoveryKey)) {
          roundTripRecoveryKey.fillRange(0, roundTripRecoveryKey.length, 0);
          throw FormatException(currentL10n.aNewRecoveryKeyboxFailedIts);
        }
        roundTripRecoveryKey.fillRange(0, roundTripRecoveryKey.length, 0);
        nextBoxes.add(recoveryBox);
      }
      final nextRecovery = <String, Object?>{
        'recovery_public_signing_key': nextIdentity.signingPublicKey,
        'recovery_public_encryption_key': nextIdentity.encryptionPublicKey,
        'recovery_envelope': nextCodeEnvelope,
        'recovery_identity_envelope': nextIdentityEnvelope,
        'key_envelopes': nextBoxes,
        'recovery_identity_proof_signature': encodeBase64Url(identityProof),
      };
      final unsigned = <String, Object?>{
        'operation_id': _uuid.v4().toLowerCase(),
        'account_id': accountId,
        'instance_id': instanceId,
        'server_space_id': serverSpaceId,
        'recovery_generation': generation,
        'challenge_id': challengeId,
        'challenge': challenge,
        'new_kdf': newParams.toJson(),
        'new_login_verifier': encodeBase64Url(newVerifier),
        'account_key_envelope': accountKeyEnvelope,
        'device': completionDevice,
        'vault_key_envelopes': deviceBoxes,
        'next_recovery': nextRecovery,
      };
      final completionSignature = recoveryCrypto.detachedSignature(
        identity: oldIdentity,
        payload: {
          'protocol': 'atermius-account-recovery-complete-v1',
          'request': unsigned,
        },
      );
      final request = <String, Object?>{
        ...unsigned,
        'recovery_signature': encodeBase64Url(completionSignature),
      };
      await secureStore.savePendingFullAccountRecovery(
        baseUrl: client.baseUrl,
        request: request,
        device: newDevice,
        challengeExpiresAt: expiry,
        completionAttempted: false,
      );
      _pending = _PendingFullAccountRecovery(
        request: request,
        device: newDevice,
        baseUrl: client.baseUrl,
        challengeExpiresAt: expiry,
      );
      newDevice = null;
      return AccountRecoveryPreparation(
        recoveryCode: nextCode,
        recoveredContexts: requiredContexts.length,
      );
    } finally {
      for (final key in recoveredVaultKeys.values) {
        key.fillRange(0, key.length, 0);
      }
      oldIdentity?.dispose();
      nextIdentity?.dispose();
      newDevice?.dispose();
      newAccountKey?.fillRange(0, newAccountKey.length, 0);
      newVerifier?.fillRange(0, newVerifier.length, 0);
      newParams?.salt.fillRange(0, newParams.salt.length, 0);
    }
  }

  /// Capture the exact request before UI listeners run.
  Future<void> Function() confirmation({
    required ApiClient Function() requireApi,
    required bool signedIn,
  }) {
    final pending = _pending;
    if (pending == null) {
      throw StateError(currentL10n.noAccountRecoveryIsAwaitingConfirmation);
    }
    final client = requireApi();
    if (client.baseUrl != pending.baseUrl || signedIn) {
      throw StateError(currentL10n.theServerOrAuthenticationStateChanged);
    }
    return () async {
      await secureStore.savePendingFullAccountRecovery(
        baseUrl: pending.baseUrl,
        request: pending.request,
        device: pending.device,
        challengeExpiresAt: pending.challengeExpiresAt,
        completionAttempted: true,
      );
      _completionAttempted = true;
      final receipt = await client.completeAccountRecovery(pending.request);
      if (receipt['status'] != 'recovered' ||
          receipt['device_id'] != pending.device.deviceId) {
        throw FormatException(
          currentL10n.theRecoveryCompletionReceiptIsInvalid,
        );
      }
      await secureStore.saveDevice(pending.baseUrl, pending.device);
      await secureStore.clearPendingFullAccountRecovery(pending.baseUrl);
      _pending = null;
      _completionAttempted = false;
      pending.dispose();
    };
  }

  Future<void> restore({
    required ApiClient currentApi,
    required InstanceInfo currentInstance,
    required bool Function() restoreScopeIsCurrent,
    required void Function() onRestored,
  }) async {
    final sodium = crypto.sodium;
    final inMemory = _pending;
    if (inMemory != null && inMemory.baseUrl == currentApi.baseUrl) return;
    PendingAccountRecoveryStorageData? stored;
    try {
      stored = await secureStore.loadPendingFullAccountRecovery(
        currentApi.baseUrl,
      );
    } catch (_) {
      if (!restoreScopeIsCurrent()) return;
      rethrow;
    }
    // A server replacement can happen while secure storage is resolving. The
    // result belongs to the captured API/instance context and must not install
    // recovery state into a later server, including another client at the same
    // base URL.
    if (!restoreScopeIsCurrent()) return;
    if (stored == null) return;
    if (!stored.completionAttempted) {
      try {
        await secureStore.clearPendingFullAccountRecovery(currentApi.baseUrl);
      } catch (_) {
        if (!restoreScopeIsCurrent()) return;
        rethrow;
      }
      if (!restoreScopeIsCurrent()) return;
      return;
    }

    DeviceIdentity? restoredDevice;
    try {
      final request = Map<String, Object?>.from(stored.request);
      final accountId = request['account_id'];
      final requestInstance = request['instance_id'];
      final requestSpace = request['server_space_id'];
      final generation = request['recovery_generation'];
      final challengeId = request['challenge_id'];
      final challenge = request['challenge'];
      final operationId = request['operation_id'];
      final requestDevice = request['device'];
      final nextRecovery = request['next_recovery'];
      if (accountId is! String ||
          !isCanonicalUuid(accountId) ||
          requestInstance != currentInstance.instanceId ||
          requestSpace != currentInstance.serverSpaceId ||
          generation is! num ||
          generation < 1 ||
          challengeId is! String ||
          !isCanonicalUuid(challengeId) ||
          challenge is! String ||
          request['recovery_signature'] is! String ||
          operationId is! String ||
          !isCanonicalUuid(operationId) ||
          requestDevice is! Map ||
          nextRecovery is! Map) {
        throw FormatException(currentL10n.storedRecoveryRequestDoesNotMatch);
      }
      final challengeBytes = decodeBase64Url(challenge);
      final validChallenge =
          challengeBytes.length == 32 &&
          encodeBase64Url(challengeBytes) == challenge;
      challengeBytes.fillRange(0, challengeBytes.length, 0);
      if (!validChallenge) {
        throw FormatException(currentL10n.storedRecoveryChallengeIsInvalid);
      }
      final next = Map<String, dynamic>.from(nextRecovery);
      if (next['recovery_public_signing_key'] is! String ||
          next['recovery_public_encryption_key'] is! String ||
          next['recovery_envelope'] is! Map ||
          next['recovery_identity_envelope'] is! Map ||
          next['key_envelopes'] is! List ||
          next['recovery_identity_proof_signature'] is! String) {
        throw FormatException(currentL10n.storedNextRecoveryPackageIsInvalid);
      }

      restoredDevice = DeviceIdentity.fromStorage(sodium, stored.device);
      final proof = Map<String, dynamic>.from(requestDevice);
      final proofPayload = <String, Object?>{
        'account_id': accountId,
        'device_id': restoredDevice.deviceId,
        'signing_public_key': restoredDevice.signingPublicKey,
        'encryption_public_key': restoredDevice.encryptionPublicKey,
      };
      final signingPublicFromSecret = sodium.crypto.sign.skToPk(
        restoredDevice.signing.secretKey,
      );
      if (!constantTimeBytesEqual(
        signingPublicFromSecret,
        restoredDevice.signing.publicKey,
      )) {
        throw FormatException(currentL10n.storedRecoveryDeviceKeyIsInvalid);
      }
      final probe = sodium.randombytes.buf(32);
      Uint8List? sealedProbe;
      Uint8List? openedProbe;
      try {
        sealedProbe = sodium.crypto.box.seal(
          message: probe,
          publicKey: restoredDevice.encryption.publicKey,
        );
        openedProbe = sodium.crypto.box.sealOpen(
          cipherText: sealedProbe,
          publicKey: restoredDevice.encryption.publicKey,
          secretKey: restoredDevice.encryption.secretKey,
        );
        if (!constantTimeBytesEqual(probe, openedProbe)) {
          throw FormatException(currentL10n.storedRecoveryDeviceKeyIsInvalid);
        }
      } finally {
        probe.fillRange(0, probe.length, 0);
        sealedProbe?.fillRange(0, sealedProbe.length, 0);
        openedProbe?.fillRange(0, openedProbe.length, 0);
      }
      final proofSignature = proof['signature'];
      if ((proof.containsKey('account_id') &&
              proof['account_id'] != accountId) ||
          proof['device_id'] != restoredDevice.deviceId ||
          proof['signing_public_key'] != restoredDevice.signingPublicKey ||
          proof['encryption_public_key'] !=
              restoredDevice.encryptionPublicKey ||
          proofSignature is! String) {
        throw FormatException(currentL10n.storedRecoveryDeviceProofIsInvalid);
      }
      final proofBytes = decodeBase64Url(proofSignature);
      final validProof =
          encodeBase64Url(proofBytes) == proofSignature &&
          sodium.crypto.sign.verifyDetached(
            message: Uint8List.fromList(
              utf8.encode(canonicalJson(proofPayload)),
            ),
            signature: proofBytes,
            publicKey: restoredDevice.signing.publicKey,
          );
      proofBytes.fillRange(0, proofBytes.length, 0);
      if (!validProof) {
        throw FormatException(currentL10n.storedRecoveryDeviceProofIsInvalid);
      }
      if (!restoreScopeIsCurrent()) return;
      final pending = _PendingFullAccountRecovery(
        request: request,
        device: restoredDevice,
        baseUrl: currentApi.baseUrl,
        challengeExpiresAt: stored.challengeExpiresAt,
      );
      restoredDevice = null;
      _pending = pending;
      _completionAttempted = true;
      onRestored();
    } finally {
      restoredDevice?.dispose();
    }
  }

  Future<void> cancel({
    bool force = false,
    bool clearStoredPending = true,
  }) async {
    if (_completionAttempted && !force) return;
    final wasCompletionAttempted = _completionAttempted;
    final pending = _pending;
    _pending = null;
    _completionAttempted = false;
    pending?.dispose();
    if (pending != null && clearStoredPending && !wasCompletionAttempted) {
      try {
        await secureStore.clearPendingFullAccountRecovery(pending.baseUrl);
      } catch (_) {
        // Startup discards any persisted request that was never submitted.
      }
    }
  }
}
