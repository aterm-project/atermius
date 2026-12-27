import 'package:aterm_client/cloud/host_writeback.dart';
import 'package:aterm_client/desktop/rdp_certificate_persistence.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/domain/host_operating_system.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/host_operating_system_persistence.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'host',
  name: 'Gateway',
  address: 'example.test',
  username: 'alice',
  revisionId: 'original',
);

class _Writeback implements CloudHostWriteback {
  _Writeback(this.saved);

  HostRecord? saved;
  int writes = 0;
  HostRecord? followed;
  void Function()? afterCommit;

  @override
  HostWritebackScope? hostWritebackScope = (vaultId: 'vault', token: 1);

  @override
  HostRecord? savedHostFor(HostRecord held) =>
      saved?.id == held.id ? saved?.tryForProtocol(held.protocol) : null;

  @override
  Future<void> saveHostAtRevision(
    HostRecord host, {
    required String expectedRevisionId,
    bool Function()? isCurrentContext,
  }) async {
    // Allow edits and scope changes while the write waits for the queue.
    await Future<void>.value();
    if (isCurrentContext?.call() != true ||
        saved?.revisionId != expectedRevisionId) {
      throw StateError('Stale write');
    }
    saved = host.copyWith(revisionId: 'saved-${++writes}');
    afterCommit?.call();
  }

  @override
  void followHostObservationSave(HostRecord before, HostRecord saved) {
    followed = saved;
  }
}

void main() {
  final system = HostOperatingSystem(
    family: HostOperatingSystemFamily.linux,
    displayName: 'Debian',
    detectedAt: DateTime.utc(2026),
  );
  const desktop = HostRecord(
    id: 'desktop',
    name: 'Work',
    address: 'desktop.test',
    username: 'alice',
    protocol: HostProtocol.rdp,
    port: 3389,
    revisionId: 'reviewed',
  );
  final pin = 'a' * 64;

  Future<HostRecord?> observe(_Writeback store, {bool Function()? connected}) =>
      HostOperatingSystemPersistence.saveCloud(
        controller: store,
        connectedHost: _host,
        observation: system,
        vaultId: 'vault',
        isCurrentConnection: connected ?? () => true,
      );

  Future<HostRecord> trust(_Writeback store) =>
      RdpCertificatePersistence.saveCloud(
        controller: store,
        reviewed: desktop,
        pin: pin,
        isCurrent: () => true,
      );

  test(
    'a delayed probe cannot recreate a deleted Host or replace an edit',
    () async {
      for (final newer in [
        null,
        _host.copyWith(name: 'Edited', revisionId: 'new'),
      ]) {
        final store = _Writeback(_host);
        final pending = observe(store);
        store.saved = newer;
        expect(await pending, isNull);
        expect(store.saved, same(newer));
        expect(store.writes, 0);
        expect(store.followed, isNull);
      }
    },
  );

  test(
    'queued observations and pins expire on lock and Vault selection',
    () async {
      for (final scope in <HostWritebackScope?>[
        null,
        (vaultId: 'other', token: 2),
        (vaultId: 'vault', token: 3),
      ]) {
        final ssh = _Writeback(_host);
        final pending = observe(ssh);
        ssh.hostWritebackScope = scope;
        expect(await pending, isNull);
        expect(ssh.writes, 0);
        final rdp = _Writeback(desktop);
        final saving = trust(rdp);
        rdp.hostWritebackScope = scope;
        await expectLater(saving, throwsStateError);
        expect(rdp.writes, 0);
      }
    },
  );

  test('only the original workspace follows a committed observation', () async {
    var connected = true;
    final store = _Writeback(_host.copyWith(name: 'Edited', revisionId: 'new'))
      ..afterCommit = () => connected = false;
    expect(await observe(store, connected: () => connected), isNull);
    expect(store.followed?.name, 'Edited');
    expect(store.followed?.detectedOperatingSystem?.sameSystem(system), isTrue);
    final retired = _Writeback(_host);
    retired.afterCommit = () => retired.hostWritebackScope = null;
    expect(await observe(retired), isNull);
    expect(retired.writes, 1);
    expect(retired.followed, isNull);
  });

  test(
    'certificate uses the current revision and rejects competing trust',
    () async {
      final store = _Writeback(
        desktop.copyWith(name: 'Edited', revisionId: 'new'),
      );
      final saved = await trust(store);
      expect(saved.name, 'Edited');
      expect(saved.rdpCertificateSha256, pin);
      store.saved = saved.copyWith(rdpCertificateSha256: 'b' * 64);
      await expectLater(trust(store), throwsStateError);
      expect(store.writes, 1);
    },
  );

  test(
    'resolution updates keep device redirection disabled by a later edit',
    () async {
      final store = _Writeback(desktop.copyWith(revisionId: 'new'));
      final saved = await DesktopDisplayPersistence.saveCloud(
        controller: store,
        updated: desktop.copyWith(
          manifest: const RdpSettings(
            resolution: RdpResolutionMode.fixed,
            width: 2560,
            height: 1440,
            microphone: true,
            cameras: true,
            printers: RdpPrinterMode.all,
          ).applyTo(null),
        ),
        isCurrent: () => true,
      );
      final settings = RdpSettings.of(saved);
      expect(settings.width, 2560);
      expect(settings.microphone, isFalse);
      expect(settings.cameras, isFalse);
      expect(settings.printers, const RdpSettings().printers);
    },
  );
}
