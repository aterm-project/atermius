/// What the server says about the managers of a Vault. Only for display and
/// for preparing a request: who is a manager is decided by the signed
/// manifest, never by this.
library;

/// A Vault this account was in and holds no key for yet: its owner or a
/// manager has to hand the current one over.
class PendingVaultAccess {
  const PendingVaultAccess({
    required this.vaultId,
    required this.ownerUsername,
    this.organizationId,
    this.organizationName,
  });

  factory PendingVaultAccess.fromJson(Map<dynamic, dynamic> json) {
    final organization = json['organization'];
    return PendingVaultAccess(
      vaultId: '${json['vault_id']}',
      ownerUsername: '${json['owner_username']}',
      organizationId: organization is Map ? '${organization['org_id']}' : null,
      organizationName: organization is Map ? '${organization['name']}' : null,
    );
  }

  final String vaultId;
  final String ownerUsername;
  final String? organizationId;
  final String? organizationName;

  /// The Vault's name is sealed with the key that is missing.
  String get label => organizationName ?? ownerUsername;
}

/// A member device that cannot verify manager-signed membership yet.
class VaultUnreadyDevice {
  const VaultUnreadyDevice({
    required this.username,
    required this.deviceName,
    this.lastUsed,
    this.deviceId,
  });

  factory VaultUnreadyDevice.fromJson(Map<dynamic, dynamic> json) =>
      VaultUnreadyDevice(
        username: '${json['username']}',
        deviceName: '${json['device_name']}',
        lastUsed: DateTime.tryParse('${json['last_used_at']}'),
        deviceId: json['device_id'] as String?,
      );

  final String username;
  final String deviceName;
  final DateTime? lastUsed;

  /// Only for this account's own devices.
  final String? deviceId;
}

class VaultManagersOverview {
  const VaultManagersOverview({
    required this.unreadyDevices,
    required this.canSucceed,
    required this.ownerUsername,
    this.unavailableUserIds = const {},
    this.dormantDevices = const [],
  });

  factory VaultManagersOverview.fromJson(Map<String, dynamic> json) {
    final owner = json['owner'];
    return VaultManagersOverview(
      unreadyDevices: [
        for (final item in json['unready_devices'] as List? ?? const [])
          VaultUnreadyDevice.fromJson(item as Map),
      ],
      dormantDevices: [
        for (final item in json['dormant_devices'] as List? ?? const [])
          VaultUnreadyDevice.fromJson(item as Map),
      ],
      canSucceed: json['can_succeed'] == true,
      ownerUsername: owner is Map ? '${owner['username']}' : '',
      unavailableUserIds: {
        for (final id in json['unavailable_user_ids'] as List? ?? const [])
          '$id',
      },
    );
  }

  final List<VaultUnreadyDevice> unreadyDevices;

  /// Unused for a month: not in the way, but too old to open the Vault once a
  /// manager has signed, until updated.
  final List<VaultUnreadyDevice> dormantDevices;
  final bool canSucceed;
  final String ownerUsername;

  /// Members whose account is not active: a succession sends them no key.
  final Set<String> unavailableUserIds;
}

/// Appointing was refused until these devices run a newer app.
class VaultManagerDevicesNotReady implements Exception {
  const VaultManagerDevicesNotReady(this.devices);

  final List<VaultUnreadyDevice> devices;
}
