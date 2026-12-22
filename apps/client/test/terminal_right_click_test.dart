import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  late Terminal terminal;
  late List<String> output;
  late int menus;

  Future<void> show(WidgetTester tester) async {
    output = [];
    menus = 0;
    terminal = Terminal(onOutput: output.add);
    await tester.pumpWidget(
      MaterialApp(
        home: GestureDetector(
          onSecondaryTapDown: (_) => menus++,
          child: TerminalView(terminal),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> rightClick(WidgetTester tester, Duration held) async {
    final click = await tester.startGesture(
      tester.getCenter(find.byType(TerminalView)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    if (held > Duration.zero) await tester.pump(held);
    await click.up();
    await tester.pump();
  }

  testWidgets('a right click opens the surrounding menu however short it is', (
    tester,
  ) async {
    await show(tester);
    await rightClick(tester, Duration.zero);
    expect(menus, 1);
    await rightClick(tester, const Duration(milliseconds: 60));
    expect(menus, 2);
    await rightClick(tester, const Duration(milliseconds: 300));
    expect(menus, 3);
    expect(output, isEmpty);
  });

  testWidgets('a program with mouse reporting gets the right click', (
    tester,
  ) async {
    await show(tester);
    terminal.write('\x1b[?1000h\x1b[?1006h');
    await rightClick(tester, Duration.zero);
    expect(output, hasLength(2));
    expect(menus, 0);

    terminal.write('\x1b[?1000l');
    output.clear();
    await rightClick(tester, Duration.zero);
    expect(output, isEmpty);
    expect(menus, 1);
  });
}
