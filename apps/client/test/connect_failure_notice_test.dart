import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ui_review/support.dart';
import 'ui_review/terminal_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a failure said by a pane on screen is not repeated', (
    tester,
  ) async {
    final f = await TerminalFixture.create();
    await reviewUi(
      tester,
      name: 'failure_notice',
      variant: uiVariants.first,
      home: f.shell,
      audit: false,
      act: () async {
        final first = await f.connect(tester);
        final second = await f.connecting(tester, webHost);
        await settleUi(tester);
        final layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        layout.activate(first);
        layout.split(second, first, SessionSplitEdge.right);
        await settleUi(tester);
        f.app.activateTerminalTab(first);
        layout.activate(first);
        await settleUi(tester);
        while (find.byType(AppNoticeCard).evaluate().isNotEmpty) {
          await tester.tap(find.byType(AppNoticeCard).first);
          await settleUi(tester);
        }
        f.pending.last.completeError(
          const SshStageException(SshFailureStage.authentication),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(f.app.activeTerminalTabId, first);
        final message = currentL10n.sshAuthenticationFailedCheckTheUser;
        expect(find.text(message), findsOneWidget);
        expect(find.byType(AppNoticeCard), findsNothing);
      },
    );
    await f.dispose(tester);
  });
}
