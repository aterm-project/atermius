// The visible screen of a terminal as output that repaints it on another one:
// what a guest sees on joining. Scrollback and a screen hidden behind the
// alternate one are not part of it.
import 'package:xterm/xterm.dart';

String terminalScreenSnapshot(Terminal terminal) {
  final out =
      StringBuffer(terminal.isUsingAltBuffer ? '\x1b[?1049h' : '\x1b[?1049l')
        // No margins, origin or wrapping while painting.
        ..write('\x1b[0m\x1b[r\x1b[?6l\x1b[?7l\x1b[H\x1b[2J');
  final buffer = terminal.buffer;
  final lines = buffer.lines;
  final rows = terminal.viewHeight;
  final first = lines.length > rows ? lines.length - rows : 0;
  final cell = CellData.empty();
  for (var row = 0; row < rows && first + row < lines.length; row++) {
    final line = lines[first + row];
    var end = line.length < terminal.viewWidth
        ? line.length
        : terminal.viewWidth;
    while (end > 0) {
      line.getCellData(end - 1, cell);
      if (cell.content != 0 || cell.background != 0 || cell.flags != 0) break;
      end--;
    }
    if (end == 0) continue;
    out.write('\x1b[${row + 1};1H');
    var style = '';
    for (var column = 0; column < end; column++) {
      line.getCellData(column, cell);
      final next = _sgr(cell.foreground, cell.background, cell.flags);
      if (next != style) out.write(style = next);
      final code = cell.content & CellContent.codepointMask;
      out.writeCharCode(code == 0 ? 0x20 : code);
      if (cell.content >> CellContent.widthShift == 2) column++;
    }
  }
  if (buffer.marginTop != 0 || buffer.marginBottom != rows - 1) {
    out.write('\x1b[${buffer.marginTop + 1};${buffer.marginBottom + 1}r');
  }
  String mode(int number, bool on) => '\x1b[?$number${on ? 'h' : 'l'}';
  out
    ..write(mode(7, terminal.autoWrapMode))
    ..write(mode(1, terminal.cursorKeysMode))
    ..write(terminal.appKeypadMode ? '\x1b=' : '\x1b>')
    ..write(mode(2004, terminal.bracketedPasteMode))
    ..write(mode(25, terminal.cursorVisibleMode))
    ..write(mode(1000, false));
  final mouse = switch (terminal.mouseMode) {
    MouseMode.none => null,
    MouseMode.clickOnly => 9,
    MouseMode.upDownScroll => 1000,
    MouseMode.upDownScrollDrag => 1002,
    MouseMode.upDownScrollMove => 1003,
  };
  if (mouse != null) out.write(mode(mouse, true));
  final report = switch (terminal.mouseReportMode) {
    MouseReportMode.normal => null,
    MouseReportMode.utf => 1005,
    MouseReportMode.sgr => 1006,
    MouseReportMode.urxvt => 1015,
  };
  if (report != null) out.write(mode(report, true));
  out
    ..write('\x1b[${buffer.cursorY + 1};${buffer.cursorX + 1}H')
    ..write(
      _sgr(
        terminal.cursor.foreground,
        terminal.cursor.background,
        terminal.cursor.attrs,
      ),
    );
  return out.toString();
}

String _sgr(int foreground, int background, int flags) {
  final codes = <int>[0];
  for (final (bit, code) in const [
    (CellAttr.bold, 1),
    (CellAttr.faint, 2),
    (CellAttr.italic, 3),
    (CellAttr.underline, 4),
    (CellAttr.blink, 5),
    (CellAttr.inverse, 7),
    (CellAttr.invisible, 8),
    (CellAttr.strikethrough, 9),
  ]) {
    if (flags & bit != 0) codes.add(code);
  }
  void color(int value, int base) {
    final number = value & CellColor.valueMask;
    switch (value & CellColor.typeMask) {
      case CellColor.named:
        codes.add(number < 8 ? base + number : base + 60 + number - 8);
      case CellColor.palette:
        codes.addAll([base + 8, 5, number]);
      case CellColor.rgb:
        codes.addAll([
          base + 8,
          2,
          number >> 16 & 0xff,
          number >> 8 & 0xff,
          number & 0xff,
        ]);
    }
  }

  color(foreground, 30);
  color(background, 40);
  return '\x1b[${codes.join(';')}m';
}
