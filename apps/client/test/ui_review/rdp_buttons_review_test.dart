// Screenshots of the sound and device controls of a remote desktop session.
import 'dart:async';

import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:aterm_client/desktop/desktop_devices.dart';
import 'package:aterm_client/desktop/desktop_devices_dialog.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/desktop_view.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_permissions.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/rdp_local_volumes_fake.dart';
import 'support.dart';

class _Remote implements DirectDesktopConnection {
  final stream = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => stream.stream;
  @override
  void send(List<Object> command) {}
  @override
  void paste(String text) {}
  @override
  Future<void> close() async {
    unawaited(stream.close());
  }
}

class _Devices implements DesktopDeviceHandler {
  @override
  Future<bool> setDrive(DesktopDrive drive, bool mapped) async => true;
  @override
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) async => true;
  @override
  Future<void> refresh() async {}
}

Future<DesktopSession> _session(
  WidgetTester tester, {
  DesktopSoundState sound = DesktopSoundState.playing,
  bool muted = false,
  bool live = true,
  int features = -1,
}) async {
  final session = (await tester.runAsync(() async {
    final local = await fakeLocalDrives(
      FakeLocalVolumes(volumes: const [windowsC, windowsE]),
    );
    final session = DesktopSession(
      localDrives: local,
      permissions: RdpConnectPermissions(),
      permissionViewWait: Duration.zero,
      directConnectionForTesting: (_) => _Remote(),
    )..rdpFeaturesForTesting = RdpFeatures(features);
    await session.connectLocal(
      const HostRecord(
        id: 'win',
        name: 'Win',
        address: 'win.example',
        protocol: HostProtocol.rdp,
      ),
    );
    return session;
  }))!;
  session
    ..state = 'connected'
    ..saveDeviceSettings = (host) async => host;
  session.audio
    ..state = sound
    ..setMuted(muted);
  if (live) {
    session.devices.handler = _Devices();
    session.devices.publish(
      drives: const [
        DesktopDrive(path: r'C:\', name: 'C', mapped: true),
        DesktopDrive(
          path: r'D:\Projects\a very long folder name that people use',
          name: 'Projects',
          folder: true,
        ),
      ],
      usb: const [
        DesktopUsbDevice(
          id: '1234:5678',
          manufacturer: 'Feitian',
          name: 'ePass security token with a long name',
          redirected: true,
        ),
        DesktopUsbDevice(
          id: '046d:c077',
          manufacturer: 'Logitech',
          name: 'USB Optical Mouse',
          block: DesktopUsbBlock.input,
        ),
      ],
    );
  }
  return session;
}

Widget _workspace(DesktopSession session, SessionWorkspaceController panes) =>
    Scaffold(
      body: Column(
        children: [
          WorkspaceTabBar(
            tabs: [
              const WorkspaceTab(id: 'hosts', title: 'Home', isHome: true),
              WorkspaceTab(
                id: 'desk',
                title: 'build-windows-runner',
                isConnected: true,
                audio: session.audio,
              ),
              const WorkspaceTab(id: 'ssh', title: 'db-primary'),
            ],
            selectedId: 'desk',
            onSelect: (_) {},
            onClose: (_) {},
          ),
          Expanded(
            child: ColoredBox(
              color: const Color(0xff1d5f8a),
              child: SessionWorkspaceView(
                controller: panes,
                onDuplicate: (_) {},
                onClose: (_) {},
                terminalBuilder: (_, id) =>
                    DesktopView(key: ValueKey(id), session: session),
              ),
            ),
          ),
        ],
      ),
    );

final _button = find.byKey(const ValueKey('desktop_sound_button'));

void main() {
  setUpAll(loadUiFonts);

  Future<void> shot(
    WidgetTester tester,
    String name,
    UiVariant variant, {
    DesktopSoundState sound = DesktopSoundState.playing,
    bool muted = false,
    bool live = true,
    int features = -1,
    required Future<void> Function(DesktopSession session) act,
  }) async {
    final session = await _session(
      tester,
      sound: sound,
      muted: muted,
      live: live,
      features: features,
    );
    final panes = SessionWorkspaceController()..activate('desk');
    addTearDown(panes.dispose);
    final found = await reviewUi(
      tester,
      name: name,
      variant: variant,
      home: () => _workspace(session, panes),
      act: () => act(session),
    );
    await tester.runAsync(session.close);
    session.dispose();
    expect(found.where((line) => line.startsWith('EXCEPTION')), isEmpty);
  }

  Future<void> handle(WidgetTester tester) async {
    final handle = find.byKey(const ValueKey('pane-handle-desk'));
    if (handle.evaluate().isEmpty) return;
    await tester.tap(handle);
    await settleUi(tester);
  }

  Future<void> menu(WidgetTester tester) async {
    await handle(tester);
    await tester.tap(find.byIcon(Icons.desktop_windows_outlined).evaluate().isEmpty
        ? find.byIcon(Icons.more_horiz).last
        : find.byIcon(Icons.desktop_windows_outlined));
    await settleUi(tester);
  }

  Future<void> devices(WidgetTester tester, DesktopSession session) async {
    unawaited(
      showDesktopDevicesDialog(
        tester.element(find.byType(DesktopView)),
        session,
      ),
    );
    await settleUi(tester);
  }

  for (final variant in uiVariants) {
    testWidgets('controls ${variant.name}', (tester) async {
      await shot(
        tester,
        'row_muted',
        variant,
        muted: true,
        act: (_) => handle(tester),
      );
    });
    testWidgets('lost ${variant.name}', (tester) async {
      await shot(
        tester,
        'lost_desktop',
        variant,
        act: (session) async {
          session
            ..state = 'disconnected'
            ..error = currentL10n.theSshNetworkConnectionWasInterrupted;
          session.devices.notifyListeners();
          session.audio.setMuted(true);
          await settleUi(tester);
        },
      );
    });
    testWidgets('menu ${variant.name}', (tester) async {
      await shot(tester, 'menu', variant, act: (_) => menu(tester));
    });
    testWidgets('volume ${variant.name}', (tester) async {
      await shot(
        tester,
        'volume',
        variant,
        act: (_) async {
          await handle(tester);
          if (variant.platform == TargetPlatform.android) {
            await tester.longPress(_button);
          } else {
            await tester.tap(_button, buttons: kSecondaryButton);
          }
          await settleUi(tester);
        },
      );
    });
    testWidgets('devices ${variant.name}', (tester) async {
      await shot(
        tester,
        'devices',
        variant,
        act: (s) => devices(tester, s),
      );
    });
  }

  for (final variant in [uiVariants[0], uiVariants[3], uiVariants[4]]) {
    testWidgets('no sound ${variant.name}', (tester) async {
      await shot(
        tester,
        'menu_no_sound',
        variant,
        sound: DesktopSoundState.noDevice,
        act: (_) => menu(tester),
      );
    });
    testWidgets('devices pending ${variant.name}', (tester) async {
      await shot(
        tester,
        'devices_pending',
        variant,
        live: false,
        features: RdpFeatures.configV1 |
            RdpFeatures.drive |
            RdpFeatures.audioIn |
            RdpFeatures.printer |
            RdpFeatures.camera,
        act: (s) async {
          await devices(tester, s);
          final mic = find.byKey(
            const ValueKey('desktop_device_microphone'),
          );
          await tester.ensureVisible(mic);
          await tester.tap(mic);
          await settleUi(tester);
          await tester.drag(
            find.byType(SingleChildScrollView).last,
            const Offset(0, -600),
          );
          await settleUi(tester);
        },
      );
    });
  }
}
