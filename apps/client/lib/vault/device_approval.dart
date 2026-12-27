import 'dart:convert';
import 'dart:typed_data';

import '../api/api_client.dart';
import '../auth/key_comparison.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'vault_key_store.dart';

/// Check the enrollment certificate and its original envelopes against the
/// currently visible signed history. Only the caller consumes the pending file.
Future<void> verifyImportedDeviceApproval({
  required String approvalJson,
  required VaultCrypto crypto,
  required String accountId,
  required DeviceIdentity currentIdentity,
  required InstanceInfo currentInstance,
  required Future<List<Map<String, dynamic>>> Function() listDevices,
  required Future<void> Function(Object?, Object?, Object?) seedPeerPin,
  required Iterable<VaultDescriptor> Function() descriptors,
  required Map<String, Map<String, Uint8List>> epochKeys,
}) async {
  final decoded = jsonDecode(approvalJson);
  if (decoded is! Map<String, dynamic> ||
      decoded['format'] != 'atermius-device-approval-v1' ||
      decoded['account_id'] != accountId ||
      decoded['device'] is! Map ||
      decoded['vault_key_envelopes'] is! List) {
    throw FormatException(currentL10n.theDeviceApprovalFilesAccountOr);
  }
  final rawDevice = Map<String, dynamic>.from(decoded['device'] as Map);
  final card = crypto.verifyDeviceProof(
    accountId: accountId,
    instanceId: currentInstance.instanceId,
    device: rawDevice,
  );
  if (card.deviceId != currentIdentity.deviceId ||
      !constantTimeBytesEqual(
        card.signingPublicKey,
        currentIdentity.signing.publicKey,
      ) ||
      !constantTimeBytesEqual(
        card.encryptionPublicKey,
        currentIdentity.encryption.publicKey,
      )) {
    throw FormatException(currentL10n.theDeviceSelfProofInThe);
  }

  final approverId = decoded['approver_device_id'];
  final certificateText = decoded['certificate_signature'];
  if (approverId is! String || certificateText is! String) {
    throw FormatException(currentL10n.theDeviceApprovalCertificateFieldsAre);
  }
  final devices = await listDevices();
  Map<String, dynamic>? approver;
  Map<String, dynamic>? enrolledTarget;
  for (final device in devices) {
    if (device['device_id'] == approverId) approver = device;
    if (device['device_id'] == currentIdentity.deviceId) {
      enrolledTarget = device;
    }
  }
  if (approver == null || enrolledTarget == null) {
    throw FormatException(currentL10n.theApproverOrCurrentDeviceIsnt);
  }
  if (approver['user_id'] != accountId ||
      enrolledTarget['user_id'] != accountId ||
      enrolledTarget['status'] != 'active' ||
      enrolledTarget['signing_public_key'] !=
          card.device['signing_public_key'] ||
      enrolledTarget['encryption_public_key'] !=
          card.device['encryption_public_key']) {
    throw FormatException(currentL10n.theServerDeviceDirectoryDoesntMatch);
  }
  final approvedCapabilityReport = decoded['capability_report'];
  if (approvedCapabilityReport != null) {
    if (approvedCapabilityReport is! Map) {
      throw FormatException(currentL10n.theDeviceCapabilityReportInThe);
    }
    crypto.verifyDeviceCapabilityReport(
      report: Map<String, dynamic>.from(approvedCapabilityReport),
      expectedAccountId: accountId,
      expectedDeviceId: currentIdentity.deviceId,
      signingPublicKey: card.signingPublicKey,
    );
    if (currentInstance.capabilities.contains('device_capability_reports') &&
        (enrolledTarget['capability_report'] is! Map ||
            canonicalJson(approvedCapabilityReport) !=
                canonicalJson(enrolledTarget['capability_report']))) {
      throw FormatException(currentL10n.theServersDeviceCapabilityReportDoesnt);
    }
  }
  final approverSigningKey = decodeBase64Url(
    approver['signing_public_key'] as String,
  );
  if (!crypto.verifyDeviceApprovalCertificate(
    accountId: accountId,
    approverDeviceId: approverId,
    device: rawDevice,
    signature: certificateText,
    approverSigningPublicKey: approverSigningKey,
  )) {
    throw FormatException(currentL10n.theApproverCertificateSignatureIsInvalid);
  }
  await seedPeerPin(
    approverId,
    approver['signing_public_key'],
    approver['platform'],
  );

  final actualEnvelopes = <String, Map<String, dynamic>>{};
  for (final vault in descriptors()) {
    for (final envelope in vault.keyEnvelopes) {
      if (envelope['recipient_device_id'] != currentIdentity.deviceId) {
        continue;
      }
      final epoch = envelope['key_epoch']?.toString();
      final version = envelope['membership_version']?.toString();
      if (epoch == null || version == null) continue;
      actualEnvelopes['${vault.id}:$epoch:$version'] = envelope;
    }
  }
  // An account may have no active Vaults. In that case a trusted device
  // approval correctly carries an empty envelope list; the account/device
  // certificate still authenticates the new device.
  final approvalEnvelopes = decoded['vault_key_envelopes'] as List;
  final seen = <String>{};
  for (final rawEnvelope in approvalEnvelopes) {
    if (rawEnvelope is! Map) {
      throw FormatException(currentL10n.theVaultKeyEnvelopeInThe);
    }
    final envelope = Map<String, dynamic>.from(rawEnvelope);
    final vaultId = envelope['vault_id'];
    final recipientId = envelope['recipient_device_id'];
    final epoch = envelope['key_epoch'];
    final version = envelope['membership_version'];
    final signatureText = envelope['signature'];
    if (vaultId is! String ||
        recipientId != currentIdentity.deviceId ||
        epoch is! int ||
        version is! int ||
        signatureText is! String ||
        envelope['envelope'] is! Map) {
      throw FormatException(currentL10n.theKeyEnvelopeContextInThe);
    }
    final tuple = '$vaultId:$epoch:$version';
    if (!seen.add(tuple)) {
      throw FormatException(
        currentL10n.theDeviceApprovalContainsDuplicateVault,
      );
    }
    final signedPayload = <String, Object?>{
      'vault_id': vaultId,
      'recipient_device_id': recipientId,
      'key_epoch': epoch,
      'membership_version': version,
      'envelope': envelope['envelope'],
    };
    final signature = decodeBase64Url(signatureText);
    if (signature.length != 64 ||
        !crypto.sodium.crypto.sign.verifyDetached(
          message: Uint8List.fromList(
            utf8.encode(canonicalJson(signedPayload)),
          ),
          signature: signature,
          publicKey: approverSigningKey,
        )) {
      throw FormatException(
        currentL10n.theApprovalKeyEnvelopeSignatureFor(vaultId),
      );
    }
    final stored = actualEnvelopes[tuple];
    if (stored != null &&
        (stored['signer_device_id'] != approverId ||
            stored['signature'] != signatureText ||
            canonicalJson(stored['envelope']) !=
                canonicalJson(envelope['envelope']))) {
      throw FormatException(currentL10n.theServerKeyEnvelopeForVault(vaultId));
    }
    // The approval file captures the envelopes available at enrollment
    // time. While the new device is offline, the server may legitimately
    // add rotation envelopes or stop listing a Vault whose membership was
    // revoked. Hydration authenticates every currently available
    // envelope against the signed membership chain; compare the original
    // envelope only when its Vault and version are still visible.
    if (stored != null) {
      final opened = await crypto.openVaultKeyEnvelope(
        vaultId: vaultId,
        deviceId: currentIdentity.deviceId,
        identity: currentIdentity,
        keyEnvelope: envelope,
        signerPublicKey: approverSigningKey,
      );
      final expectedKey =
          epochKeys[vaultId]?[vaultVersionKey('$epoch', '$version')];
      final valid =
          expectedKey != null && constantTimeBytesEqual(opened, expectedKey);
      opened.fillRange(0, opened.length, 0);
      if (!valid) {
        throw FormatException(
          currentL10n.theApprovedKeyForVaultVaultid(vaultId),
        );
      }
    }
  }
}
