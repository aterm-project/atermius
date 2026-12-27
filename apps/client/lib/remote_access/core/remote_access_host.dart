// Remote access reads device and login state through this contract. The
// workspace supplies the adapter in src/controller/terminal/remote_bindings.dart.

import 'package:flutter/foundation.dart';

import '../../api/api_client.dart';
import '../../crypto/vault_crypto.dart';
import '../contracts.dart';

abstract interface class RemoteAccessHost {
  ApiClient? get api;
  String? get accountId;
  String? get deviceId;
  String? get serverSpaceId;

  /// Null while the workspace is locked (I31).
  DeviceIdentity? get deviceIdentity;
  Set<String> get serverCapabilities;
  bool get accountWorkspace;

  /// Notifies when the workspace locks or unlocks; [unlocked] is
  /// `!workspaceLocked && identity != null && stage == workspace`.
  Listenable get workspaceUnlocked;
  bool get unlocked;

  /// Absolute app-support path (null on Web). AppController's
  /// `remoteAccessStoragePathForTesting` overrides it (T1, C2 tests).
  Future<String?> storagePath();
  Future<List<Map<String, dynamic>>> accountDevices();
  Future<bool> verifyAccountPasswordLocally(String password);

  /// HKDF of the account key for label_ct (protocol §8); null while locked.
  Future<Uint8List?> sessionLabelKey();

  /// The name of the Host saved on this device for an inbound channel's
  /// destination [address]:[port] (Active Remote Sessions, design §12), or
  /// null when there is none.
  String? savedHostLabel({
    required String address,
    int? port,
    String? protocol,
  });

  /// Generic this-device-only secure storage (ClientSecureStore).
  Future<String?> readDeviceSecret(String name);
  Future<void> writeDeviceSecret(String name, String value);
  String defaultDeviceName();
  String get platform;
  void showNotice(String text, {bool error = false});
  Future<void> refreshSession();

  /// Requester prompts, routed to AppController.askRemotePin with the tab.
  Future<String?> askRemotePin(String? tabId, RemotePinRequest request);

  /// Target approval prompt, routed to AppController.askRemoteAllow.
  Future<bool?> askRemoteAllow(RemoteAllowRequest request);
}
