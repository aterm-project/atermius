import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/ssh/tmux_service.dart';
import 'package:aterm_client/workspace/workspace_catalog.dart';
import 'package:aterm_client/workspace/workspace_panes.dart';
import 'package:aterm_client/workspace/workspace_ssh_binding.dart';
import 'package:aterm_client/workspace/workspace_tmux.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

void main() {
  useAppLocaleFixture('en');
  const hostId = '11111111-1111-4111-8111-111111111111';
  late WorkspaceCatalog catalog;
  late WorkspaceTmux tmux;
  late WorkspaceRecord original;
  late int saves;
  late bool reject;

  setUp(() {
    saves = 0;
    reject = false;
    original = WorkspaceRecord.fromHostIds(
      name: 'tabs',
      hostIds: [hostId, hostId],
    );
    for (final pane in original.panes) {
      original = original.withSessionDescriptor(
        WorkspaceSessionDescriptor.createForPane(
          paneId: pane.paneId,
          hostId: hostId,
        ),
      );
    }
    catalog = WorkspaceCatalog(vaultId: () => 'offline', host: (_) => null)
      ..records.add(original);
    Never unexpected() =>
        fail('Clearing a reference must not require a terminal');
    tmux = WorkspaceTmux(
      panes: WorkspacePanes(
        catalog: catalog,
        tabById: (_) => unexpected(),
        activate: (_) => unexpected(),
        selectTerminal: unexpected,
        openTerminal: (_, _, _) => unexpected(),
      ),
      binding: WorkspaceSshBinding(
        sshHost: (_) => unexpected(),
        jumpHostIds: (_, _) => unexpected(),
        credentialFor: (_) => unexpected(),
        fingerprint: (_) => unexpected(),
      ),
      service: SshTmuxService(),
      save: (record, {onLocalCommit}) async {
        saves++;
        if (reject) throw StateError('internal storage error');
        catalog.records[0] = record;
      },
      connectionEnded: (_, _, {error}) => unexpected(),
      notice: (_) => unexpected(),
      setError: (_) => unexpected(),
      changed: unexpected,
    );
  });

  test(
    'offline clear is idempotent and preserves the other pane on the same host',
    () async {
      final first = original.panes.first.paneId;
      final last = original.panes.last.paneId;
      final keep = catalog.descriptor(original.id, last)!;
      await tmux.clearReference(original.id, first);
      await tmux.clearReference(original.id, first);
      expect(saves, 1);
      expect(catalog.descriptor(original.id, first), isNull);
      expect(
        catalog.descriptor(original.id, last)?.tmuxSessionName,
        keep.tmuxSessionName,
      );
    },
  );

  test(
    'failed reference save keeps the layout and hides storage error details',
    () async {
      reject = true;
      await expectLater(
        tmux.clearReference(original.id, original.activePaneId),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            isNot(contains('internal storage error')),
          ),
        ),
      );
      expect(saves, 1);
      expect(catalog.records.single, same(original));
    },
  );
}
