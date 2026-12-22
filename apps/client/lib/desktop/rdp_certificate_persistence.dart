import '../app_controller.dart';
import '../domain/models.dart';
import '../storage/local_host_repository.dart';
import 'desktop_resolution.dart';
import 'rdp_settings.dart';
import '../l10n/l10n.dart';

/// Trust belongs to the encrypted Host, with revision checks to preserve edits.
///
/// A multi-protocol Host keeps the trusted certificate in its RDP endpoint:
/// the current record is compared and changed as its RDP view, and saving
/// that view stores the whole Host with every other protocol unchanged. The
/// returned Host is the RDP view of the saved record.
class RdpCertificatePersistence {
  static HostRecord _updated(
    HostRecord? saved,
    HostRecord reviewed,
    String pin,
  ) {
    final current = saved?.tryForProtocol(HostProtocol.rdp);
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pin) ||
        saved == null ||
        current == null ||
        current.revisionId == null ||
        current.id != reviewed.id ||
        reviewed.protocol != HostProtocol.rdp ||
        current.address != reviewed.address ||
        current.port != reviewed.port ||
        current.jumpHostId != reviewed.jumpHostId ||
        current.username != reviewed.username ||
        (current.rdpCertificateSha256 != reviewed.rdpCertificateSha256 &&
            current.rdpCertificateSha256 != pin)) {
      throw StateError(currentL10n.theHostOrCertificateTrustChanged);
    }
    return current.copyWith(rdpCertificateSha256: pin);
  }

  static Future<HostRecord> saveLocal({
    required LocalHostRepository repository,
    required HostRecord reviewed,
    required String pin,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final current = await repository.getHost(reviewed.id);
    final updated = _updated(current, reviewed, pin);
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final saved = await repository.updateHost(
      host: updated,
      baseRevisionId: current!.revisionId!,
    );
    return saved.tryForProtocol(HostProtocol.rdp) ?? saved;
  }

  static Future<HostRecord> saveCloud({
    required AppController controller,
    required HostRecord reviewed,
    required String pin,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final current = controller.hosts
        .where((h) => h.id == reviewed.id)
        .firstOrNull;
    final updated = _updated(current, reviewed, pin);
    await controller.saveHostAtRevision(
      updated,
      expectedRevisionId: current!.revisionId!,
      isCurrentContext: isCurrent,
    );
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final saved = controller.hosts
        .where((h) => h.id == reviewed.id)
        .firstOrNull
        ?.tryForProtocol(HostProtocol.rdp);
    if (saved?.rdpCertificateSha256 != pin) throw StateError(currentL10n.couldntSaveTheCertificate);
    return saved!;
  }
}

/// Persists an in-session display change on top of the *current* Host
/// revision. Only the display fields a session can change (remote resolution
/// mode/size and local scaling) are taken from the session; every other field
/// — redirection (drives, clipboard, audio/mic, printers, smart cards,
/// cameras, USB), scale and multi-monitor — comes from the latest saved
/// settings, so a session started before a Host edit can never re-enable a
/// redirection the user has since turned off. A deleted/changed Host, or a
/// settings entry written by a newer version, is refused rather than
/// overwritten.
///
/// The current record is compared and changed as its view for the session's
/// protocol, so the settings of a multi-protocol Host's other protocols are
/// kept; the returned Host is that view of the saved record.
class DesktopDisplayPersistence {
  /// [devices] merges what a session shares (microphone, camera, printers,
  /// smart cards) in place of the display choices.
  static HostRecord _merged(
    HostRecord? saved,
    HostRecord updated, {
    required bool devices,
  }) {
    final current = saved?.tryForProtocol(updated.protocol);
    if (current == null ||
        current.revisionId == null ||
        current.id != updated.id ||
        current.protocol != updated.protocol ||
        current.address != updated.address ||
        current.port != updated.port ||
        current.jumpHostId != updated.jumpHostId) {
      throw StateError(currentL10n.theHostChangedTheResolutionSetting);
    }
    final Map<String, Object?>? manifest;
    switch (current.protocol) {
      case HostProtocol.rdp:
        if (RdpSettings.unreadable(current)) {
          throw StateError(currentL10n.theHostsRdpOptionsWereSaved);
        }
        final wanted = RdpSettings.of(updated);
        final settings = RdpSettings.of(current);
        manifest =
            (devices
                    ? settings.copyWith(
                        microphone: wanted.microphone,
                        cameras: wanted.cameras,
                        printers: wanted.printers,
                        smartCards: wanted.smartCards,
                      )
                    : settings.copyWith(
                        resolution: wanted.resolution,
                        width: wanted.width,
                        height: wanted.height,
                        scaling: wanted.scaling,
                      ))
                .applyTo(current.manifest);
      case HostProtocol.vnc:
        final raw = current.manifest?[vncSettingsManifestKey];
        if (raw != null) {
          try {
            VncSettings.fromJson(raw);
          } on FormatException {
            throw StateError(currentL10n.theHostsVncDisplaySettingsWere);
          }
        }
        // Every VNC setting is a display setting.
        manifest = VncSettings.of(updated).applyTo(current.manifest);
      case HostProtocol.ssh || HostProtocol.telnet:
        throw StateError(currentL10n.sshHostsDontHaveRemoteDesktop);
    }
    return current.copyWith(manifest: manifest, clearManifest: manifest == null);
  }

  static Future<HostRecord> saveLocal({
    required LocalHostRepository repository,
    required HostRecord updated,
    required bool Function() isCurrent,
    bool devices = false,
  }) async {
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final current = await repository.getHost(updated.id);
    final merged = _merged(current, updated, devices: devices);
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final saved = await repository.updateHost(
      host: merged,
      baseRevisionId: current!.revisionId!,
    );
    return saved.tryForProtocol(updated.protocol) ?? saved;
  }

  static Future<HostRecord> saveCloud({
    required AppController controller,
    required HostRecord updated,
    required bool Function() isCurrent,
    bool devices = false,
  }) async {
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final current = controller.hosts.where((h) => h.id == updated.id).firstOrNull;
    final merged = _merged(current, updated, devices: devices);
    await controller.saveHostAtRevision(
      merged,
      expectedRevisionId: current!.revisionId!,
      isCurrentContext: isCurrent,
    );
    if (!isCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
    final saved = controller.hosts.firstWhere((h) => h.id == updated.id);
    return saved.tryForProtocol(updated.protocol) ?? saved;
  }
}
