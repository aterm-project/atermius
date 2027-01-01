// Hosts open in a tab on another device of this account (Session Sync).
// The Home list puts them first, tinted like running Server Sync windows,
// and opening one attaches to that tab (design §7.8).
import 'package:flutter/foundation.dart' show immutable;

import '../domain/models.dart' show HostProtocol;
import '../remote_access/attach/remote_session_host_protocol.dart';
import '../remote_access/contracts.dart';

/// One tab of a saved Host that another device shares.
@immutable
class DeviceHostWindow {
  const DeviceHostWindow(this.device, this.session);
  final RemoteDeviceView device;
  final RemoteSessionInfo session;

  /// Which of the Host's protocols the tab uses (a multi-protocol Host may
  /// be open with SSH on one device and RDP on another).
  HostProtocol? get hostProtocol =>
      hostProtocolOfRemoteSession(session.protocol);
}

/// The tabs of saved Hosts of [vaultId] that other devices share now, by
/// Host id, oldest first.
///
/// A device counts while it can be reached (online, Remote Access on,
/// unlocked) and shares its sessions (Session Sync). A tab
/// counts while it is connected and can be attached here: not a Server Sync
/// window (the server lists those itself), and of a kind this device can
/// show ([desktopAttach]: remote desktops can be shown here).
Map<String, List<DeviceHostWindow>> deviceHostWindows(
  Iterable<RemoteDeviceView> devices, {
  required String? vaultId,
  required String? selfDeviceId,
  required bool desktopAttach,
}) {
  final self = selfDeviceId?.toLowerCase();
  final windows = <String, List<DeviceHostWindow>>{};
  for (final device in devices) {
    if (device.isSelf ||
        device.deviceId.toLowerCase() == self ||
        // A PIN lockout is the target's to enforce: requesters still dial a
        // device that advertises one (design §7.11), so its tabs stay listed.
        (device.availability != RemoteDeviceAvailability.available &&
            device.availability != RemoteDeviceAvailability.pinLocked) ||
        !device.sessionSync) {
      continue;
    }
    final terminal = device.features.contains(RemoteFeature.attachTerminal);
    final desktop =
        desktopAttach && device.features.contains(RemoteFeature.attachDesktop);
    for (final session in device.sessions) {
      final hostId = session.hostId;
      if (hostId == null ||
          session.kind != RemoteSessionKind.host ||
          (session.vaultId != null && session.vaultId != vaultId) ||
          !session.attachable ||
          session.via == RemoteSessionVia.server ||
          session.state != RemoteSessionState.connected) {
        continue;
      }
      final shown = switch (session.protocol) {
        RemoteSessionProtocol.ssh || RemoteSessionProtocol.telnet => terminal,
        RemoteSessionProtocol.rdp ||
        RemoteSessionProtocol.vnc ||
        RemoteSessionProtocol.adb => desktop,
        RemoteSessionProtocol.console || RemoteSessionProtocol.serial => false,
      };
      if (shown)
        (windows[hostId] ??= []).add(DeviceHostWindow(device, session));
    }
  }
  for (final list in windows.values) {
    list.sort((a, b) => a.session.startedAt.compareTo(b.session.startedAt));
  }
  return windows;
}
