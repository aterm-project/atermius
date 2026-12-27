import 'dart:typed_data';

import '../api/api_client.dart';
import '../auth/key_comparison.dart';
import '../crypto/key_envelope_rules.dart';
import '../crypto/membership_rules.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../storage/offline_vault_catalog.dart';
import '../sync/sync_repository.dart';
import 'vault_key_store.dart';

List<MembershipSuccession> validateVaultOwnerChain({
  required String vaultId,
  required List<VerifiedMembership> chain,
  required Map<String, Map<String, dynamic>> directory,
}) {
  try {
    return validateMembershipChainRules(
      chain: chain,
      signerUserId: (deviceId) => directory[deviceId]?['user_id'] as String?,
    );
  } on MembershipRuleException catch (error) {
    throw FormatException(switch (error.violation) {
      MembershipRuleViolation.noMembers =>
        currentL10n.vaultVaultidMembershipHasNoMembers(vaultId),
      MembershipRuleViolation.invalidMember =>
        currentL10n.vaultVaultidMembershipHasAnInvalid(vaultId),
      MembershipRuleViolation.ownerCount =>
        currentL10n.vaultVaultidMembershipMustContainExactly(vaultId),
      MembershipRuleViolation.signerAbsent =>
        currentL10n.vaultVaultidMembershipSignerIsAbsent(vaultId),
      MembershipRuleViolation.transferOnOwnerManifest =>
        currentL10n.vaultVaultidHasAnOwnershipTransfer(vaultId),
      MembershipRuleViolation.ownerChangedWithoutTransfer =>
        currentL10n.vaultVaultidChangedOwnerWithoutA(vaultId),
      MembershipRuleViolation.versionOrder ||
      MembershipRuleViolation.notSigned ||
      MembershipRuleViolation.managerStep ||
      MembershipRuleViolation.succession =>
        currentL10n.vaultVaultidMembershipWasNotSigned(vaultId),
      MembershipRuleViolation.transferMetadata =>
        currentL10n.vaultVaultidOwnershipTransferMetadataIs(vaultId),
      MembershipRuleViolation.transferRules =>
        currentL10n.vaultVaultidOwnershipTransferDoesNot(vaultId),
      MembershipRuleViolation.transferChangedMembers =>
        currentL10n.vaultVaultidOwnershipTransferUnexpectedlyChanged(vaultId),
      MembershipRuleViolation.transferChangedUnrelated =>
        currentL10n.vaultVaultidOwnershipTransferChangedUnrelated(vaultId),
    });
  }
}

class VaultLoadSuperseded implements Exception {
  const VaultLoadSuperseded();
}

/// Published synchronously only once every descriptor has been verified.
class HydratedVaults {
  final descriptors = <VaultDescriptor>[];
  final keys = <String, Uint8List>{};
  final byVersion = <String, Map<String, Uint8List>>{};
  final names = <String, String>{};
  final verifiedVaults = <String, CachedVault>{};
  final soloOwned = <String>{};
  final successions = <String, List<MembershipSuccession>>{};
  final latest = <String, VerifiedMembership>{};

  VaultDescriptor? select(String? preferredVaultId) =>
      descriptors.where((vault) => vault.id == preferredVaultId).firstOrNull ??
      descriptors.firstOrNull;
}

/// One load's trust context. Live and cached directories use exactly the same
/// chain, envelope and name verification. Cached reads never need a bearer.
class VaultHydrator {
  VaultHydrator({
    required this.client,
    required this.crypto,
    required this.accountId,
    required this.currentIdentity,
    required this.instance,
    required this.signerCache,
    required this.isCurrent,
    required this.unlocking,
    required this.refreshSession,
  });

  final ApiClient client;
  final VaultCrypto crypto;
  final String accountId;
  final DeviceIdentity currentIdentity;
  final InstanceInfo? instance;
  final VerifiedSignerDirectoryCache signerCache;
  final bool Function() isCurrent;
  final bool Function() unlocking;
  final Future<bool> Function(bool duringUnlock) refreshSession;

