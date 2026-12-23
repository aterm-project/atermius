import 'package:aterm_client/terminal/terminal_screen_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// The rows as seen: a cell never written looks like a space.
List<String> _screen(Terminal terminal) {
  final lines = terminal.buffer.lines;
  return [
    for (var row = 0; row < terminal.viewHeight; row++)
      String.fromCharCodes([
        for (var column = 0; column < terminal.viewWidth; column++)
          switch (lines[lines.length - terminal.viewHeight + row].getCodePoint(
            column,
          )) {
            0 => 0x20,
            final code => code,
          },
      ]).trimRight(),
  ];
}

Terminal _terminal() => Terminal()..resize(40, 6);

void main() {
  for (final (name, output) in [
    (
      'colours and wide characters',
      '\x1b[31mred\x1b[0m 中文 \x1b[1;44mbold\x1b[0m\r\n\$ ',
    ),
    ('a full screen program', 'shell\r\n\x1b[?1049h\x1b[3;5Htop\x1b[6;1Hq'),
  ]) {
    test('$name are repainted on another terminal', () {
      final source = _terminal()..write(output);
      final copy = _terminal()..write('stale\r\nstale');
      copy.write(terminalScreenSnapshot(source));
      expect(_screen(copy), _screen(source));
      expect(copy.isUsingAltBuffer, source.isUsingAltBuffer);
      expect(
        (copy.buffer.cursorX, copy.buffer.cursorY),
        (source.buffer.cursorX, source.buffer.cursorY),
      );
    });
  }
}
