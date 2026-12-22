// Screenshots and automatic findings of remote desktops and their dialogs; see
// support.dart.
import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/desktop/desktop_resolution.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/desktop_view.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/keyboard_capture_settings.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_permission_prompts.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/desktop/rdp_settings_editor.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

class _Fake implements DirectDesktopConnection {
  final events_ = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => events_.stream;
  @override
  void send(List<Object> command) {}
  @override
  void paste(String text) {}
  @override
  Future<void> close() async {}
}

const _rdp = HostRecord(
  id: 'r',
  name: 'build-windows-runner',
  address: 'win.internal.example',
  port: 3389,
  protocol: HostProtocol.rdp,
  manifest: {
    'rdp_settings_v1': {'version': 1, 'clipboard_files': true},
  },
);
const _vnc = HostRecord(
  id: 'v',
  name: 'Ubuntu VNC',
  address: 'vnc',
  port: 5900,
  protocol: HostProtocol.vnc,
);

/// A connected session showing a synthetic desktop: [light] or dark.
Future<(DesktopSession, _Fake)> _session(
  WidgetTester tester, {
  HostRecord host = _rdp,
  bool light = true,
  bool connect = true,
}) async {
  final fake = _Fake();
  final session = DesktopSession(
    directConnectionForTesting: (_) => fake,
    saveRdpCertificate: (h, pin) async => h,
  )..rdpFeaturesForTesting = const RdpFeatures(0x0ff);
  await tester.runAsync(() async {
    await session.connectLocal(host);
    if (!connect) return;
    const w = 1280, h = 800;
    final px = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final inWindow = x > 160 && x < 1100 && y > 40 && y < 700;
        final v = light ? (inWindow ? 250 : 215) : (inWindow ? 40 : 12);
        px[i] = v;
        px[i + 1] = v;
        px[i + 2] = v;
        px[i + 3] = 255;
      }
    }
    fake.events_.add(DesktopFrame(w, h, px));
    for (var i = 0; i < 100 && session.state != 'connected'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fake.events_.add(
      DesktopResizeStatus(serverResize: host.protocol == HostProtocol.rdp),
    );
    fake.events_.add(DesktopRemoteFiles(['报告.docx'], 3, 1024));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  return (session, fake);
}

const _dialogVariants = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

void _view(
  String name, {
  bool light = true,
  bool connect = true,
  bool dialog = false,
  HostRecord host = _rdp,
  Future<void> Function(WidgetTester, DesktopSession, _Fake)? act,
}) {
  for (final variant in uiVariants) {
    if (dialog && !_dialogVariants.contains(variant.name)) continue;
    testWidgets('$name ${variant.name}', (tester) async {
      final (session, fake) = await _session(
        tester,
        host: host,
        light: light,
        connect: connect,
      );
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Scaffold(body: DesktopView(session: session)),
        act: act == null ? null : () => act(tester, session, fake),
      );
      await tester.runAsync(() async => session.close());
      await tester.pump(const Duration(seconds: 30));
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Future<void> _emit(
  WidgetTester tester,
  void Function() add,
) async => tester.runAsync(() async {
  add();
  await Future<void>.delayed(const Duration(milliseconds: 80));
});

Future<void> _menu(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate((w) => w is PopupMenuButton<String>).first,
  );
  await settleUi(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  _view('rd_light');
  _view('rd_dark', light: false);
  _view('rd_connecting', connect: false, dialog: true);
  _view('rd_menu', dialog: true, act: (tester, _, _) => _menu(tester));
  _view(
    'rd_lost_light',
    act: (tester, _, fake) => _emit(
      tester,
      () => fake.events_.addError(StateError('The server closed the session.')),
    ),
  );
  _view(
    'rd_lost_dark',
    light: false,
    dialog: true,
    act: (tester, _, fake) => _emit(
      tester,
      () => fake.events_.addError(StateError('The server closed the session.')),
    ),
  );
  _view(
    'rd_transfer',
    dialog: true,
    act: (tester, _, fake) => _emit(
      tester,
      () => fake.events_.add(
        DesktopFileTransfer(done: 1, total: 3, bytes: 100),
      ),
    ),
  );
  _view(
    'rd_certificate',
    connect: false,
    dialog: true,
    act: (tester, _, fake) async {
      await _emit(
        tester,
        () => fake.events_.addError(RdpCertificateException('a' * 64)),
      );
    },
  );
  _view(
    'rd_certificate_changed',
    connect: false,
    dialog: true,
    host: _rdp.copyWith(rdpCertificateSha256: 'b' * 64),
    act: (tester, _, fake) async {
      await _emit(
        tester,
        () => fake.events_.addError(RdpCertificateException('a' * 64)),
      );
    },
  );
  for (final (name, host) in [('rdp', _rdp), ('vnc', _vnc)]) {
    _view(
      'rd_resolution_$name',
      dialog: true,
      host: host,
      act: (tester, _, _) async {
        await _menu(tester);
        await tester.tap(find.byKey(const ValueKey('desktop_display_menu')));
      },
    );
  }
  _view(
    'rd_keyboard',
    act: (tester, _, _) async {
      final toggle = find.byKey(const ValueKey('desktop_keyboard_toggle'));
      if (toggle.evaluate().isEmpty) return;
      await tester.tap(toggle);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(tester.view.resetViewInsets);
      await settleUi(tester);
    },
  );

  Widget page(Widget child) => Scaffold(
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(width: 520, child: child),
        ),
      ),
    ),
  );

  for (final variant in uiVariants) {
    if (!_dialogVariants.contains(variant.name)) continue;
    testWidgets('rdp_editor ${variant.name}', (tester) async {
      await reviewUi(
        tester,
        name: 'rdp_editor',
        variant: UiVariant(
          variant.name,
          Size(variant.size.width, 2000),
          variant.platform,
          brightness: variant.brightness,
          language: variant.language,
          textScale: variant.textScale,
        ),
        home: () => page(
          Column(
            children: [
              RdpSettingsEditor(
                initial: const RdpSettings(
                  resolution: RdpResolutionMode.fixed,
                  width: 100,
                  height: 80,
                  drives: [
                    RdpDriveRedirect(
                      name: 'Work',
                      path: r'C:\Users\operations\Documents\Customer projects\2026',
                    ),
                  ],
                  clipboardFiles: true,
                ),
                features: const RdpFeatures(0x0ff),
                pickFolder: () async => null,
                onChanged: (_) {},
              ),
              VncSettingsEditor(
                initial: const VncSettings(
                  resolution: VncResolutionMode.fixed,
                  width: 1600,
                  height: 900,
                ),
                onChanged: (_) {},
              ),
            ],
          ),
        ),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('host_rdp_options')));
          await settleUi(tester);
          await tester.ensureVisible(
            find.byKey(const ValueKey('host_vnc_options')),
          );
          await tester.tap(find.byKey(const ValueKey('host_vnc_options')));
        },
      );
    });
    testWidgets('keyboard_settings ${variant.name}', (tester) async {
      await reviewUi(
        tester,
        name: 'keyboard_settings',
        variant: variant,
        home: () => page(const KeyboardCaptureSettings()),
      );
    });
    testWidgets('rdp_storage ${variant.name}', (tester) async {
      late BuildContext context;
      await reviewUi(
        tester,
        name: 'rdp_storage',
        variant: variant,
        home: () => Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
        act: () async {
          unawaited(
            showAppDialog<void>(
              context: context,
              builder: (_) => const RdpStorageExplanationDialog(
                hostName: 'build-windows-runner',
                offerDontMap: true,
              ),
            ),
          );
        },
      );
    });
  }
}
