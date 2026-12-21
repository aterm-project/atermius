// Live, view-only thumbnails of running sessions for the window chooser of a
// Host card (design §7.8a): a tab another device shares, watched on a PIN-less
// preview link, or a Server Sync window. A terminal keeps the session's own
// grid (columns × rows) and the whole grid is scaled down to the card, so the
// thumbnail is the full-resolution screen, not a reflowed or shrunk copy.
// Nothing is ever typed or resized from here.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

import '../desktop/desktop_display.dart';
import '../remote_access/contracts.dart' show RemoteAccessException;

enum SessionPreviewStatus {
  /// The thumbnail is being opened.
  loading,

  /// Showing the session as it is now.
  live,

  /// The session ended or the thumbnail closed.
  closed,

  /// No thumbnail: [SessionPreview.code] says why.
  unavailable,
}

/// What a terminal thumbnail reads: the session's output from its current
/// screen on, and how to let it go again (never ends the session).
class TerminalPreviewSource {
  const TerminalPreviewSource({
    required this.output,
    required this.done,
    required this.close,
    this.columns,
    this.rows,
  });

  final Stream<String> output;
  final Future<void> done;
  final Future<void> Function() close;

  /// The session's grid when the source opened, if it knows it.
  final int? columns;
  final int? rows;
}

/// What a desktop thumbnail paints.
class DesktopPreviewSource {
  const DesktopPreviewSource({
    required this.display,
    required this.done,
    required this.close,
  });

  final DesktopDisplay display;
  final Future<void> done;
  final Future<void> Function() close;
}

/// One thumbnail. Opening starts at construction; [close] lets the session
/// go (it keeps running wherever it runs).
class SessionPreview extends ChangeNotifier {
  /// A terminal thumbnail. [open] gets the callback that applies the
  /// session's size whenever it changes.
  /// [onClose] runs when the thumbnail closes while it is still opening
  /// (to cancel the open).
  SessionPreview.terminal(
    Future<TerminalPreviewSource> Function(
      void Function(int columns, int rows) resize,
    )
    open, {
    VoidCallback? onClose,
  }) : terminal = Terminal(maxLines: 1000),
       _onClose = onClose {
    unawaited(_openTerminal(open));
  }

  /// A desktop thumbnail.
  SessionPreview.desktop(
    Future<DesktopPreviewSource> Function() open, {
    VoidCallback? onClose,
  }) : terminal = null,
       _onClose = onClose {
    unawaited(_openDesktop(open));
  }

  /// No thumbnail ([code] is a remote-access error code, or null).
  SessionPreview.unavailable([this.code])
    : terminal = null,
      _onClose = null,
      _status = SessionPreviewStatus.unavailable;

  final VoidCallback? _onClose;

  final Terminal? terminal;
  DesktopDisplay? _display;
  DesktopDisplay? get display => _display;

  SessionPreviewStatus _status = SessionPreviewStatus.loading;
  SessionPreviewStatus get status => _status;

  /// Why there is no thumbnail (an error code such as PREVIEW_NOT_ALLOWED),
  /// when [status] is [SessionPreviewStatus.unavailable].
  String? code;

  Future<void> Function()? _close;
  StreamSubscription<String>? _output;
  bool _closed = false;
  bool _disposed = false;

  bool get isClosed => _closed;

  Future<void> _openTerminal(
    Future<TerminalPreviewSource> Function(void Function(int, int)) open,
  ) async {
    final terminal = this.terminal!;
    void resize(int columns, int rows) {
      if (_closed || columns < 1 || rows < 1) return;
      if (terminal.viewWidth == columns && terminal.viewHeight == rows) return;
      terminal.resize(columns, rows);
      _changed();
    }

    final TerminalPreviewSource source;
    try {
      source = await open(resize);
    } on Object catch (error) {
      _fail(error);
      return;
    }
    if (_closed) {
      unawaited(source.close().catchError((Object _) {}));
      return;
    }
    _close = source.close;
    final columns = source.columns, rows = source.rows;
    if (columns != null && rows != null) resize(columns, rows);
    _output = source.output.listen((text) {
      if (_closed) return;
      terminal.write(text);
      // The view repaints from the terminal itself; the first output only
      // flips the status.
      if (_status == SessionPreviewStatus.loading) {
        _status = SessionPreviewStatus.live;
        _changed();
      }
    }, onError: (Object _) {});
    _status = SessionPreviewStatus.live;
    _changed();
    unawaited(
      source.done.then((_) => _ended(), onError: (Object _) => _ended()),
    );
  }

  Future<void> _openDesktop(
    Future<DesktopPreviewSource> Function() open,
  ) async {
    final DesktopPreviewSource source;
    try {
      source = await open();
    } on Object catch (error) {
      _fail(error);
      return;
    }
    if (_closed) {
      unawaited(source.close().catchError((Object _) {}));
      return;
    }
    _close = source.close;
    _display = source.display;
    _status = SessionPreviewStatus.live;
    _changed();
    unawaited(
      source.done.then((_) => _ended(), onError: (Object _) => _ended()),
    );
  }

  void _fail(Object error) {
    if (_closed) return;
    _status = SessionPreviewStatus.unavailable;
    code = _codeOf(error);
    _changed();
  }

  static String? _codeOf(Object error) =>
      error is RemoteAccessException ? error.code : null;

  void _ended() {
    if (_closed || _status == SessionPreviewStatus.unavailable) return;
    _status = SessionPreviewStatus.closed;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Lets the session go. Idempotent.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _onClose?.call();
    final output = _output;
    _output = null;
    unawaited(output?.cancel());
    final close = _close;
    _close = null;
    if (close != null) {
      try {
        await close();
      } on Object {
        // Already gone.
      }
    }
  }

  @override
  void dispose() {
    unawaited(close());
    _disposed = true;
    super.dispose();
  }
}
