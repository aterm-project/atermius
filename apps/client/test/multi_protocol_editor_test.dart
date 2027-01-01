import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/ios_native/ios_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<HostRecord?> edit(
    WidgetTester tester, {
    HostRecord? existing,
    Future<void> Function()? interact,
    bool save = true,
  }) async {
    HostRecord? saved;
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                saved = await showHostEditorPanel(
                  context,
                  existing: existing,
                  groups: const [],
                  hosts: const [],
                );
              },
              child: const Text('Open editor'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();
    await interact?.call();
    if (save) {
      final button = find.byKey(const ValueKey('host_editor_save'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    return saved;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key)).last;
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, String key, String text) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.enterText(finder, text);
    await tester.pump();
  }

  const forward = SshPortForwardProfile(
    id: 'fwd',
    name: 'web',
    type: SshPortForwardType.local,
    bindAddress: '127.0.0.1',
    bindPort: 8080,
    destinationAddress: '127.0.0.1',
    destinationPort: 80,
  );
  const sshHost = HostRecord(
    id: 'h1',
    name: 'Workstation',
    address: '10.0.0.5',
    port: 2222,
    username: 'root',
    authKind: AuthKind.privateKey,
    login: HostLogin(
      kind: AuthKind.privateKey,
      privateKey: 'ssh-key-material',
      passphrase: 'pp',
    ),
    tags: ['lab'],
    color: 4,
    isFavorite: true,
    portForwardProfiles: [forward],
  );

  testWidgets('ADB keeps the original SSH login out of its endpoint', (
    tester,
  ) async {
    final saved = await edit(
      tester,
      existing: sshHost,
      interact: () async {
        await tapKey(tester, 'host_editor_add_protocol');
        await tapKey(tester, 'host_editor_add_protocol_adb');
        expect(find.byKey(const ValueKey('adb_authorization_hint')), findsOne);
        expect(
          find.byKey(const ValueKey('host_editor_username')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('host_editor_password')),
          findsNothing,
        );
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('host_editor_port')))
              .controller!
              .text,
          '5555',
        );
        await enter(tester, 'host_editor_port', '5557');
      },
    );
    final host = HostRecord.fromJson(saved!.toJson());
    expect(host.validate(), isNull);
    expect(host.endpointFor(HostProtocol.ssh), sshHost.activeEndpoint);
    expect(
      host.endpointFor(HostProtocol.adb),
      const HostEndpoint(protocol: HostProtocol.adb, port: 5557),
    );
  });

  testWidgets('adding RDP to an SSH host keeps every SSH field', (
    tester,
  ) async {
    final saved = await edit(
      tester,
      existing: sshHost,
      interact: () async {
        // One protocol: the Protocol field as before, with "+" beside it.
        expect(find.byKey(const ValueKey('host_editor_protocol')), findsOne);
        await tapKey(tester, 'host_editor_add_protocol');
        await tapKey(tester, 'host_editor_add_protocol_rdp');
        expect(
          find.byKey(const ValueKey('host_editor_protocol')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('host_editor_protocol_chip_rdp')),
          findsOne,
        );
        // The RDP chip is shown with its default port.
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('host_editor_port')))
              .controller!
              .text,
          '3389',
        );
        await enter(tester, 'host_editor_username', 'Administrator');
        await enter(tester, 'host_editor_password', 'rdp-secret');
      },
    );
    expect(saved, isNotNull);
    final host = HostRecord.fromJson(saved!.toJson());
    expect(host.id, sshHost.id);
    expect(host.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
    expect(host.defaultProtocol, HostProtocol.ssh);
    expect(host.endpointFor(HostProtocol.ssh), sshHost.activeEndpoint);
    expect(host.portForwardProfiles, [forward]);
    expect(host.tags, ['lab']);
    expect(host.color, 4);
    expect(host.isFavorite, isTrue);
    final rdp = host.endpointFor(HostProtocol.rdp)!;
    expect(rdp.port, 3389);
    expect(rdp.username, 'Administrator');
    expect(
      rdp.login,
      const HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
    );
    expect(rdp.portForwardProfiles, isEmpty);
    expect(host.validate(), isNull);
  });

  final multi = sshHost.withEndpoint(
    const HostEndpoint(
      protocol: HostProtocol.rdp,
      username: 'Administrator',
      login: HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
    ),
  );

  testWidgets('the default can change and a protocol can be removed', (
    tester,
  ) async {
    var saved = await edit(
      tester,
      existing: multi,
      interact: () async {
        expect(find.textContaining('SSH · Default'), findsOne);
        expect(
          find.byKey(const ValueKey('host_editor_make_default')),
          findsNothing,
        );
        await tapKey(tester, 'host_editor_protocol_chip_rdp');
        await tapKey(tester, 'host_editor_make_default');
        expect(find.textContaining('RDP · Default'), findsOne);
      },
    );
    var host = HostRecord.fromJson(saved!.toJson());
    expect(host.defaultProtocol, HostProtocol.rdp);
    expect(host.protocol, HostProtocol.rdp);
    expect(host.endpointFor(HostProtocol.ssh), sshHost.activeEndpoint);
    expect(
      host.endpointFor(HostProtocol.rdp),
      multi.endpointFor(HostProtocol.rdp),
    );

    saved = await edit(
      tester,
      existing: multi,
      interact: () async {
        // Removing the default SSH leaves RDP, now the only protocol.
        await tapKey(tester, 'host_editor_remove_protocol');
        expect(find.byKey(const ValueKey('host_editor_protocol')), findsOne);
      },
    );
    host = HostRecord.fromJson(saved!.toJson());
    expect(host.protocols, [HostProtocol.rdp]);
    expect(host.isMultiProtocol, isFalse);
    expect(saved.toJson().containsKey('endpoints'), isFalse);
    expect(host.username, 'Administrator');
    expect(
      host.login,
      const HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
    );
    expect(host.portForwardProfiles, isEmpty);
  });

  testWidgets('a view opens on its protocol and saves the whole Host', (
    tester,
  ) async {
    final saved = await edit(
      tester,
      existing: multi.forProtocol(HostProtocol.rdp),
      interact: () async {
        final chip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('host_editor_protocol_chip_rdp')),
        );
        expect(chip.selected, isTrue);
        await enter(tester, 'host_editor_port', '3390');
      },
    );
    final host = HostRecord.fromJson(saved!.toJson());
    expect(host.defaultProtocol, HostProtocol.ssh);
    expect(host.endpointFor(HostProtocol.ssh), sshHost.activeEndpoint);
    expect(host.endpointFor(HostProtocol.rdp)!.port, 3390);
  });

  testWidgets('a problem names its protocol and shows its fields', (
    tester,
  ) async {
    final saved = await edit(
      tester,
      existing: const HostRecord(
        id: 'desk',
        name: 'Desk',
        address: 'desk.lan',
        protocol: HostProtocol.rdp,
      ),
      interact: () async {
        await tapKey(tester, 'host_editor_add_protocol');
        await tapKey(tester, 'host_editor_add_protocol_ssh');
        // SSH needs a username; go back to RDP before saving.
        await tapKey(tester, 'host_editor_protocol_chip_rdp');
        await tapKey(tester, 'host_editor_save');
        expect(find.textContaining('SSH: '), findsOne);
        final chip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('host_editor_protocol_chip_ssh')),
        );
        expect(chip.selected, isTrue);
        await enter(tester, 'host_editor_username', 'admin');
      },
    );
    expect(saved!.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
    expect(saved.endpointFor(HostProtocol.ssh)!.username, 'admin');
    expect(saved.endpointFor(HostProtocol.ssh)!.port, 22);
  });

  for (final language in ['en', 'zh', 'ja', 'ru']) {
    for (final ios in [false, true]) {
      testWidgets(
        'protocol actions fit a narrow screen in $language (iOS: $ios)',
        (tester) async {
          tester.view.physicalSize = const Size(320, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(language),
              localizationsDelegates: AppLocalizationSetup.delegates,
              supportedLocales: AppLocalizationSetup.locales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.3)),
                child: child!,
              ),
              home: IosNativeScope(
                enabled: ios,
                child: Scaffold(
                  body: HostEditorPanel(
                    existing: multi
                        .withEndpoint(
                          const HostEndpoint(protocol: HostProtocol.vnc),
                        )
                        .withEndpoint(
                          const HostEndpoint(protocol: HostProtocol.telnet),
                        )
                        .withEndpoint(
                          const HostEndpoint(protocol: HostProtocol.adb),
                        ),
                    groups: const [],
                    hosts: const [],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tapKey(tester, 'host_editor_protocol_chip_rdp');
          final makeDefault = find.byKey(
            const ValueKey('host_editor_make_default'),
          );
          await tester.ensureVisible(makeDefault);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(makeDefault);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
