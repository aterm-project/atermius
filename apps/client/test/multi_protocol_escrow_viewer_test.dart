import 'package:aterm_client/credential_visibility/sensitive_clipboard.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/credential_visibility/credential_visibility_admin_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the escrow viewer shows every protocol\'s sign-in, masked',
      (tester) async {
    String? copied;
    final clipboard = SensitiveClipboard(
      write: (text) async => copied = text,
      read: () async => copied,
      readBack: true,
    );
    addTearDown(clipboard.dispose);
    final host =
        const HostRecord(
              id: 'h1',
              name: 'Workstation',
              address: '10.0.0.5',
              username: 'root',
              credentialId: 'key-1',
              authKind: AuthKind.privateKey,
            )
            .withEndpoint(
              const HostEndpoint(
                protocol: HostProtocol.rdp,
                username: 'Administrator',
                login: HostLogin(
                  kind: AuthKind.password,
                  password: 'RDP-SENTINEL',
                ),
              ),
            )
            .withDefaultProtocol(HostProtocol.rdp);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: CredentialEscrowHostTile(
            host: host,
            clipboard: clipboard,
            keychainName: (id) => id == 'key-1' ? 'Deploy key' : null,
          ),
        ),
      ),
    );
    final l10n = currentL10n;
    expect(find.text('10.0.0.5:3389 · RDP'), findsOneWidget);
    expect(find.text('10.0.0.5:22 · SSH'), findsOneWidget);
    expect(find.text('Administrator'), findsOneWidget);
    expect(find.text('root'), findsOneWidget);
    expect(find.text(l10n.cvViewerUsesKeychain('Deploy key')), findsOneWidget);
    expect(find.text('RDP-SENTINEL'), findsNothing, reason: 'masked');
    // RDP is the default, so it comes first.
    expect(
      tester.getTopLeft(find.text('10.0.0.5:3389 · RDP')).dy,
      lessThan(tester.getTopLeft(find.text('10.0.0.5:22 · SSH')).dy),
    );
    await tester.tap(find.byTooltip(l10n.copy));
    await tester.pump();
    expect(copied, 'RDP-SENTINEL');
    await tester.tap(find.byTooltip(l10n.cvViewerReveal));
    await tester.pump();
    expect(find.text('RDP-SENTINEL'), findsOneWidget);
    // The copied secret leaves the clipboard after its delay.
    await tester.pump(clipboard.clearAfter);
    await tester.pumpAndSettle();
    expect(copied, isNot('RDP-SENTINEL'));
  });
}
