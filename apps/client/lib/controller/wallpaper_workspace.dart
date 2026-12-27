import 'package:flutter/foundation.dart' show Listenable;

import '../api/api_client.dart';
import '../crypto/host_attachment_crypto.dart';
import '../domain/vault_wallpaper.dart';

/// Account restoration and Vault access needed to sync a device wallpaper.
abstract interface class WallpaperWorkspace implements Listenable {
  AuthSession? get session;
  bool get readingLastDeviceAccount;
  bool get storedSessionChecked;
  String? get lastDeviceAccountId;

  WallpaperSyncAvailability get wallpaperSyncAvailability;
  String? get wallpaperSyncVaultId;
  VaultWallpaperRecord? get accountWallpaperRecord;
  ApiClient? get api;
  HostAttachmentCrypto wallpaperImageCrypto();
  Future<void> saveAccountWallpaper(
    VaultWallpaperValue value, {
    required String vaultId,
  });
}
