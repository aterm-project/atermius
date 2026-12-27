import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../attachments/attachment_upload_source.dart';
import '../../../attachments/host_attachment_service.dart';
import '../../../crypto/host_attachment_crypto.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../workspace_context.dart';

/// Transfers encrypted attachments against the repository that owns the Host.
mixin HostAttachments on WorkspaceContext {
  Future<void> saveHost(HostRecord host);
  @protected
  Future<void> publishClientDeviceCapabilities();

  List<HostAttachmentSummary> hostAttachments(String hostId) {
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (host == null) throw StateError(currentL10n.thisHostCouldntBeFound);
    return createHostAttachmentService().list(host);
  }

  Future<void> addHostAttachmentFromSource({
    required String hostId,
    required String fileName,
    required String mediaType,
    required AttachmentUploadSource source,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await createHostAttachmentService().addFromSource(
      vaultId: vaultId,
      host: host,
      fileName: fileName,
      mediaType: mediaType,
      source: source,
      commit: saveHost,
    );
    automaticSync.scheduleEdit();
  }

  Future<List<HostAttachmentTransferSummary>> hostAttachmentTransfers(
    String hostId,
  ) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) return const [];
    return createHostAttachmentService().transfers(vaultId, host);
  }

  Future<void> resumeHostAttachmentUpload({
    required String hostId,
    required String blobId,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await createHostAttachmentService().resumeUpload(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
    automaticSync.scheduleEdit();
    await refreshSyncStatus();
    notifyListeners();
  }

  Future<void> discardHostAttachmentUpload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await createHostAttachmentService().discardOrphanUpload(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
    notifyListeners();
  }

  Future<Uint8List> downloadHostAttachment({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    return createHostAttachmentService().download(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
  }

  Future<void> downloadHostAttachmentToSink({
    required String hostId,
    required String blobId,
    required Future<void> Function(Uint8List plaintextChunk) onPlaintextChunk,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await createHostAttachmentService().downloadToSink(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
      onPlaintextChunk: onPlaintextChunk,
    );
  }

  Future<void> removeHostAttachment({
    required String hostId,
    required String blobId,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (host == null) throw StateError(currentL10n.thisHostCouldntBeFound);
    await createHostAttachmentService().remove(
      vaultId: activeVault!.id,
      host: host,
      blobId: blobId,
      commit: saveHost,
    );
    automaticSync.scheduleEdit();
  }

  Future<void> completeHostAttachmentDownload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    if (vaultId == null) return;
    await createHostAttachmentService().completeDownload(
      vaultId: vaultId,
      recordId: hostId,
      blobId: blobId,
    );
  }

  Future<void> discardHostAttachmentDownload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    if (vaultId == null) return;
    await createHostAttachmentService().completeDownload(
      vaultId: vaultId,
      recordId: hostId,
      blobId: blobId,
    );
    notifyListeners();
  }

  @protected
  HostAttachmentService createHostAttachmentService() => HostAttachmentService(
    api: requireApi(),
    crypto: HostAttachmentCrypto(randomBytes: crypto.randomBytes),
    database: database,
    instanceId: requireRepository().instanceId,
    serverSpaceId: requireRepository().serverSpaceId,
    ensureDeviceCapabilityReported: publishClientDeviceCapabilities,
    verifyV2ReaderCapability: (device) {
      try {
        final report = device['capability_report'];
        final userId = device['user_id'];
        final deviceId = device['device_id'];
        final signingText = device['signing_public_key'];
        if (report is! Map ||
            userId is! String ||
            deviceId is! String ||
            signingText is! String) {
          return false;
        }
        final signingKey = decodeBase64Url(signingText);
        if (signingKey.length != 32 ||
            encodeBase64Url(signingKey) != signingText) {
          return false;
        }
        crypto.verifyDeviceCapabilityReport(
          report: Map<String, dynamic>.from(report),
          expectedAccountId: userId,
          expectedDeviceId: deviceId,
          signingPublicKey: signingKey,
        );
        return true;
      } on Object {
        return false;
      }
    },
  );
}
