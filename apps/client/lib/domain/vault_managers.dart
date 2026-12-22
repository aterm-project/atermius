/// What the server says about the managers of a Vault. Only for display and
/// for preparing a request: who is a manager is decided by the signed
/// manifest, never by this.
library;

/// A member device that cannot verify manager-signed membership yet.
class VaultUnreadyDevice {
  const VaultUnreadyDevice({required this.username, required this.deviceName});

  final String username;
  final String deviceName;
}

class VaultManagersOverview {
  const VaultManagersOverview({
    required this.unreadyDevices,
    required this.canSucceed,
    required this.ownerUsername,
    this.unavailableUserIds = const {},
  });

  factory VaultManagersOverview.fromJson(Map<String, dynamic> json) {
    final owner = json['owner'];
    return VaultManagersOverview(
      unreadyDevices: [
        for (final item in json['unready_devices'] as List? ?? const [])
          VaultUnreadyDevice(
            username: '${(item as Map)['username']}',
            deviceName: '${item['device_name']}',
          ),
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
