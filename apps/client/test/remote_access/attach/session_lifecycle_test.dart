import 'dart:async';

import 'package:aterm_client/remote_access/attach/remote_pane_state.dart';
import 'package:aterm_client/remote_access/attach/session_viewer.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_client.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_handler.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/l10n_fixture.dart';
import 'support/attach_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  late TerminalTabSession tab;
  late RemoteSessionViewer viewer;
  late RemoteChannelOpener open;

  setUp(() {
    tab = TerminalTabSession(id: 'viewer', host: null);
    viewer = RemoteSessionViewer(
      createTab: (_, _) => tab,
      tabById: (id) => tab.closed ? null : tab,
      isOpen: (tab) => !tab.closed,
      closeTab: (_) async {
        tab.closed = true;
        viewer.stop(tab);
      },
      changed: () {},
      applySize: (_, _, _) {},
      deviceName: (id) => id,
      primaryInstance: (_) => null,
      openChannel: (target, params, {pinPrompt, cancel}) =>
          open(target, params, pinPrompt: pinPrompt, cancel: cancel),
      askPin: (_, _) async => null,
    );
  });

  tearDown(() async {
    viewer.stop(tab);
    tab.resetOutputCoalescer();
    await tab.outputSubscription?.cancel();
    await tab.console?.close();
    tab.connectProgress.retire();
    await tab.terminal.closeMirror();
  });

  for (final protocol in [
    RemoteSessionProtocol.ssh,
    RemoteSessionProtocol.vnc,
  ]) {
    test(
      'closing during ${protocol.name} OPEN detaches a late ACCEPT',
      () async {
        final reply = Completer<RemoteChannel>();
        late Future<void> cancelled;
        open = (target, params, {pinPrompt, cancel}) {
          expect(target.instanceId, 'session-instance');
          expect(params['mode'], 'view');
          cancelled = cancel!;
          return reply.future;
        };
        final opening = viewer.openRemoteSession(
          const RemoteTargetRef('target', instanceId: 'default'),
          RemoteSessionInfo(
            sessionId: 'session',
            instanceId: 'session-instance',
            protocol: protocol,
            kind: RemoteSessionKind.host,
            state: RemoteSessionState.connected,
            attachable: true,
            via: RemoteSessionVia.local,
            startedAt: DateTime.utc(2026),
          ),
          remoteDesktopAttachOpener: viewer.openRemoteDesktop,
        );
        await viewer.detachRemote(tab.id);
        await cancelled;
        final lateChannel = TestChannel();
        reply.complete(lateChannel);
        expect(await opening, isNull);
        expect(lateChannel.closeReason, RemoteAttachCloseCode.detached);
        expect(tab.console, isNull);
        expect(tab.desktop, isNull);
        expect(RemoteTerminalPanes.instance.viewOnly(tab.id), isNull);
      },
    );
  }

  test('a superseded OPEN cannot remove cancellation for its retry', () async {
    final original = Completer<RemoteChannel>();
    final retry = Completer<RemoteChannel>();
    late Future<void> retryCancelled;
    final first = viewer.opens.open(
      tab,
      current: () => true,
      connect: (_) => original.future,
    );
    final second = viewer.opens.open(
      tab,
      current: () => true,
      connect: (cancel) {
        retryCancelled = cancel;
        return retry.future;
      },
    );
    final stale = TestChannel();
    original.complete(stale);
    expect(await first, isNull);
    expect(stale.closeReason, RemoteAttachCloseCode.detached);
    viewer.stop(tab);
    await retryCancelled;
    retry.completeError(
      const RemoteAccessException(RemoteErrorCode.linkClosed),
    );
    expect(await second, isNull);
  });

  test(
    'an old console exiting cannot clear the new view-only lease or grid',
    () async {
      final old = RemoteAttachedConsole(TestChannel(), raw: false);
      var ended = false;
      viewer.attachConsole(tab, old, onHostEnded: () => ended = true);
      viewer.stop(tab);
      await tab.outputSubscription?.cancel();
      final next = RemoteAttachedConsole(
        TestChannel(info: const {'columns': 120, 'rows': 40}),
        raw: false,
      );
      viewer.attachConsole(tab, next);
      final lease = RemoteTerminalPanes.instance.viewOnly(tab.id);
      expect(lease, isNotNull);
      await old.close();
      await pumpEventQueue();
      expect(ended, isFalse);
      expect(RemoteTerminalPanes.instance.viewOnly(tab.id), same(lease));
      expect(tab.sizeFollow.value?.columns, 120);
      expect(tab.sizeFollow.value?.rows, 40);
      viewer.stop(tab);
      expect(RemoteTerminalPanes.instance.viewOnly(tab.id), isNull);
      expect(tab.sizeFollow.value, isNull);
    },
  );
}
