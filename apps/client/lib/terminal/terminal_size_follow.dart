import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:xterm/xterm.dart';

/// The size of a shared session that this tab shows but does not decide:
/// a Remote Access view of another device's tab (that tab, or its controller,
/// decides), or a Server Sync window while another device owns the size.
///
/// The tab keeps exactly this grid and scales it down to fit its view. It
/// never reflows the session to its own width: full-screen programs (Claude
/// Code, vim, htop) draw for one size, so every device shows the same grid.
@immutable
class TerminalSizeFollow {
  const TerminalSizeFollow(this.columns, this.rows, {this.canTake = false});

  final int columns;
  final int rows;

  /// Whether this tab may make the session fit its own view instead
  /// (Server Sync). A Remote Access view cannot: the target decides.
  final bool canTake;

  @override
  bool operator ==(Object other) =>
      other is TerminalSizeFollow &&
      other.columns == columns &&
      other.rows == rows &&
      other.canTake == canTake;

  @override
  int get hashCode => Object.hash(columns, rows, canTake);

  @override
  String toString() => 'TerminalSizeFollow($columns×$rows, canTake: $canTake)';
}

/// The character cell TerminalView lays out for [style] and [scaler]: the
/// same measurement as xterm's TerminalPainter, so a grid sized with it is
/// exactly the grid the view draws.
Size measureTerminalCell(TerminalStyle style, TextScaler scaler) {
  const sample = 'mmmmmmmmmm';
  final textStyle = style.toTextStyle();
  final builder = ui.ParagraphBuilder(textStyle.getParagraphStyle())
    ..pushStyle(textStyle.getTextStyle(textScaler: scaler))
    ..addText(sample);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: double.infinity));
  final size = Size(
    paragraph.maxIntrinsicWidth / sample.length,
    paragraph.height,
  );
  paragraph.dispose();
  return size;
}