  void _requireCurrent() {
    if (!isCurrent()) throw const VaultLoadSuperseded();
  }

  Future<T> _read<T>(Future<T> Function() request) async {
    final duringUnlock = unlocking();
    try {
      return await request();
    } on ApiException catch (error) {
      if (error.statusCode != 401 || error.code != 'AUTH_REQUIRED') rethrow;
      // Refresh rotation replaces the server's active access-token hash at
      // once. A GET that was sent with the previous bearer can therefore fail
      // even though this tab (or another tab) already has the new session.
      // Reconcile the encrypted snapshot under SessionRefreshLock and retry
      // this idempotent hydration read once with the current bearer.
      _requireCurrent();
      final recovered = await refreshSession(duringUnlock);
      if (!recovered) rethrow;
      _requireCurrent();
      return request();
    }
  }

  Future<void> hydrate({
    OfflineVaultCatalog? source,
    String? Function()? profileAccountId,
    Uint8List? Function()? accountKeyForEnrollment,
    Future<bool> Function(Uint8List key, Set<String> ids)? installMissing,
    required void Function(List<VaultDescriptor>) onListed,
    required void Function(HydratedVaults) publish,
  }) async {
    final result = HydratedVaults();
    final loadedSignerDirectories = <String, Map<String, Uint8List>>{};
    final loadedSignerDirectoryTickets = <String, int?>{};
    final signerCacheGeneration = signerCache.generation;
    final signerCacheInstance = instance;
    final openedKeyBuffers = <Uint8List>{};
    var keysTransferred = false;
    try {
      _requireCurrent();
      Future<List<VaultDescriptor>> listVaults() => _read(client.vaults);
      var listed = source == null
          ? await listVaults()
          : [for (final v in source.vaults.values) v.descriptor];
      _requireCurrent();
      // An existing device can predate a team Vault. Restore only this
      // account's missing envelopes, then verify the normal signed chain.
      final accountKey = source == null
          ? accountKeyForEnrollment?.call()
          : null;
      if (accountKey != null && installMissing != null) {
        final missing = <String>{
          for (final vault in listed)
            if (vault.organizationId != null &&
                vault.status == 'active' &&
                !vault.keyEnvelopes.any(
                  (e) =>
                      e['recipient_device_id'] == currentIdentity.deviceId &&
                      e['key_epoch'].toString() == vault.activeKeyEpoch,
                ))
              vault.id,
        };
        if (missing.isNotEmpty) {
          final key = Uint8List.fromList(accountKey);
          try {
            if (await installMissing(key, missing)) {
              _requireCurrent();
              listed = await listVaults();
            }
          } finally {
            key.fillRange(0, key.length, 0);
          }
          _requireCurrent();
        }
      }
      onListed(listed);
      for (final vault in listed) {
        final signerCacheScope = signerCacheInstance == null
            ? null
            : SignerDirectoryCacheScope(
                serverBaseUrl: client.baseUrl,
                serverSpaceId: signerCacheInstance.serverSpaceId,
                instanceId: signerCacheInstance.instanceId,
                accountId: accountId,
                vaultId: vault.id,
              );
        if (signerCacheScope != null) {
          loadedSignerDirectoryTickets[vault.id] = signerCache.beginRefresh(
            signerCacheScope,
            generation: signerCacheGeneration,
          );
        }
      }

      final allDevices = source != null
          ? const <Map<String, dynamic>>[]
          : await _read(() => client.devices());
      _requireCurrent();
      final signerKeys = <String, Uint8List>{};
      for (final device in allDevices) {
        final id = device['device_id'] as String?;
        final key = device['signing_public_key'] as String?;
        if (id != null && key != null) signerKeys[id] = decodeBase64Url(key);
      }
      signerKeys[currentIdentity.deviceId] = currentIdentity.signing.publicKey;

      for (final vault in listed) {
        _requireCurrent();
        final cached = source?.vaults[vault.id];
        if (source != null && cached == null) {
          throw const FormatException('Invalid cached Vault.');
        }
        final vaultDevices = cached != null
            ? cached.devices
            : await _read(() => client.vaultDevices(vault.id));
        _requireCurrent();
        final vaultDirectoryRows = [...allDevices, ...vaultDevices];
        final directory = <String, Map<String, dynamic>>{};
        for (final device in vaultDirectoryRows) {
          final id = device['device_id'] as String?;
          final key = device['signing_public_key'] as String?;
          if (id == null || key == null) continue;
          directory[id] = device;
          signerKeys[id] = decodeBase64Url(key);
        }
        final membershipResponse = cached != null
            ? {'manifests': cached.memberships}
            : await _read(() => client.membership(vault.id));
        _requireCurrent();
        final rawMemberships =
            (membershipResponse['manifests'] ??
                    membershipResponse['memberships'] ??
                    membershipResponse['entries'] ??
                    membershipResponse['chain'])
                as List<dynamic>? ??
            const [];
        final memberships = rawMemberships
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList(growable: false);
        final verifiedMemberships = await crypto.verifyMembershipChain(
          vaultId: vault.id,
          entries: memberships,
          signerPublicKeys: signerKeys,
          expectedLatestVersion: int.parse(vault.membershipVersion),
        );
        _requireCurrent();
        result.successions[vault.id] = validateVaultOwnerChain(
          vaultId: vault.id,
          chain: verifiedMemberships,
          directory: directory,
        );
        try {
          loadedSignerDirectories[vault.id] = validatedSignerDirectory(
            identity: currentIdentity,
            devices: vaultDirectoryRows,
          );
          if (source == null && vault.status == 'active') {
            result.verifiedVaults[vault.id] = CachedVault(
              vault,
              directory.values.toList(growable: false),
              memberships,
            );
          }
        } on FormatException {
          if (source != null) rethrow;
          // A malformed directory entry that was irrelevant to membership
          // verification must not become an offline decryption authority.
          // The repository can still retry an online refresh later.
        }
        final latestMembership = verifiedMemberships.last;
        result.latest[vault.id] = latestMembership;
        if ((latestMembership.manifest['key_epoch'] as num?)?.toInt() !=
            int.tryParse(vault.activeKeyEpoch)) {
          throw FormatException(
            currentL10n.vaultIdLatestSignedMembershipEpoch(vault.id),
          );
        }
        final currentAccountId = profileAccountId?.call() ?? accountId;
        final currentMember = (latestMembership.manifest['members'] as List)
            .any(
              (member) =>
                  member is Map &&
                  member['user_id'] == currentAccountId &&
                  member['state'] == 'active',
            );
        if (!currentMember) {
          throw FormatException(
            currentL10n.vaultIdMembershipDoesNotInclude(vault.id),
          );
        }
        // Only this account (as Owner) is or may become a member: data in it
        // reaches no other account (the account wallpaper lives here).
        final signedMembers = latestMembership.manifest['members'] as List;
        if (signedMembers.every(
              (member) =>
                  member is Map &&
                  (member['user_id'] == currentAccountId ||
                      member['state'] == 'revoked'),
            ) &&
            signedMembers.any(
              (member) =>
                  member is Map &&
                  member['user_id'] == currentAccountId &&
                  member['state'] == 'active' &&
                  member['role'] == 'owner',
            )) {
          result.soloOwned.add(vault.id);
        }
        final (:activeKey, :epochKeys) = await _openKeys(
          vault,
          currentAccountId,
          verifiedMemberships,
          directory,
          signerKeys,
          openedKeyBuffers,
        );
        _requireCurrent();
        result.byVersion[vault.id] = epochKeys;
        result.keys[vault.id] = activeKey;
        final (:name, :nameEnvelope) = await _openName(
          vault,
          latestMembership,
          activeKey,
          epochKeys,
        );
        _requireCurrent();
        if (name != null) result.names[vault.id] = name;
        result.descriptors.add(
          VaultDescriptor(
            id: vault.id,
            role: vault.role,
            activeKeyEpoch: vault.activeKeyEpoch,
            membershipVersion: vault.membershipVersion,
            encryptedDisplayNameEnvelope: nameEnvelope,
            keyEnvelopes: vault.keyEnvelopes,
            status: vault.status,
            requestedAt: vault.requestedAt,
            purgeAfter: vault.purgeAfter,
            canCancel: vault.canCancel,
            canWrite: vault.canWrite,
            adminVisible: vault.adminVisible, // credential-visibility
          ),
        );
      }
      // No await is allowed between checking the generation and publication.
      _requireCurrent();
      final infoForSignerScope = signerCacheInstance;
      if (infoForSignerScope != null) {
        for (final entry in loadedSignerDirectories.entries) {
          signerCache.publishHydrated(
            SignerDirectoryCacheScope(
              serverBaseUrl: client.baseUrl,
              serverSpaceId: infoForSignerScope.serverSpaceId,
              instanceId: infoForSignerScope.instanceId,
              accountId: accountId,
              vaultId: entry.key,
            ),
            generation: signerCacheGeneration,
            ticket: loadedSignerDirectoryTickets[entry.key],
            signers: entry.value,
          );
        }
      }
      publish(result);
      final committedKeyBuffers = <Uint8List>{
        ...result.keys.values,
        for (final versions in result.byVersion.values) ...versions.values,
      };
      for (final key in openedKeyBuffers) {
        if (!committedKeyBuffers.contains(key)) {
          key.fillRange(0, key.length, 0);
        }
      }
      keysTransferred = true;
    } finally {
      if (!keysTransferred) {
        for (final key in openedKeyBuffers) {
          key.fillRange(0, key.length, 0);
        }
      }
    }
  }

