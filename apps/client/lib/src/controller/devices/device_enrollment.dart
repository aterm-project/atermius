import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/jcs.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../devices/cli_device_approval.dart';
import '../../../domain/canonical_uuid.dart';
import '../../../l10n/l10n.dart';
import '../../../vault/vault_key_store.dart';
import '../records/record_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';

/// Device enrolment, approval and CLI consent.
mixin DeviceEnrollment on WorkspaceContext implements VaultDeviceRefresh {
  @protected
  Future<void> seedRemotePeerPin(
    Object? deviceId,
    Object? key,
    Object? platform,
  );
  @protected
  Map<String, Object?> signDeviceCapabilityReport(
    Map<String, Object?> unsigned,
    DeviceIdentity signer,
  );
  @protected
  Future<void> membershipRefreshSettled({bool andSync = false});
  Future<void> refreshDevices({bool background = false});

  Future<String> createDeviceEnrollmentRequest({
    required String username,
    String name = 'Atermius Web',
  }) async {
    final client = requireApi();
    if (username.trim().isEmpty) {
      throw FormatException(currentL10n.enterTheAccountEmailUserName);
    }
    final prelogin = await client.prelogin(username.trim());
    final accountId = prelogin['account_id'] as String?;
    if (accountId == null || accountId.isEmpty) {
      throw FormatException(currentL10n.theServerDidntReturnAnAccount);
    }
    final capabilityReportsSupported =
        instance?.capabilities.contains('device_capability_reports') ?? false;
    final pending = DeviceIdentity.create(sodium);
    try {
      await secureStore.savePendingDevice(
        client.baseUrl,
        pending,
        accountId: accountId,
      );
      final proof = pending.registrationProof(
        sodium,
        accountId: accountId,
        name: name.trim().isEmpty ? 'Atermius Web' : name.trim(),
      );
      final capabilityReport = capabilityReportsSupported
          ? signDeviceCapabilityReport({
              'account_id': accountId,
              'device_id': pending.deviceId,
              'revision': clientDeviceCapabilityRevision,
              'max_record_schema': clientMaxRecordSchema,
              'host_attachment_manifest_versions':
                  clientAttachmentManifestVersions,
              'max_attachment_bytes': clientMaxAttachmentBytes,
            }, pending)
          : null;
      final enrollment = {
        'format': 'atermius-device-enrollment-v1',
        'account_id': accountId,
        'device': proof,
        'capability_report': ?capabilityReport,
      };
      return const JsonEncoder.withIndent('  ').convert(enrollment);
    } finally {
      pending.dispose();
    }
  }

  Future<String> approveDeviceEnrollment(String enrollmentJson) async {
    if (membershipRefreshActive) await membershipRefreshSettled();
    assertEditsAllowed();
    if (vaultCatalog.descriptors.any((vault) => vault.status == 'deleting')) {
      throw StateError(currentL10n.aVaultIsInItsDeletion);
    }
    final decoded = jsonDecode(enrollmentJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-device-enrollment-v1' ||
        decoded['account_id'] != account?.accountId ||
        decoded['device'] is! Map) {
      throw FormatException(currentL10n.theDeviceRequestIsMalformedOr);
    }
    final accountId = account!.accountId;
    final currentInstanceId = instance?.instanceId;
    if (currentInstanceId == null) {
      throw StateError(currentL10n.noServerInstanceIsConfiguredYet);
    }
    final publicCard = crypto.verifyDeviceProof(
      accountId: accountId,
      instanceId: currentInstanceId,
      device: Map<String, dynamic>.from(decoded['device'] as Map),
    );
    final device = Map<String, dynamic>.from(publicCard.device);
    final rawCapabilityReport = decoded['capability_report'];
    final capabilityReport = rawCapabilityReport is Map
        ? Map<String, Object?>.from(rawCapabilityReport)
        : null;

    final certificatePayload = <String, Object?>{
      'account_id': accountId,
      'approver_device_id': identity!.deviceId,
      'device': device,
    };
    final certificate = sodium.crypto.sign.detached(
      message: Uint8List.fromList(
        utf8.encode(canonicalJson(certificatePayload)),
      ),
      secretKey: identity!.signing.secretKey,
    );
    await seedRemotePeerPin(
      publicCard.deviceId,
      device['signing_public_key'],
      device['platform'],
    );
    final recipientId = publicCard.deviceId;
    final recipientEncryptionKey = publicCard.encryptionPublicKey;
    final envelopes = <Map<String, Object?>>[];
    var expectedEnvelopeCount = 0;
    for (final vault in vaultCatalog.descriptors) {
      final epochKeys =
          WorkspaceKeys.of(this).vaults.byVersion[vault.id] ??
          const <String, Uint8List>{};
      final heldByApprover = vault.keyEnvelopes
          .where((item) => item['recipient_device_id'] == identity!.deviceId)
          .toList(growable: false);
      if (!heldByApprover.any(
        (item) => item['key_epoch']?.toString() == vault.activeKeyEpoch,
      )) {
        throw StateError(currentL10n.theCurrentKeyEpochOfVault(vault.id));
      }
      expectedEnvelopeCount += heldByApprover.length;
      for (final heldEnvelope in heldByApprover) {
        final epoch =
            (heldEnvelope['key_epoch'] as num?)?.toInt() ??
            int.parse(vault.activeKeyEpoch);
        final membershipVersion =
            (heldEnvelope['membership_version'] as num?)?.toInt() ??
            int.parse(vault.membershipVersion);
        final key = epochKeys[vaultVersionKey('$epoch', '$membershipVersion')];
        if (key == null) {
          throw StateError(
            currentL10n.theEpochEpochKeyForVault(vault.id, epoch),
          );
        }
        envelopes.add(
          crypto.createDeviceKeyEnvelope(
            vaultId: vault.id,
            vaultKey: key,
            keyEpoch: epoch,
            membershipVersion: membershipVersion,
            recipientDeviceId: recipientId,
            recipientEncryptionPublicKey: recipientEncryptionKey,
            signer: identity!,
          ),
        );
      }
    }
    if (envelopes.length != expectedEnvelopeCount ||
        expectedEnvelopeCount < vaultCatalog.descriptors.length) {
      throw StateError(currentL10n.thisDeviceDoesntHaveKeysFor);
    }
    await requireApi().registerDevice({
      'device': device,
      'capability_report': ?capabilityReport,
      'approver_device_id': identity!.deviceId,
      'certificate_signature': encodeBase64Url(certificate),
      'vault_key_envelopes': envelopes,
    });
    showNotice(currentL10n.deviceAddedGiveTheApprovalResult);
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'atermius-device-approval-v1',
      'account_id': accountId,
      'device': device,
      'capability_report': ?capabilityReport,
      'approver_device_id': identity!.deviceId,
      'certificate_signature': encodeBase64Url(certificate),
      'vault_key_envelopes': envelopes,
    });
  }

  Future<void> importDeviceApproval(String approvalJson) async {
    final decoded = jsonDecode(approvalJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-device-approval-v1' ||
        decoded['device'] is! Map ||
        decoded['vault_key_envelopes'] is! List) {
      throw FormatException(currentL10n.theDeviceApprovalFileHasAn);
    }
    final client = requireApi();
    final pending = await secureStore.loadPendingDevice(client.baseUrl, crypto);
    if (pending == null) {
      throw StateError(currentL10n.thisBrowserHasNoDeviceKey);
    }
    try {
      final accountId = await secureStore.pendingAccountId(client.baseUrl);
      final device = Map<String, dynamic>.from(decoded['device'] as Map);
      final instanceId = instance?.instanceId;
      if (accountId == null ||
          instanceId == null ||
          decoded['account_id'] != accountId) {
        throw FormatException(currentL10n.theApprovalFileBelongsToA);
      }
      final card = crypto.verifyDeviceProof(
        accountId: accountId,
        instanceId: instanceId,
        device: device,
      );
      if (card.deviceId != pending.deviceId ||
          !listEquals(card.signingPublicKey, pending.signing.publicKey) ||
          !listEquals(card.encryptionPublicKey, pending.encryption.publicKey)) {
        throw FormatException(currentL10n.theApprovalFileDoesntMatchThe);
      }
      final approverId = decoded['approver_device_id'];
      final certificate = decoded['certificate_signature'];
      if (approverId is! String ||
          !isCanonicalUuid(approverId) ||
          approverId == pending.deviceId ||
          certificate is! String ||
          decodeBase64Url(certificate).length != 64) {
        throw FormatException(
          currentL10n.theApproverCertificateFieldsAreInvalid,
        );
      }
      final envelopes = decoded['vault_key_envelopes'] as List;
      final uniqueContexts = <String>{};
      for (final rawEnvelope in envelopes) {
        if (rawEnvelope is! Map) {
          throw FormatException(currentL10n.theVaultKeyEnvelopeInThe2);
        }
        final envelope = Map<String, dynamic>.from(rawEnvelope);
        final vaultId = envelope['vault_id'];
        final epoch = envelope['key_epoch'];
        final version = envelope['membership_version'];
        final signature = envelope['signature'];
        final boxed = envelope['envelope'];
        if (vaultId is! String ||
            !isCanonicalUuid(vaultId) ||
            envelope['recipient_device_id'] != pending.deviceId ||
            epoch is! int ||
            epoch < 1 ||
            version is! int ||
            version < 1 ||
            signature is! String ||
            decodeBase64Url(signature).length != 64 ||
            boxed is! Map ||
            boxed['version'] != 1 ||
            boxed['suite'] != 'crypto_box_seal' ||
            boxed['ciphertext'] is! String) {
          throw FormatException(currentL10n.theVaultKeyEnvelopeContextIn);
        }
        if (!uniqueContexts.add('$vaultId:$epoch:$version')) {
          throw FormatException(
            currentL10n.theApprovalFileContainsDuplicateVault,
          );
        }
      }
      await secureStore.savePendingDeviceApproval(client.baseUrl, approvalJson);
      try {
        await secureStore.saveDevice(client.baseUrl, pending);
      } catch (_) {
        await secureStore.clearPendingDeviceApproval(client.baseUrl);
        rethrow;
      }
      stage = ClientStage.login;
      showNotice(currentL10n.theApprovalFileIsStagedAfter);
    } finally {
      pending.dispose();
    }
  }

  Future<void> revokeDevice(String deviceId) async {
    if (deviceId == identity?.deviceId) {
      throw StateError(currentL10n.youCantRevokeThisDeviceFrom);
    }
    await requireApi().revokeDevice(deviceId);
    await refreshDevices();
    if (activeVault != null) await refreshVaultDeviceRows();
    showNotice(currentL10n.deviceRevoked2);
  }

  ActiveAccountRequests get _activeAccountRequests => ActiveAccountRequests(
    live: () => (
      client: api,
      session: session,
      scope: authScopeToken,
      inWorkspace: stage == ClientStage.workspace,
      workspaceLocked: workspaceLocked,
      isInstanceAdmin: isInstanceAdmin,
    ),
    refreshSession: () => refreshSessionForSyncHint(force: false),
  );

  CliDeviceApproval get _cliDeviceApproval => CliDeviceApproval(
    requests: _activeAccountRequests,
    crypto: crypto,
    enrollmentContext: () => (
      accountId: account?.accountId,
      approver: identity,
      serverSpaceId: instance?.serverSpaceId,
      vaults: vaultCatalog.descriptors,
      epochKeys: WorkspaceKeys.of(this).vaults.byVersion,
      maxRecordSchema: clientMaxRecordSchema,
      attachmentManifestVersions: clientAttachmentManifestVersions,
      maxAttachmentBytes: clientMaxAttachmentBytes,
    ),
  );

  Future<Map<String, dynamic>> inspectCliDeviceLogin(String code) =>
      _cliDeviceApproval.inspect(code);

  Future<void> approveCliDeviceLogin({
    required String loginId,
    required String code,
    String? deviceName,
    String? encryptionPublicKey,
  }) => _cliDeviceApproval.approve(
    loginId: loginId,
    code: code,
    deviceName: deviceName,
    encryptionPublicKey: encryptionPublicKey,
  );

  Future<T> withActiveAccountRequest<T>(
    Future<T> Function(ApiClient client) request, {
    bool requiresInstanceAdmin = false,
  }) => _withActiveAccountRequest(
    request,
    requiresInstanceAdmin: requiresInstanceAdmin,
    allowLockedWorkspace: false,
  );

  Future<T> _withActiveAccountRequest<T>(
    Future<T> Function(ApiClient client) request, {
    bool requiresInstanceAdmin = false,
    bool allowLockedWorkspace = false,
  }) => _activeAccountRequests.run(
    request,
    requiresInstanceAdmin: requiresInstanceAdmin,
    allowLockedWorkspace: allowLockedWorkspace,
  );

  Future<void> signOutDevice(String deviceId) async {
    await requireApi().signOutDevice(deviceId);
    await refreshDevices();
    showNotice(currentL10n.deviceSignedOut);
  }

  /// Checks the live destination before a LocalVault import freezes any
  /// source records. A cached sign-in alone cannot identify a rebuilt server.
  Future<bool> migrationDestinationIsCurrent(String instanceId) async {
    final expected = instance;
    if (!authenticated ||
        workspaceLocked ||
        expected == null ||
        expected.instanceId != instanceId) {
      return false;
    }
    final scope = authScopeToken;
    final actual = await requireApi().fetchInstance();
    return authenticated &&
        !workspaceLocked &&
        authScopeToken == scope &&
        !actual.setupRequired &&
        actual.instanceId == instanceId &&
        actual.serverSpaceId == expected.serverSpaceId &&
        crypto.verifyInstanceKeyTransitions(
          instanceId: instanceId,
          pinnedPublicKey: expected.signingPublicKey,
          currentPublicKey: actual.signingPublicKey,
          transitions: actual.signingKeyTransitions,
        );
  }
}
