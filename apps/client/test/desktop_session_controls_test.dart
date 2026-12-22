// Mute, volume and devices in the controls of a running remote desktop.
import 'dart:async';

import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:aterm_client/desktop/desktop_devices.dart';
import 'package:aterm_client/desktop/desktop_devices_dialog.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/desktop_view.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_permissions.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/rdp_local_volumes_fake.dart';
import 'support/fake_local_clipboard.dart';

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
  _Devices(this.devices);
  final DesktopDevices devices;
  final calls = <(String, bool)>[];

  @override
  Future<bool> setDrive(DesktopDrive drive, bool mapped) async {
    calls.add((drive.path, mapped));
    devices.publish(
      drives: [
        for (final d in devices.drives)
          d.path == drive.path ? d.copyWith(mapped: mapped) : d,
      ],
    );
    return true;
  }

  @override
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) async {
    calls.add((device.id, redirected));
    return true;
  }

  @override
  Future<void> refresh() async {}
}

const _all = RdpFeatures(
  RdpFeatures.configV1 |
      RdpFeatures.drive |
      RdpFeatures.printer |
      RdpFeatures.smartcard |
      RdpFeatures.audioOut |
      RdpFeatures.audioIn |
      RdpFeatures.camera |
      RdpFeatures.usb,
);

const _host = HostRecord(
  id: 'win',
  name: 'Win',
  address: 'win.example',
  protocol: HostProtocol.rdp,
);

Future<(DesktopSession, List<_Remote>)> _connect(
  WidgetTester? tester, {
  DesktopSoundState? sound = DesktopSoundState.playing,
  RdpFeatures features = _all,
  HostProtocol protocol = HostProtocol.rdp,
}) async {
  final remotes = <_Remote>[];
  Future<DesktopSession> open() async {
    final local = await fakeLocalDrives(
      FakeLocalVolumes(volumes: const [windowsC]),
    );
    final session = DesktopSession(
      localDrives: local,
      localClipboard: FakeLocalClipboard(),
      permissions: RdpConnectPermissions(),
      permissionViewWait: Duration.zero,
      directConnectionForTesting: (_) {
        final remote = _Remote();
        remotes.add(remote);
        return remote;
      },
    )..rdpFeaturesForTesting = features;
    await session.connectLocal(_host.copyWith(protocol: protocol));
    return session;
  }

  final session = tester == null
      ? await open()
      : (await tester.runAsync(open))!;
  session.state = 'connected';
  if (sound != null) session.audio.state = sound;
  return (session, remotes);
}

Widget _app(Widget home, {Locale? locale, double scale = 1}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizationSetup.delegates,
  supportedLocales: AppLocalizationSetup.locales,
  theme: buildAppTheme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: Scaffold(body: home),
);

final _button = find.byKey(const ValueKey('desktop_sound_button'));
final _volume = find.byKey(const ValueKey('desktop_sound_volume'));
final _menu = find.byTooltip('Remote desktop menu');

Future<void> _close(WidgetTester tester, DesktopSession session) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(session.close);
  session.dispose();
}

void _on(TargetPlatform platform) =>
    debugDefaultTargetPlatformOverride = platform;

