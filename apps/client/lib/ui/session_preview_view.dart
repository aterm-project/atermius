// Paints a [SessionPreview] (lib/terminal/session_preview.dart) in the
// window chooser of a Host card: the terminal at its session's own grid,
// scaled down as a whole, or the desktop at its aspect ratio.
import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../desktop/desktop_display.dart';
import '../terminal/session_preview.dart';
import '../terminal/terminal_size_follow.dart';

/// Paints [preview] into the space it is given: a terminal at its session's
/// grid scaled down to fit (top-left kept), a desktop at its aspect ratio.
/// [placeholder] shows while there is nothing to paint.
class SessionPreviewView extends StatelessWidget {
  const SessionPreviewView({
    super.key,
    required this.preview,
    required this.theme,
    required this.textStyle,
    required this.placeholder,
  });

  final SessionPreview preview;
  final TerminalTheme theme;
  final TerminalStyle textStyle;
  final Widget Function(BuildContext context, SessionPreview preview)
  placeholder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: preview,
    builder: (context, _) {
      final terminal = preview.terminal;
      final display = preview.display;
      final shown =
          preview.status == SessionPreviewStatus.live ||
          preview.status == SessionPreviewStatus.closed;
      if (!shown || (terminal == null && display == null)) {
        return placeholder(context, preview);
      }
      if (display != null) {
        return ColoredBox(
          color: Colors.black,
          child: CustomPaint(
            painter: _DesktopPreviewPainter(display),
            child: const SizedBox.expand(),
          ),
        );
      }
      final cell = measureTerminalCell(
        textStyle,
        MediaQuery.textScalerOf(context),
      );
      const padding = EdgeInsets.all(6);
      final width = terminal!.viewWidth * cell.width + padding.horizontal;
      final height = terminal.viewHeight * cell.height + padding.vertical;
      return ColoredBox(
        color: theme.background,
        child: ClipRect(
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: height,
              // Only a picture: no focus, no input, no selection.
              child: ExcludeFocus(
                child: IgnorePointer(
                  child: TerminalView(
                    terminal,
                    readOnly: true,
                    autoResize: false,
                    hardwareKeyboardOnly: true,
                    showKeyboardOnTap: false,
                    simulateScroll: false,
                    padding: padding,
                    textStyle: textStyle,
                    theme: theme,
                    mouseCursor: SystemMouseCursors.basic,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _DesktopPreviewPainter extends CustomPainter {
  _DesktopPreviewPainter(this.display) : super(repaint: display);

  final DesktopDisplay display;

  @override
  void paint(Canvas canvas, Size size) {
    final desktop = display.size;
    if (desktop.width <= 1 || desktop.height <= 1) return;
    final scale = [
      size.width / desktop.width,
      size.height / desktop.height,
    ].reduce((a, b) => a < b ? a : b);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(
      (size.width - desktop.width * scale) / 2,
      (size.height - desktop.height * scale) / 2,
    );
    canvas.scale(scale);
    display.paint(canvas, includeCursor: false);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DesktopPreviewPainter old) => old.display != display;
}
