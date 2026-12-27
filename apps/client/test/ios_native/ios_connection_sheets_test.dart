import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/ios_native/ios_sheet.dart';
import 'package:aterm_client/ui/ssh_forwarding_page.dart';
import 'package:aterm_client/ui/ssh_port_forwarding_dialog.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:flutter/cupertino.dart'
    show CupertinoAlertDialog, CupertinoSheetRoute, CupertinoTextField;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _rule = SshPortForwardProfile(
  id: 'db',
  name: 'Database',
  type: SshPortForwardType.local,
  bindAddress: '127.0.0.1',
  bindPort: 15432,
  destinationAddress: 'db.example.test',
  destinationPort: 5432,
);

const _host = HostRecord(
  id: 'edge',
  name: 'Edge',
  address: 'edge.example.test',
  username: 'ops',
  tags: ['VPN', 'Work'],
  portForwardProfiles: [_rule],
);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _open(
  WidgetTester tester,
  WidgetBuilder builder, {
  TargetPlatform platform = TargetPlatform.iOS,
  Size size = const Size(390, 844),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(platform: platform),
      home: Scaffold(body: Builder(builder: builder)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void _expectSheet(WidgetTester tester) {
  final sheet = find.byType(IosSheetScaffold);
  expect(sheet, findsOneWidget);
  expect(ModalRoute.of(tester.element(sheet)), isA<CupertinoSheetRoute>());
  expect(find.byType(IosSheetGrabber), findsOneWidget);
  expect(
    find.descendant(of: sheet, matching: find.byType(AlertDialog)),
    findsNothing,
  );
}

void main() {
  testWidgets(
    'forwarding page creates a SOCKS rule and checks listener conflicts',
    (tester) async {
      SshPortForwardProfile? saved;
      final source = CallbackSshForwardingSource(
        scopeKey: () => 'scope',
        hosts: () => [_host],
        sessions: () => [],
        saveRule: (id, expected, replacement, scope) async {
          expect(id, _host.id);
          expect(scope, 'scope');
          expect(expected, isNull);
          saved = replacement;
        },
        connect: (_) async => null,
        storageDescription: '',
      );
      await _open(tester, (_) => SshForwardingPage(source: source));
      await _tap(tester, _key('r7fwd-add-edge'));
      _expectSheet(tester);
      expect(find.text('Add forwarding profile'), findsOneWidget);
      expect(find.byType(CupertinoTextField), findsAtLeastNWidgets(5));
      await tester.enterText(_key('ssh-forward-profile-name'), 'Proxy');
      await _tap(tester, _key('ssh-forward-type'));
      await _tap(tester, find.text('Dynamic SOCKS (-D)'));
      expect(_key('ssh-forward-destination-address'), findsNothing);
      expect(
        find.textContaining('without SOCKS authentication'),
        findsOneWidget,
      );
      await tester.enterText(_key('ssh-forward-bind-port'), '15432');
      await _tap(tester, _key('ssh-forward-profile-save'));
      expect(_key('ssh-forward-profile-error'), findsOneWidget);
      expect(saved, isNull);
      await tester.enterText(_key('ssh-forward-bind-port'), '1080');
      await _tap(tester, _key('ssh-forward-profile-save'));
      expect(saved?.name, 'Proxy');
      expect(saved?.type, SshPortForwardType.dynamic);
      expect(saved?.bindPort, 1080);
      expect(saved?.destinationPort, isNull);
      expect(saved?.exposeToNetwork, isFalse);
      expect(find.byType(IosSheetScaffold), findsNothing);
    },
  );

  testWidgets(
    'editing from a session requires confirmation before exposing a listener',
    (tester) async {
      final saves = <SshPortForwardProfile>[];
      await _open(
        tester,
        (context) => TextButton(
          onPressed: () => showSshPortForwardingDialog(
            context,
            hostName: _host.name,
            profiles: () => [_rule],
            saveProfiles: (rules) async => saves.add(rules.single),
            manager: () => null,
            storageDescription: '',
          ),
          child: const Text('Rules'),
        ),
      );
      await _tap(tester, find.text('Rules'));
      await _tap(tester, _key('ssh-forward-edit-db'));
      _expectSheet(tester);
      expect(find.text('Edit forwarding profile'), findsOneWidget);
      await tester.enterText(_key('ssh-forward-bind-address'), '0.0.0.0');
      await _tap(tester, _key('ssh-forward-advanced'));
      await _tap(tester, _key('ssh-forward-expose'));
      await _tap(tester, _key('ssh-forward-profile-save'));
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      await _tap(tester, _key('ssh-forward-exposure-cancel'));
      expect(saves, isEmpty);
      await _tap(tester, _key('ssh-forward-profile-save'));
      await _tap(tester, _key('ssh-forward-exposure-accept'));
      expect(
        saves.single,
        _rule.copyWith(bindAddress: '0.0.0.0', exposeToNetwork: true),
      );
      expect(find.byType(IosSheetScaffold), findsNothing);
    },
  );

  testWidgets(
    'a duplicated rule keeps its template and confirms unsaved changes',
    (tester) async {
      final results = <SshPortForwardProfile?>[];
      await _open(
        tester,
        (context) => TextButton(
          onPressed: () async {
            final copy = await showSshPortForwardProfileEditor(
              context,
              current: [_rule],
              template: _rule.copyWith(name: 'Copy'),
            );
            results.add(copy);
          },
          child: const Text('Duplicate'),
        ),
        size: const Size(844, 390),
      );
      await _tap(tester, find.text('Duplicate'));
      _expectSheet(tester);
      expect(find.text('Copy'), findsOneWidget);
      await _tap(tester, _key('ssh-forward-type'));
      await _tap(tester, find.text('Remote (-R)'));
      expect(find.textContaining('GatewayPorts'), findsOneWidget);
      await _tap(tester, find.text('Cancel'));
      expect(results, isEmpty);
      await _tap(tester, find.text('Discard Changes'));
      expect(results, [null]);

      await _tap(tester, find.text('Duplicate'));
      await tester.enterText(_key('ssh-forward-bind-port'), '15433');
      await _tap(tester, _key('ssh-forward-profile-save'));
      final copy = results.last!;
      expect(copy.id, isNot(_rule.id));
      expect(copy.name, 'Copy');
      expect(copy.bindPort, 15433);
      expect(copy.destinationAddress, _rule.destinationAddress);
      expect(copy.destinationPort, _rule.destinationPort);
    },
  );

  testWidgets(
    'connection properties keep selectable metadata and the edit action on a narrow phone',
    (tester) async {
      var edited = false;
      await _open(
        tester,
        (context) => TextButton(
          onPressed: () => showHostProperties(
            context,
            _host,
            state: 'Connected',
            extraRows: const {'Local address': '127.0.0.1:61000'},
            onEdit: () => edited = true,
          ),
          child: const Text('Details'),
        ),
        size: const Size(320, 568),
      );
      await _tap(tester, find.text('Details'));
      _expectSheet(tester);
      expect(find.text('Connection properties'), findsOneWidget);
      final values = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((text) => text.data);
      expect(
        values,
        containsAll([
          'ops',
          'edge.example.test',
          'Connected',
          'VPN, Work',
          '127.0.0.1:61000',
        ]),
      );
      await _tap(tester, _key('host_properties_edit'));
      expect(edited, isTrue);
      expect(find.byType(IosSheetScaffold), findsNothing);
    },
  );

  for (final (platform, size) in [
    (TargetPlatform.android, const Size(390, 844)),
    (TargetPlatform.iOS, const Size(1024, 768)),
  ]) {
    testWidgets('$platform $size uses the platform presentation', (
      tester,
    ) async {
      await _open(
        tester,
        (context) => Column(
          children: [
            TextButton(
              onPressed: () => showHostProperties(context, _host),
              child: const Text('Details'),
            ),
            TextButton(
              onPressed: () =>
                  showSshPortForwardProfileEditor(context, current: [_rule]),
              child: const Text('New'),
            ),
          ],
        ),
        platform: platform,
        size: size,
      );
      void expectPresentation() {
        if (platform == TargetPlatform.iOS) {
          _expectSheet(tester);
        } else {
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.byType(IosSheetScaffold), findsNothing);
        }
      }

      await _tap(tester, find.text('Details'));
      expectPresentation();
      expect(_key('host_properties_edit'), findsNothing);
      await _tap(tester, find.text('Close'));
      await _tap(tester, find.text('New'));
      expectPresentation();
    });
  }
}
