import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/quick_connect.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/host_search_palette.dart';
import 'package:aterm_client/ui/multi_protocol_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _multi =
    const HostRecord(
      id: 'multi',
      name: 'Workstation',
      address: '10.0.0.5',
      username: 'root',
    ).withEndpoint(
      const HostEndpoint(protocol: HostProtocol.rdp, username: 'Admin'),
    );

const _single = HostRecord(
  id: 'single',
  name: 'Database',
  address: '10.0.0.9',
  protocol: HostProtocol.vnc,
);

void main() {
  Future<HostSearchSelection?> pick(
    WidgetTester tester,
    Future<void> Function() interact,
  ) async {
    HostSearchSelection? selection;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selection = await showHostSearchPalette(
                  context,
                  hosts: () => [_multi, _single],
                  groups: const {},
                  fieldKey: const ValueKey('search'),
                  isCurrent: () => true,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await interact();
    await tester.pumpAndSettle();
    return selection;
  }

  testWidgets('Enter opens the default protocol', (tester) async {
    final selection = await pick(tester, () async {
      await tester.enterText(find.byKey(const ValueKey('search')), 'work');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
    });
    expect(selection?.hostId, 'multi');
    expect(selection?.protocol, isNull);
  });

  testWidgets('each protocol of a multi-protocol host can be opened', (
    tester,
  ) async {
    final selection = await pick(tester, () async {
      expect(
        find.byKey(const ValueKey('host-search-protocols-multi')),
        findsOne,
      );
      expect(
        find.byKey(const ValueKey('host-search-protocols-single')),
        findsOne,
      );
      // A single-protocol host shows no protocol labels.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('host-search-protocols-single')),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('host-protocol-badge-multi-rdp')),
      );
    });
    expect(selection?.hostId, 'multi');
    expect(selection?.protocol, HostProtocol.rdp);
  });

  testWidgets('the protocol filter counts every protocol a host offers', (
    tester,
  ) async {
    final selection = await pick(tester, () async {
      await tester.tap(find.widgetWithText(ChoiceChip, 'RDP'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-search-result-multi')), findsOne);
      expect(find.byKey(const ValueKey('host-search-result-single')), findsNothing);
      // The row shows, and opens, the filtered protocol.
      expect(find.textContaining('RDP · Admin@10.0.0.5:3389'), findsOne);
      await tester.tap(find.byKey(const ValueKey('host-search-result-multi')));
    });
    expect(selection?.protocol, HostProtocol.rdp);
  });

  test('quick connect matches a protocol of a multi-protocol host', () {
    // `rdp Admin@10.0.0.5` names the RDP endpoint of the SSH-default Host.
    final rdp = quickConnectHostViews(
      QuickConnectRequest.parse('rdp Admin@10.0.0.5')!,
      [_multi, _single],
    );
    expect(rdp.single.id, 'multi');
    expect(rdp.single.protocol, HostProtocol.rdp);
    expect(rdp.single.username, 'Admin');
    expect(
      quickConnectHostViews(QuickConnectRequest.parse('vnc 10.0.0.5')!, [
        _multi,
      ]),
      isEmpty,
    );
  });

  test('Files and Group layouts see the SSH view of every SSH host', () {
    final rdpFirst = _multi.withDefaultProtocol(HostProtocol.rdp);
    final views = sshHostViews([rdpFirst, _single]);
    expect(views.single.id, 'multi');
    expect(views.single.protocol, HostProtocol.ssh);
    expect(views.single.username, 'root');
    expect(views.single.toJson(), rdpFirst.toJson());
  });
}
