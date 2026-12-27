import 'package:flutter/foundation.dart' show Listenable;

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../domain/models.dart';
import '../storage/client_database.dart';

/// The signed-in destination for a resumable LocalVault migration.
abstract interface class MigrationWorkspace implements Listenable {
  bool get authenticated;
  bool get workspaceLocked;
  bool get restoringStoredSession;
  Object get authScopeToken;
  InstanceInfo? get instance;
  String? get currentAccountId;
  DeviceIdentity? get identity;
  VaultDescriptor? get activeVault;
  String? get preferenceError;
  ClientDatabase get database;

  String vaultNameFor(String vaultId);
  String friendlyError(Object error);
  Future<bool> migrationDestinationIsCurrent(String instanceId);
  Future<({String vaultId, String payloadJson})> prepareMigrationVaultCreation(
    String name,
  );
  Future<void> createOrResumeMigrationVault({
    required String vaultId,
    required String payloadJson,
  });
  Future<void> synchronizeMigrationTarget(String targetVaultId);
  Future<Map<String, Object?>> encryptMigrationRecord({
    required String targetVaultId,
    required String recordId,
    required Map<String, Object?> plaintext,
  });
  Future<ExactCreateOperationResult> enqueueMigrationEnvelope({
    required String targetVaultId,
    required Map<String, Object?> envelope,
  });
}

/// Catalog and scoped mutations used to apply or roll back a Termius import.
abstract interface class RecordImportWorkspace {
  VaultDescriptor? get activeVault;
  List<HostRecord> get hosts;
  List<GroupRecord> get groups;
  List<CredentialRecord> get credentials;

  /// Identifies one repository lifetime, even if the same Vault is reopened.
  Object? get recordWriteScope;
  Future<String> createGroupInScope(GroupRecord group, {required Object scope});
  Future<String> createHostInScope(HostRecord host, {required Object scope});
  Future<String> createCredentialInScope(
    CredentialRecord credential, {
    required Object scope,
  });
  Future<bool> recordExistsInScope(String recordId, {required Object scope});
  Future<void> deleteCreatedRecordAtRevision({
    required String recordId,
    required RecordKind kind,
    required String revisionId,
    required Object scope,
  });
}
