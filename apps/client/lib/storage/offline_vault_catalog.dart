import 'dart:convert';

import '../api/api_client.dart';
import '../auth/session_startup.dart';

/// Inputs to the normal Vault verifier. Only device-addressed sealed keys,
/// signed membership history and the public signing directory are retained.
/// Record contents and pending edits stay in the encrypted sync database.
class CachedVault {
  CachedVault(this.descriptor, this.devices, this.memberships);

  final VaultDescriptor descriptor;
  final List<Map<String, dynamic>> devices;
  final List<Map<String, dynamic>> memberships;

  bool matches(VaultDescriptor current) =>
      current.status == 'active' &&
      descriptor.id == current.id &&
      descriptor.activeKeyEpoch == current.activeKeyEpoch &&
      descriptor.membershipVersion == current.membershipVersion &&
      descriptor.role == current.role &&
      descriptor.canWrite == current.canWrite;

  Map<String, Object?> encode(String deviceId) => {
    'vault_id': descriptor.id,
    'role': descriptor.role,
    'active_key_epoch': descriptor.activeKeyEpoch,
    'membership_version': descriptor.membershipVersion,
    'can_write': descriptor.canWrite,
    'admin_visible': descriptor.adminVisible,
    if (descriptor.organizationId != null)
      'organization': {
        'org_id': descriptor.organizationId,
        'name': descriptor.organizationName,
      },
    'name_envelope': descriptor.encryptedDisplayNameEnvelope,
    'key_envelopes': [
      for (final item in descriptor.keyEnvelopes)
        if (item['recipient_device_id'] == deviceId) item,
    ],
    'devices': [
      for (final device in devices)
        {
          'device_id': device['device_id'],
          'user_id': device['user_id'],
          'signing_public_key': device['signing_public_key'],
        },
    ],
    'memberships': memberships,
  };

  factory CachedVault.decode(Map<String, dynamic> data) => CachedVault(
    VaultDescriptor.fromJson(data),
    (data['devices'] as List).cast<Map<String, dynamic>>(),
    (data['memberships'] as List).cast<Map<String, dynamic>>(),
  );
}

class OfflineVaultCatalog {
  OfflineVaultCatalog(this.hint, this.instance, this.vaults, this.selected);

  final SessionResumeHint hint;
  final InstanceInfo instance;
  final Map<String, CachedVault> vaults;
  final String? selected;

  String encode() => jsonEncode({
    'generation': instance.generation,
    'protocol_version': instance.protocolVersion,
    'selected': selected,
    'vaults': [for (final v in vaults.values) v.encode(hint.deviceId)],
  });

  factory OfflineVaultCatalog.decode(
    String encoded,
    SessionResumeHint hint,
    Map<String, Object> scope,
  ) {
    final data = jsonDecode(encoded) as Map<String, dynamic>;
    final vaults = <String, CachedVault>{};
    for (final row in data['vaults'] as List) {
      final vault = CachedVault.decode(row as Map<String, dynamic>);
      final id = vault.descriptor.id;
      if (id.isEmpty ||
          vaults.containsKey(id) ||
          vault.descriptor.status != 'active' ||
          vault.descriptor.keyEnvelopes.isEmpty ||
          vault.descriptor.keyEnvelopes.any(
            (item) => item['recipient_device_id'] != hint.deviceId,
          )) {
        throw const FormatException('Invalid cached Vault.');
      }
      vaults[id] = vault;
    }
    if (vaults.isEmpty) throw const FormatException('Empty Vault cache.');
    return OfflineVaultCatalog(
      hint,
      InstanceInfo(
        instanceId: scope['instance_id'] as String,
        serverSpaceId: scope['server_space_id'] as String,
        signingPublicKey: scope['signing_public_key'] as String,
        generation: data['generation'] as String,
        protocolVersion: data['protocol_version'] as int,
        setupRequired: false,
        capabilities: const [],
      ),
      vaults,
      data['selected'] as String?,
    );
  }
}
