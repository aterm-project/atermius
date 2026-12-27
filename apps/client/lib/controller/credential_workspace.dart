import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:sodium/sodium_sumo.dart';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';

/// Live account and device bindings shared by both credential workflows.
/// Operations recheck these bindings after asynchronous work.
abstract interface class CredentialAccountScope {
  ApiClient? get api;
  InstanceInfo? get instance;
  AccountProfile? get account;
  DeviceIdentity? get identity;
  SodiumSumo get sodium;
}

/// Observes visibility changes and deposits keys held by this device.
abstract interface class CredentialVisibilityWorkspace
    implements CredentialAccountScope, Listenable {
  AuthSession? get session;
  List<VaultDescriptor> get vaults;
  DateTime? get lastSuccessfulSyncAt;
  bool get workspaceLocked;

  /// Returns a disposable copy only for an unambiguous Vault key at this
  /// epoch. The caller must zero the copy after building the deposit.
  Uint8List? copyVaultKeyForCredentialEscrow(String vaultId, int keyEpoch);

  void applyCredentialVisibilityVaultFlags(Map<String, bool> flags);
}

/// Administrators reauthenticate to unwrap escrow material. The viewer
/// opens Vault keys from verified deposits independently of the local Vaults.
abstract interface class CredentialEscrowAdminWorkspace
    implements CredentialAccountScope {
  bool get isInstanceAdmin;
  String? get authenticatedUsername;
  VaultCrypto get crypto;
  Future<Map<String, dynamic>> preloginCurrentAccount(ApiClient client);
}
