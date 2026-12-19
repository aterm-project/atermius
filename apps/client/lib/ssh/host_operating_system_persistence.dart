import '../app_controller.dart';
import '../domain/host_operating_system.dart';
import '../domain/models.dart';
import '../storage/local_host_repository.dart';

/// Best-effort encrypted metadata updates. Callers capture their connection,
/// workspace generation, and profile/account scope in [isCurrentConnection].
/// Re-read the current Host and use revision CAS so a delayed probe cannot
/// overwrite edits, resurrect a deleted Host, or cross workspace boundaries.
///
/// A multi-protocol Host keeps one detected system in its shared manifest,
/// marked with the endpoint it was observed through. The saved record is
/// compared, and returned, as its view for the protocol the connection used
/// ([HostRecord.tryForProtocol]), so saving it keeps every other protocol; a
/// Host that no longer offers that protocol is left alone.
class HostOperatingSystemPersistence {
  static HostRecord? _view(HostRecord? saved, HostRecord connected) =>
      saved?.tryForProtocol(connected.protocol);

  static bool _sameEndpoint(HostRecord current, HostRecord connected) =>
      current.id == connected.id &&
      // SSH probes the system; RDP reads what the server states (NLA).
      (connected.protocol == HostProtocol.ssh ||
          connected.protocol == HostProtocol.rdp) &&
      current.protocol == connected.protocol &&
      current.address == connected.address &&
      current.port == connected.port &&
      current.username == connected.username &&
      current.jumpHostId == connected.jumpHostId;

  /// A [bannerFallback] observation is low confidence (the SSH banner names
  /// the server software, not the whole system): it only identifies a Host
  /// whose system is still unknown and never replaces an observation.
  static bool _keepExisting(
    HostOperatingSystem? current,
    HostOperatingSystem observation, {
    bool bannerFallback = false,
  }) =>
      current != null &&
      (bannerFallback ||
          current.sameSystem(observation) ||
          (current.family == observation.family &&
              current.distributionId != null &&
              observation.distributionId == null));

  static Future<HostRecord?> saveLocal({
    required LocalHostRepository repository,
    required HostRecord connectedHost,
    required HostOperatingSystem? observation,
    bool bannerFallback = false,
    required bool Function() isCurrentConnection,
  }) async {
    if (observation == null || !isCurrentConnection()) return null;
    try {
      final current = _view(
        await repository.getHost(connectedHost.id),
        connectedHost,
      );
      if (current == null ||
          current.revisionId == null ||
          !_sameEndpoint(current, connectedHost) ||
          !isCurrentConnection()) {
        return null;
      }
      if (_keepExisting(
        current.detectedOperatingSystem,
        observation,
        bannerFallback: bannerFallback,
      )) {
        return current;
      }
      final saved = await repository.updateHost(
        host: current.copyWithDetectedOperatingSystem(observation),
        baseRevisionId: current.revisionId!,
      );
      return _view(saved, connectedHost) ?? saved;
    } on Object {
      return null;
    }
  }

  static Future<HostRecord?> saveCloud({
    required AppController controller,
    required HostRecord connectedHost,
    required HostOperatingSystem? observation,
    bool bannerFallback = false,
    required String vaultId,
    required bool Function() isCurrentConnection,
  }) async {
    if (observation == null ||
        !isCurrentConnection() ||
        controller.activeVault?.id != vaultId) {
      return null;
    }
    try {
      final accountId = controller.session?.accountId;
      final deviceId = controller.identity?.deviceId;
      final current = _view(
        controller.hosts.where((h) => h.id == connectedHost.id).firstOrNull,
        connectedHost,
      );
      if (accountId == null ||
          deviceId == null ||
          current == null ||
          current.revisionId == null ||
          !_sameEndpoint(current, connectedHost) ||
          !isCurrentConnection()) {
        return null;
      }
      if (_keepExisting(
        current.detectedOperatingSystem,
        observation,
        bannerFallback: bannerFallback,
      )) {
        return current;
      }
      // saveHostAtRevision also checks the cached head inside its serialized
      // mutation before encrypting, preserving concurrent editor changes.
      if (controller.activeVault?.id != vaultId ||
          controller.session?.accountId != accountId ||
          controller.identity?.deviceId != deviceId ||
          !isCurrentConnection()) {
        return null;
      }
      await controller.saveHostAtRevision(
        current.copyWithDetectedOperatingSystem(observation),
        expectedRevisionId: current.revisionId!,
        isCurrentContext: () =>
            isCurrentConnection() &&
            controller.activeVault?.id == vaultId &&
            controller.session?.accountId == accountId &&
            controller.identity?.deviceId == deviceId,
      );
      if (controller.activeVault?.id != vaultId ||
          controller.session?.accountId != accountId ||
          controller.identity?.deviceId != deviceId) {
        return null;
      }
      final saved = _view(
        controller.hosts.where((h) => h.id == connectedHost.id).firstOrNull,
        connectedHost,
      );
      // The write happened whether or not this connection is still there:
      // open tabs that held the record from before it keep matching the
      // saved Host.
      if (saved != null) controller.followHostObservationSave(current, saved);
      return isCurrentConnection() ? saved : null;
    } on Object {
      return null;
    }
  }
}
