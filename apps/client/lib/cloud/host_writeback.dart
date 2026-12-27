import '../domain/models.dart';

/// Opaque workspace lifetime, including switches away and back to the same Vault.
typedef HostWritebackScope = ({String vaultId, Object token});

/// What a live connection can use to update a saved cloud Host.
abstract interface class CloudHostWriteback {
  /// Null when the workspace is locked or no longer available.
  HostWritebackScope? get hostWritebackScope;

  /// Latest saved view for the connection's protocol, or null after removal.
  HostRecord? savedHostFor(HostRecord held);

  /// Recheck the caller's context inside the serialized revision-checked write.
  Future<void> saveHostAtRevision(
    HostRecord host, {
    required String expectedRevisionId,
    bool Function()? isCurrentContext,
  });

  void followHostObservationSave(HostRecord before, HostRecord saved);
}