/// Runs [body] on [platform]; the override must be gone before the test ends.
void _test(
  String name,
  TargetPlatform platform,
  Future<void> Function(WidgetTester tester) body,
) => testWidgets(name, (tester) async {
  _on(platform);
  try {
    await body(tester);
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
});

Future<void> _menuShortcut(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.home);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.home);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  _test('the pane handle row mutes with one click', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, _) = await _connect(tester, sound: null);
    final workspace = SessionWorkspaceController()..activate('desk');
    addTearDown(workspace.dispose);
    await tester.pumpWidget(
      _app(
        SessionWorkspaceView(
          controller: workspace,
          onDuplicate: (_) {},
          terminalBuilder: (_, id) =>
              DesktopView(key: ValueKey(id), session: session),
        ),
      ),
    );
    await tester.pump();
    final handle = find.byKey(const ValueKey('pane-handle-desk'));
    await tester.tap(handle);
    await tester.pumpAndSettle();
    // Nothing is known about sound yet: no button and no empty slot for it.
    expect(_button, findsNothing);
    expect(
      find.byKey(const ValueKey('pane-content-action-desk-1')),
      findsNothing,
    );

    session.audio.state = DesktopSoundState.playing;
    await tester.pumpAndSettle();
    expect(_button, findsOneWidget);
    expect(find.byTooltip('Mute sound'), findsOneWidget);
    expect(find.bySemanticsLabel('Sound on'), findsOneWidget);
    await tester.tap(_button);
    await tester.pumpAndSettle();
    expect(session.audio.muted, isTrue);
    expect(find.byTooltip('Unmute sound'), findsOneWidget);
    expect(find.bySemanticsLabel('Sound muted'), findsOneWidget);
    expect(find.byIcon(Icons.volume_off_outlined), findsOneWidget);

    // Changed from elsewhere (another window, the tab).
    session.audio.setMuted(false);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);

    // A right click opens the volume.
    await tester.tap(_button, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(_volume, findsOneWidget);
    await tester.drag(find.byType(Slider), const Offset(-60, 0));
    await tester.pumpAndSettle();
    expect(session.audio.volume, lessThan(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    session.audio.state = DesktopSoundState.unknown;
    await tester.pumpAndSettle();
    expect(_button, findsNothing);
    await _close(tester, session);
  });

  for (final (state, reason) in const [
    (DesktopSoundState.disabledByHost, 'Sound is off for this host'),
    (DesktopSoundState.noDevice, 'No sound output on this device'),
    (DesktopSoundState.unsupported, 'This connection has no sound'),
  ]) {
    _test('${state.name}: disabled with the reason', TargetPlatform.windows, (
      tester,
    ) async {
      final (session, _) = await _connect(tester, sound: state);
      await tester.pumpWidget(_app(DesktopView(session: session)));
      await tester.pumpAndSettle();
      expect(find.byTooltip(reason), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.descendant(of: find.byType(Stack), matching: _button),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(session.audio.muted, isFalse);
      expect(find.text(reason), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(_menu);
      await tester.pumpAndSettle();
      expect(find.text(reason), findsOneWidget);
      expect(_volume, findsNothing);
      await _close(tester, session);
    });
  }

  _test('keyboard only: Ctrl+Alt+Home reaches mute', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, _) = await _connect(tester);
    await tester.pumpWidget(_app(DesktopView(session: session)));
    await tester.pumpAndSettle();
    await _menuShortcut(tester);
    expect(find.text('Mute sound'), findsOneWidget);
    expect(_volume, findsOneWidget);
    // Tab walks the menu; the focused row is the one that shows the text.
    bool onMute() {
      final focused = FocusManager.instance.primaryFocus?.context;
      var found = false;
      void visit(Element e) {
        final widget = e.widget;
        if (widget is Text && widget.data == 'Mute sound') found = true;
        e.visitChildElements(visit);
      }

      (focused as Element?)?.visitChildElements(visit);
      return found && focused?.widget is! FocusScope;
    }

    final seen = <String>[];
    for (var i = 0; i < 8 && !onMute(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      seen.add('${FocusManager.instance.primaryFocus}');
    }
    expect(onMute(), isTrue, reason: seen.join('\n'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.audio.muted, isTrue);
    await _close(tester, session);
  });

  _test('VNC has no sound button and no devices', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, _) = await _connect(tester, protocol: HostProtocol.vnc);
    await tester.pumpWidget(_app(DesktopView(session: session)));
    await tester.pumpAndSettle();
    expect(_button, findsNothing);
    await tester.tap(_menu);
    await tester.pumpAndSettle();
    expect(find.text('Mute sound'), findsNothing);
    expect(find.text('Devices'), findsNothing);
    await _close(tester, session);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    _test('${platform.name}: the dock mutes and sets the volume', platform, (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (session, _) = await _connect(tester);
      await tester.pumpWidget(
        _app(
          DesktopView(session: session),
          locale: const Locale('ru'),
          scale: 1.3,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('desktop_edge_dock')),
          matching: _button,
        ),
        findsOneWidget,
      );
      expect(tester.getSize(_button), const Size(48, 48));
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(session.audio.muted, isTrue);
      await tester.longPress(_button);
      await tester.pumpAndSettle();
      expect(_volume, findsOneWidget);
      // Moving the volume up from silence unmutes.
      await tester.tapAt(tester.getCenter(find.byType(Slider)));
      await tester.pumpAndSettle();
      expect(session.audio.muted, isFalse);
      expect(tester.takeException(), isNull);
      await _close(tester, session);
    });
  }

  _test('devices change at once or after a reconnect', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, remotes) = await _connect(tester);
    final saved = <RdpSettings>[];
    session.saveDeviceSettings = (host) async {
      saved.add(RdpSettings.of(host));
      return host;
    };
    final handler = _Devices(session.devices);
    session.devices.handler = handler;
    session.devices.publish(
      drives: const [DesktopDrive(path: r'C:\', name: 'C', mapped: true)],
      usb: const [
        DesktopUsbDevice(id: '1234:5678', name: 'Token'),
        DesktopUsbDevice(
          id: '046d:c077',
          name: 'Mouse',
          block: DesktopUsbBlock.input,
        ),
      ],
    );
    await tester.pumpWidget(_app(DesktopView(session: session)));
    await tester.pumpAndSettle();
    await tester.tap(_menu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop_devices_menu')));
    await tester.pumpAndSettle();

    SwitchListTile tile(String id) => tester.widget<SwitchListTile>(
      find.byKey(ValueKey('desktop_device_$id')),
    );
    expect(tile(r'drive_C:\').value, isTrue);
    await tester.tap(find.text('C').first);
    await tester.pumpAndSettle();
    expect(handler.calls, [(r'C:\', false)]);
    expect(tile(r'drive_C:\').value, isFalse);
    expect(tile('usb_046d:c077').onChanged, isNull);
    expect(find.text('Keyboard or mouse in use'), findsOneWidget);
    await tester.tap(find.text('Token'));
    await tester.pumpAndSettle();
    expect(handler.calls.last, ('1234:5678', true));
    // Nothing needs a reconnect so far.
    expect(find.text('Applies after reconnecting'), findsNothing);

    await tester.ensureVisible(
      find.byKey(const ValueKey('desktop_device_microphone')),
    );
    await tester.tap(find.byKey(const ValueKey('desktop_device_microphone')));
    await tester.pumpAndSettle();
    expect(saved.single.microphone, isTrue);
    expect(tile('microphone').value, isTrue);
    expect(find.text('Applies after reconnecting'), findsOneWidget);
    session.audio.setMuted(true);
    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey('desktop_devices_reconnect')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    // The view spins until the new connection is up.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(remotes, hasLength(2));
    expect(session.audio.muted, isTrue, reason: 'mute stays');
    expect(find.byKey(const ValueKey('desktop_devices_dialog')), findsNothing);
    await _close(tester, session);
  });

  _test('devices that cannot change say why', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, _) = await _connect(
      tester,
      features: const RdpFeatures(RdpFeatures.configV1 | RdpFeatures.audioIn),
    );
    await tester.pumpWidget(_app(DesktopView(session: session)));
    await tester.pumpAndSettle();
    await tester.tap(_menu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop_devices_menu')));
    await tester.pumpAndSettle();
    // No way to save to the Host, and an engine without most devices.
    expect(find.text('Can\'t be changed in this session'), findsOneWidget);
    expect(
      find.text('Not available in this RDP engine build'),
      findsNWidgets(5),
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('desktop_device_microphone')),
          )
          .onChanged,
      isNull,
    );
    await _close(tester, session);
  });

  _test('a failed save keeps the setting and says so', TargetPlatform.windows, (
    tester,
  ) async {
    final (session, _) = await _connect(tester);
    session.saveDeviceSettings = (_) async => throw StateError('read only');
    await tester.pumpWidget(_app(DesktopView(session: session)));
    await tester.pumpAndSettle();
    unawaited(
      showDesktopDevicesDialog(tester.element(find.byType(DesktopView)), session),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop_device_cameras')));
    await tester.pumpAndSettle();
    expect(session.rdpSettings.cameras, isFalse);
    expect(find.text('Couldn\'t save to the host'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await _close(tester, session);
  });

  for (final size in const [Size(320, 640), Size(900, 620)]) {
    _test(
      'devices fit ${size.width.toInt()} wide in large Russian text',
      TargetPlatform.android,
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final (session, _) = await _connect(tester);
        await tester.pumpWidget(
          _app(
            DesktopView(session: session),
            locale: const Locale('ru'),
            scale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        unawaited(
          showDesktopDevicesDialog(
            tester.element(find.byType(DesktopView)),
            session,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await _close(tester, session);
      },
    );
  }

  _test('a muted tab shows it and unmutes', TargetPlatform.windows, (
    tester,
  ) async {
    final audio = DesktopAudio()..state = DesktopSoundState.playing;
    addTearDown(audio.dispose);
    await tester.pumpWidget(
      _app(
        WorkspaceTabBar(
          tabs: [
            const WorkspaceTab(id: 'hosts', title: 'Home', isHome: true),
            WorkspaceTab(
              id: 'desk',
              title: 'Win',
              isConnected: true,
              audio: audio,
            ),
          ],
          selectedId: 'desk',
          onSelect: (_) {},
          onClose: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mark = find.byKey(const ValueKey('workspace-tab-muted-desk'));
    expect(mark, findsNothing);
    audio.setMuted(true);
    await tester.pumpAndSettle();
    expect(mark, findsOneWidget);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(audio.muted, isFalse);
    expect(mark, findsNothing);

    await tester.tap(find.text('Win'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tab_sound')));
    await tester.pumpAndSettle();
    expect(audio.muted, isTrue);
    expect(
      find.byKey(const ValueKey('workspace-tab-connected-desk')),
      findsOneWidget,
    );
  });
}
