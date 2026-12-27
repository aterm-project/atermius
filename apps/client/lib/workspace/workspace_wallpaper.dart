import '../domain/vault_wallpaper.dart';
import 'preference_writes.dart';
import 'preference_writes_scope.dart';

/// Account wallpaper is only available in a personal, sole-owner Vault.
class WorkspaceWallpaper {
  const WorkspaceWallpaper(this.records);

  final List<VaultWallpaperRecord> records;

  static WallpaperSyncAvailability availability(
    PreferenceSelection selection, {
    required bool signedIn,
    required bool locked,
    required bool personalSoloOwner,
  }) {
    if (!signedIn) return WallpaperSyncAvailability.signedOut;
    if (locked) return WallpaperSyncAvailability.locked;
    final vault = selection.vault;
    final repository = selection.repository;
    if (vault == null || repository == null || repository.vaultId != vault.id) {
      return WallpaperSyncAvailability.noVault;
    }
    if (!personalSoloOwner) return WallpaperSyncAvailability.sharedVault;
    if (!selection.writable ||
        !repository.canWrite ||
        repository.deletionPending) {
      return WallpaperSyncAvailability.readOnly;
    }
    return selection.loadedFor == vault.id
        ? WallpaperSyncAvailability.available
        : WallpaperSyncAvailability.loading;
  }

  /// Break concurrent creation ties the same way on every device.
  VaultWallpaperRecord? get latest {
    VaultWallpaperRecord? best;
    for (final record in records) {
      if (best == null ||
          record.value.updatedAtMs > best.value.updatedAtMs ||
          (record.value.updatedAtMs == best.value.updatedAtMs &&
              record.id.compareTo(best.id) > 0)) {
        best = record;
      }
    }
    return best;
  }

  PreferenceWrite prepare(
    PreferenceSelection selection,
    VaultWallpaperValue value,
    Map<String, String> revisions,
  ) {
    final repository = selection.writeRepository;
    final existing = latest;
    final record = VaultWallpaperRecord.create(value: value, id: existing?.id);
    return PreferenceWrite(
      repository: repository,
      isCurrent: selection.sameVault,
      recordId: record.id,
      plaintext: record.toJson(),
      replacing: existing != null,
      previousRevision: existing?.revisionId,
      revisions: revisions,
      publish: (revision) {
        records
          ..removeWhere((item) => item.id == record.id)
          ..add(record.copyWith(revisionId: revision));
      },
    );
  }
}
