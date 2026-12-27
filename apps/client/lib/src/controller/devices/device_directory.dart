import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../crypto/jcs.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/device_redaction_capability.dart';
import '../../../sync/device_redaction_capability_publisher.dart';
import '../../../vault/device_activity.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';

/// Device lists and capability reports for the active server.
mixin DeviceDirectory on WorkspaceContext {
  @protected
  DeviceActivity get deviceActivity;

  List<Map<String, dynamic>> devices = [];

  List<Map<String, dynamic>> vaultDeviceRows = [];

  String? vaultDeviceRowsVaultId;

  bool vaultDeviceRowsLoading = false;

  String? vaultDeviceRowsError;

  int _vaultDeviceRowsRequestGeneration = 0;

  String? _publishedDeviceCapabilitiesFor;

  String? _publishedMembershipRolesFor;

  DateTime? _deviceCapabilityRetryAfter;

  String? _publishedRedactionCapabilitiesFor;

  DateTime? _redactionCapabilityRetryAfter;

  Future<void>? _redactionCapabilityPublishInFlight;

  /// Publishes a device-signed capability statement when the server supports
  /// negotiation. Only platforms with a bounded temporary-file writer report
  /// schema 2, attachment v2, and the 1 GiB ceiling.
  @protected
  Future<void> publishClientDeviceCapabilities() async {
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final client = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        client == null) {
      return;
    }
    Object? publicationError;
    final genericCacheKey =
        '${client.baseUrl}:${currentInstance.serverSpaceId}:${currentInstance.generation}:${currentIdentity.deviceId}';
    if (currentInstance.capabilities.contains('device_capability_reports') &&
        _publishedDeviceCapabilitiesFor != genericCacheKey) {
      final retryAfter = _deviceCapabilityRetryAfter;
      if (retryAfter == null || !DateTime.now().isBefore(retryAfter)) {
        final unsigned = <String, Object?>{
          'account_id': currentAccount.accountId,
          'device_id': currentIdentity.deviceId,
          'revision': clientDeviceCapabilityRevision,
          'max_record_schema': clientMaxRecordSchema,
          'host_attachment_manifest_versions': clientAttachmentManifestVersions,
          'max_attachment_bytes': clientMaxAttachmentBytes,
        };
        try {
          await client.updateDeviceCapabilities(
            signDeviceCapabilityReport(unsigned, currentIdentity),
          );
          _publishedDeviceCapabilitiesFor = genericCacheKey;
          _deviceCapabilityRetryAfter = null;
        } on Object catch (error) {
          _deviceCapabilityRetryAfter = DateTime.now().add(
            const Duration(minutes: 2),
          );
          publicationError = error;
        }
      }
    }

    // Says this device verifies manager-signed membership. It is a statement
    // of its own because older servers and clients refuse any new field in the
    // report above. A failure is retried next time and blocks nothing.
    if (currentInstance.capabilities.contains('membership_roles_v2') &&
        _publishedMembershipRolesFor != genericCacheKey) {
      try {
        await client.put(
          '/api/v1/devices/membership-roles',
          signDeviceCapabilityReport({
            'format': 'atermius-membership-roles-v2',
            'account_id': currentAccount.accountId,
            'device_id': currentIdentity.deviceId,
          }, currentIdentity),
        );
        _publishedMembershipRolesFor = genericCacheKey;
      } on Object {
        // Until the server has it, it cannot appoint a manager.
      }
    }

    if (currentInstance.capabilities.contains(
      'device_redaction_capability_reports',
    )) {
      try {
        await publishClientRedactionCapability(
          client: client,
          currentInstance: currentInstance,
          currentAccountId: currentAccount.accountId,
          currentIdentity: currentIdentity,
        );
      } on Object catch (error) {
        publicationError ??= error;
      }
    }
    if (publicationError != null) throw publicationError;
  }

  @protected
  Future<void> publishClientRedactionCapability({
    required ApiClient client,
    required InstanceInfo currentInstance,
    required String currentAccountId,
    required DeviceIdentity currentIdentity,
    bool force = false,
  }) async {
    final scopeKey =
        '${client.baseUrl}:${currentInstance.instanceId}:${currentInstance.serverSpaceId}:${currentInstance.generation}:$currentAccountId:${currentIdentity.deviceId}';
    if (!force && _publishedRedactionCapabilitiesFor == scopeKey) return;
    final retryAfter = _redactionCapabilityRetryAfter;
    if (!force && retryAfter != null && DateTime.now().isBefore(retryAfter)) {
      return;
    }
    final active = _redactionCapabilityPublishInFlight;
    if (active != null) return active;

    late final Future<void> publishing;
    publishing = () async {
      final publisher = DeviceRedactionCapabilityPublisher(
        secureStore: secureStore,
        baseUrl: client.baseUrl,
        instanceId: currentInstance.instanceId,
        serverSpaceId: currentInstance.serverSpaceId,
        accountId: currentAccountId,
        deviceId: currentIdentity.deviceId,
        buildReport:
            ({required int revision, required int syncRedactionVersion}) {
              final unsigned = <String, Object?>{
                'format': 'atermius-sync-redaction-capability-v1',
                'account_id': currentAccountId,
                'device_id': currentIdentity.deviceId,
                'revision': revision,
                'sync_redaction_version': syncRedactionVersion,
              };
              return signDeviceCapabilityReport(unsigned, currentIdentity);
            },
        sendReport: client.updateDeviceRedactionCapabilities,
      );
      try {
        await publisher.publish();
        _publishedRedactionCapabilitiesFor = scopeKey;
        _redactionCapabilityRetryAfter = null;
      } on Object {
        _redactionCapabilityRetryAfter = DateTime.now().add(
          const Duration(minutes: 2),
        );
        rethrow;
      }
    }();
    _redactionCapabilityPublishInFlight = publishing;
    try {
      await publishing;
    } finally {
      if (identical(_redactionCapabilityPublishInFlight, publishing)) {
        _redactionCapabilityPublishInFlight = null;
      }
    }
  }

  @protected
  Map<String, Object?> signDeviceCapabilityReport(
    Map<String, Object?> unsigned,
    DeviceIdentity signer,
  ) {
    final signature = sodium.crypto.sign.detached(
      message: Uint8List.fromList(utf8.encode(canonicalJson(unsigned))),
      secretKey: signer.signing.secretKey,
    );
    return {...unsigned, 'signature': encodeBase64Url(signature)};
  }

  Future<void> refreshDevices({bool background = false}) async {
    try {
      final client = requireApi();
      final auth = session;
      await deviceActivity.pending;
      if (!identical(api, client) || (auth != null && session == null)) return;
      final rows = await client.devices();
      if (!identical(api, client) ||
          (auth != null &&
              (auth.accountId != session?.accountId ||
                  auth.deviceId != session?.deviceId))) {
        return;
      }
      devices = rows;
      notifyListeners();
    } catch (error) {
      showError(friendlyError(error));
      if (!background) rethrow;
    }
  }

  /// Refreshes the device directory for the currently selected Vault. This
  /// includes active devices belonging to every active member, unlike the
  /// account-scoped [devices] list. The server remains authoritative for purge
  /// eligibility; these rows are only a signed, client-verified UI projection.
  Future<void> refreshVaultDeviceRows({
    String? vaultId,
    bool background = false,
    bool recoverCurrentDevice = false,
  }) async {
    final selectedVaultId = vaultId ?? activeVault?.id;
    if (selectedVaultId == null || selectedVaultId.isEmpty) {
      vaultDeviceRows = [];
      vaultDeviceRowsVaultId = null;
      vaultDeviceRowsError = null;
      vaultDeviceRowsLoading = false;
      notifyListeners();
      return;
    }

    final requestGeneration = ++_vaultDeviceRowsRequestGeneration;
    if (activeVault?.id == selectedVaultId) {
      vaultDeviceRowsLoading = true;
      vaultDeviceRowsError = null;
      // Do not present an old snapshot as current readiness if this refresh
      // later fails. The purge endpoint remains authoritative, and the UI
      // should fail closed while it cannot refresh the active Vault roster.
      vaultDeviceRows = [];
      vaultDeviceRowsVaultId = selectedVaultId;
      notifyListeners();
    }
    try {
      final client = requireApi();
      var rows = await client.vaultDevices(selectedVaultId);
      if (recoverCurrentDevice &&
          activeVault?.id == selectedVaultId &&
          await _republishCurrentDeviceRedactionCapabilityIfNeeded(rows)) {
        // The signed report can change only after publication completes. Read
        // the Vault roster again so the readiness result reflects that update.
        rows = await client.vaultDevices(selectedVaultId);
      }
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRows = rows;
        vaultDeviceRowsVaultId = selectedVaultId;
        vaultDeviceRowsError = null;
      }
    } catch (error) {
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRowsError = friendlyError(error);
      }
      if (!background) rethrow;
    } finally {
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRowsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _republishCurrentDeviceRedactionCapabilityIfNeeded(
    List<Map<String, dynamic>> rows,
  ) async {
    final currentIdentity = identity;
    final currentInstance = instance;
    final client = api;
    final currentAccount = account;
    final accountId = currentAccountId;
    if (currentIdentity == null ||
        currentInstance == null ||
        client == null ||
        accountId == null ||
        !currentInstance.capabilities.contains(
          'device_redaction_capability_reports',
        )) {
      return false;
    }
    if ((currentAccount != null &&
            (currentAccount.accountId != accountId ||
                currentAccount.deviceId != currentIdentity.deviceId)) ||
        (session != null &&
            (session!.accountId != accountId ||
                session!.deviceId != currentIdentity.deviceId))) {
      return false;
    }

    Map<String, dynamic>? currentRow;
    for (final row in rows) {
      if (row['device_id'] == currentIdentity.deviceId &&
          row['user_id'] == accountId) {
        currentRow = row;
        break;
      }
    }
    if (currentRow == null ||
        currentRow['status'] != 'active' ||
        currentRow['membership_status'] != 'active') {
      return false;
    }

    final readiness = DeviceRedactionReadiness.fromVaultDeviceRow(
      currentRow,
      crypto: crypto,
    );
    final canRecover =
        readiness.status == DeviceRedactionReadinessStatus.invalidated ||
        (readiness.status == DeviceRedactionReadinessStatus.missing &&
            currentRow.containsKey('redaction_capability_report'));
    if (!canRecover) return false;

    // Explicit user refresh may bypass the automatic publication cache and
    // retry cooldown. The publisher retains its durable revision floor and
    // advances only after a server revision-conflict response.
    await publishClientRedactionCapability(
      client: client,
      currentInstance: currentInstance,
      currentAccountId: accountId,
      currentIdentity: currentIdentity,
      force: true,
    );
    return true;
  }

  List<Map<String, dynamic>> get activeVaultDeviceRows =>
      activeVault?.id != null && vaultDeviceRowsVaultId == activeVault?.id
      ? vaultDeviceRows
      : const <Map<String, dynamic>>[];

  @protected
  void clearVaultDeviceRows() {
    _vaultDeviceRowsRequestGeneration++;
    vaultDeviceRows = [];
    vaultDeviceRowsVaultId = null;
    vaultDeviceRowsLoading = false;
    vaultDeviceRowsError = null;
  }
}
