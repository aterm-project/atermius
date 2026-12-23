import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/terminal_context_menu.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

import 'ui_review/support.dart';
import 'ui_review/terminal_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a quick right click offers copy, paste and select all', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        if (call.method == 'Clipboard.getData') return {'text': clipboard};
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final fixture = await TerminalFixture.create();
    await reviewUi(
      tester,
      name: 'context_menu',
      variant: uiVariants.first,
      home: fixture.shell,
      audit: false,
      act: () async {
        await fixture.connect(tester);
        await settleUi(tester);
        final ssh = fixture.connections.last;
        final view = find.byType(TerminalView).first;
        Finder entry(String name) => find.byWidgetPredicate(
          (w) =>
              w is PopupMenuItem<String> &&
              (w.value ?? '').startsWith('terminal-$name-'),
        );
        Future<void> open() async {
          await tester.tapAt(
            tester.getTopLeft(view) + const Offset(60, 40),
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
          await settleUi(tester);
        }

        Future<void> choose(String name) async {
          await tester.tap(entry(name));
          await settleUi(tester);
        }

        bool enabled(String name) =>
            tester.widget<PopupMenuItem<String>>(entry(name)).enabled;

        await open();
        expect(enabled('copy'), isFalse);
        await choose('select-all');
        await open();
        expect(enabled('copy'), isTrue);
        await choose('copy');
        expect(clipboard, contains('postgresql.conf'));

        clipboard = 'uptime';
        ssh.emit('\x1b[?2004h');
        ssh.inputs.clear();
        await open();
        await choose('paste');
        expect(ssh.inputs.join(), '\x1b[200~uptime\x1b[201~');

        // A program that takes the mouse keeps its click, however long.
        ssh.emit('\x1b[?1000h\x1b[?1006h');
        ssh.inputs.clear();
        final press = await tester.startGesture(
          tester.getTopLeft(view) + const Offset(60, 40),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 300));
        await press.up();
        await settleUi(tester);
        expect(entry('paste'), findsNothing);
        expect(ssh.inputs, hasLength(2));
      },
    );
    await fixture.dispose(tester);
  });

  testWidgets('a local terminal offers the same on right click', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final terminal = Terminal()..write('hello');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        home: Scaffold(
          body: TerminalContextMenu(
            id: 'local',
            canPaste: () => false,
            child: TerminalView(terminal),
          ),
        ),
      ),
    );
    Finder entry(String name) => find.byWidgetPredicate(
      (w) => w is PopupMenuItem<String> && w.value == 'terminal-$name-local',
    );
    Future<void> open() async {
      await tester.tap(
        find.byType(TerminalView),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(tester.widget<PopupMenuItem<String>>(entry('paste')).enabled, isFalse);
    await tester.tap(entry('select-all'));
    await tester.pumpAndSettle();
    await open();
    await tester.tap(entry('copy'));
    await tester.pumpAndSettle();
    expect(clipboard, contains('hello'));
  });
}