  Future<({Uint8List activeKey, Map<String, Uint8List> epochKeys})> _openKeys(
    VaultDescriptor vault,
    String recipientAccountId,
    List<VerifiedMembership> verifiedMemberships,
    Map<String, Map<String, dynamic>> directory,
    Map<String, Uint8List> signerKeys,
    Set<Uint8List> openedKeyBuffers,
  ) async {
    final addressed = vault.keyEnvelopes.where(
      (item) => item['recipient_device_id'] == currentIdentity.deviceId,
    );
    if (addressed.isEmpty) {
      throw FormatException(currentL10n.vaultIdHasNoKeyEnvelope2(vault.id));
    }
    final epochKeys = <String, Uint8List>{};
    final keysByEpoch = <int, Uint8List>{};
    for (final envelope in addressed) {
      final membershipVersion =
          (envelope['membership_version'] as num?)?.toInt() ??
          int.parse(vault.membershipVersion);
      final membership = verifiedMemberships
          .where((item) => item.version == membershipVersion)
          .firstOrNull;
      if (membership == null) {
        throw FormatException(currentL10n.vaultIdKeyEnvelopeRefersTo(vault.id));
      }
      final signerId =
          envelope['signer_device_id'] as String? ?? membership.signerDeviceId;
      final signerDevice = directory[signerId];
      final signerUserId = signerDevice?['user_id'] as String?;
      if (signerDevice == null ||
          !mayHaveSignedKeyEnvelope(
            membership: membership,
            signerUserId: signerUserId,
            manifestSignerUserId:
                directory[membership.signerDeviceId]?['user_id'] as String?,
            recipientUserId: recipientAccountId,
          )) {
        throw FormatException(currentL10n.vaultIdKeyEnvelopeSignerIs(vault.id));
      }
      final epoch =
          (envelope['key_epoch'] as num?)?.toInt() ??
          int.parse(vault.activeKeyEpoch);
      if ((membership.manifest['key_epoch'] as num?)?.toInt() != epoch) {
        throw FormatException(
          currentL10n.vaultIdKeyEnvelopeEpochDoes(vault.id),
        );
      }
      final signerPublicKey = signerKeys[signerId];
      if (signerPublicKey == null) {
        throw FormatException(currentL10n.theSigningDeviceForVaultId(vault.id));
      }
      final key = await crypto.openVaultKeyEnvelope(
        vaultId: vault.id,
        deviceId: currentIdentity.deviceId,
        identity: currentIdentity,
        keyEnvelope: envelope,
        signerPublicKey: signerPublicKey,
      );
      openedKeyBuffers.add(key);
      _requireCurrent();
      final previousEpochKey = keysByEpoch[epoch];
      if (previousEpochKey != null &&
          !constantTimeBytesEqual(previousEpochKey, key)) {
        throw FormatException(
          currentL10n.vaultIdHasConflictingDeviceKeys(vault.id),
        );
      }
      keysByEpoch[epoch] = key;
      epochKeys[vaultVersionKey('$epoch', '$membershipVersion')] = key;
    }
    // The data key is stable for an epoch even when signed membership
    // manifests advance without rekeying. Records written under a later
    // membership version still use that epoch's existing key envelope.
    // Alias the verified epoch key for every manifest in the same epoch so
    // local records remain decryptable after a later key rotation.
    for (final membership in verifiedMemberships) {
      final epoch = (membership.manifest['key_epoch'] as num?)?.toInt();
      final key = epoch == null ? null : keysByEpoch[epoch];
      if (epoch != null && key != null) {
        epochKeys[vaultVersionKey('$epoch', '${membership.version}')] = key;
      }
    }
    final exactActiveKey =
        epochKeys[vaultVersionKey(
          vault.activeKeyEpoch,
          vault.membershipVersion,
        )];
    final activeKey =
        exactActiveKey ??
        epochKeys.entries
            .where((entry) => entry.key.startsWith('${vault.activeKeyEpoch}:'))
            .map((entry) => entry.value)
            .firstOrNull;
    if (activeKey == null) {
      throw FormatException(currentL10n.vaultIdHasNoKeyEnvelope(vault.id));
    }
    return (activeKey: activeKey, epochKeys: epochKeys);
  }

  Future<({String? name, Map<String, dynamic>? nameEnvelope})> _openName(
    VaultDescriptor vault,
    VerifiedMembership membership,
    Uint8List activeKey,
    Map<String, Uint8List> epochKeys,
  ) async {
    String? name;
    final signedNameEnvelope = membership.manifest['display_name_envelope'];
    final Map<String, dynamic>? nameEnvelope;
    if (signedNameEnvelope != null) {
      if (signedNameEnvelope is! Map) {
        throw FormatException(
          currentL10n.vaultIdSignedDisplayNameEnvelope(vault.id),
        );
      }
      nameEnvelope = Map<String, dynamic>.from(signedNameEnvelope);
      name = await crypto.decryptVaultName(
        vaultId: vault.id,
        vaultKey: activeKey,
        envelope: nameEnvelope,
      );
      _requireCurrent();
    } else {
      nameEnvelope = vault.encryptedDisplayNameEnvelope;
      if (nameEnvelope != null) {
        Object? lastNameError;
        final candidates = <Uint8List>[
          activeKey,
          ...epochKeys.values.where((key) => !identical(key, activeKey)),
        ];
        for (final candidate in candidates) {
          try {
            name = await crypto.decryptVaultName(
              vaultId: vault.id,
              vaultKey: candidate,
              envelope: nameEnvelope,
            );
            _requireCurrent();
            lastNameError = null;
            break;
          } catch (error) {
            _requireCurrent();
            lastNameError = error;
          }
        }
        if (lastNameError != null) {
          throw FormatException(
            currentL10n.vaultIdLegacyDisplayNameEnvelope(vault.id),
          );
        }
      }
    }
    return (name: name, nameEnvelope: nameEnvelope);
  }
}
