import 'dart:async';

import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'mcp_ui_scope.dart';
import 'surfaces.dart';
import 'window_caption.dart';

/// How a notice is tinted.
enum AppNoticeTone { plain, warning, error }

/// The one button a notice can carry.
class AppNoticeAction {
  const AppNoticeAction({
    required this.label,
    required this.onPressed,
    this.key,
  });

  final String label;
  final VoidCallback onPressed;
  final Key? key;
}

/// Short messages of the app: compact cards at the top right of the window,
/// below the tab bar. They replace the Material SnackBar, which sat across
/// the foot of the window.
///
/// They live in the window's outermost overlay. In the app that is the one
/// of `WindowsWindowChrome`, above the Navigator: a notice lies over every
/// page, dialog and menu, and code in `MaterialApp.builder` can show one.
///
/// Look the notices up before an `await` when the caller may be gone after
/// it, the same way a `ScaffoldMessenger` was held.
abstract class AppNotices {
  /// Notices of the window [context] is in, or null when there is no
  /// [Overlay] above it.
  static AppNotices? maybeOf(BuildContext context) {
    if (!context.mounted) return null;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return null;
    return _overlayNotices[overlay] ??= _NoticeModel(overlay);
  }

  /// Like [maybeOf]; where there is nowhere to show a notice the result
  /// drops what it is given.
  static AppNotices of(BuildContext context) =>
      maybeOf(context) ?? const _NoNotices();

  /// Whether a notice shown now would still reach the window.
  bool get mounted;

  /// Shows [message] for [duration]. A message that is already up is not
  /// repeated: its time starts again. A notice with a [key] takes the place
  /// of the one shown with the same key. A notice about one tab or pane
  /// names it as [frame]: the MCP `ui_*` tools then show and operate it
  /// (its [action]) only with the access they have to that tab's machine,
  /// like the tab itself.
  void show(
    String message, {
    AppNoticeTone tone = AppNoticeTone.plain,
    IconData? icon,
    Color? iconColor,
    AppNoticeAction? action,
    Duration duration = defaultDuration,
    int maxLines = 5,
    Key? key,
    String? frame,
  });

  /// Takes down every notice at once, so that the next one is read alone.
  void clear();

  static const defaultDuration = Duration(seconds: 4);

  /// At most this many notices are up; the oldest makes room.
  static const maxVisible = 3;
}

/// One set of notices per root overlay, that is, per window.
final _overlayNotices = Expando<_NoticeModel>('app notices');

class _NoNotices implements AppNotices {
  const _NoNotices();

  @override
  bool get mounted => false;

  @override
  void show(
    String message, {
    AppNoticeTone tone = AppNoticeTone.plain,
    IconData? icon,
    Color? iconColor,
    AppNoticeAction? action,
    Duration duration = AppNotices.defaultDuration,
    int maxLines = 5,
    Key? key,
    String? frame,
  }) {}

  @override
  void clear() {}
}

class _Notice {
  _Notice({
    required this.id,
    required this.message,
    required this.tone,
    required this.icon,
    required this.iconColor,
    required this.action,
    required this.duration,
    required this.maxLines,
    required this.key,
    required this.frame,
  });

  final int id;
  final String message;
  final AppNoticeTone tone;
  final IconData? icon;
  final Color? iconColor;
  final AppNoticeAction? action;
  final int maxLines;
  final Key? key;
  final String? frame;
  Duration duration;

  /// Counts repeats of the same message; a new value restarts the timer.
  int shows = 0;
}

class _NoticeModel extends ChangeNotifier implements AppNotices {
  _NoticeModel(this._overlay);

  final OverlayState _overlay;

  /// In the overlay only while there is something to show.
  OverlayEntry? _entry;
  final _items = <_Notice>[];
  int _nextId = 0;

  @override
  bool get mounted => _overlay.mounted;

  @override
  void show(
    String message, {
    AppNoticeTone tone = AppNoticeTone.plain,
    IconData? icon,
    Color? iconColor,
    AppNoticeAction? action,
    Duration duration = AppNotices.defaultDuration,
    int maxLines = 5,
    Key? key,
    String? frame,
  }) {
    if (!mounted || message.trim().isEmpty) return;
    final same = _items
        .where(
          (item) =>
              item.message == message && item.tone == tone && item.key == key,
        )
        .firstOrNull;
    if (same != null) {
      same
        ..duration = duration
        ..shows += 1;
    } else {
      // A keyed notice (one source, one line) replaces its predecessor.
      if (key != null) _items.removeWhere((item) => item.key == key);
      _items.add(
        _Notice(
          id: _nextId++,
          message: message,
          tone: tone,
          icon: icon,
          iconColor: iconColor,
          action: action,
          duration: duration,
          maxLines: maxLines,
          key: key,
          frame: frame,
        ),
      );
      while (_items.length > AppNotices.maxVisible) {
        _items.removeAt(0);
      }
    }
    _changed();
  }

  @override
  void clear() {
    if (_items.isEmpty) return;
    _items.clear();
    if (mounted) _changed();
  }

  void _remove(_Notice notice) {
    if (_items.remove(notice)) _changed();
  }

  void _changed() {
    if (_items.isEmpty) {
      _entry?.remove();
      _entry = null;
    } else if (_entry == null) {
      _overlay.insert(
        _entry = OverlayEntry(builder: (_) => _NoticeLayer(model: this)),
      );
    }
    notifyListeners();
  }
}

/// Marks controls at the top of the window, such as the header of a panel,
/// that a notice must not cover where it would span the window: on a narrow
/// one the notices start below them.
class AppNoticeKeepClear extends StatefulWidget {
  const AppNoticeKeepClear({required this.child, super.key});

  final Widget child;

  /// Lowest edge of the marked controls, in window coordinates.
  static final _bottom = ValueNotifier<double>(0);
  static final _edges = <State, double>{};

  static void _report(State state, double? edge) {
    if (edge == null) {
      _edges.remove(state);
    } else {
      _edges[state] = edge;
    }
    _bottom.value = _edges.values.fold(0, (a, b) => a > b ? a : b);
  }

  @override
  State<AppNoticeKeepClear> createState() => _AppNoticeKeepClearState();
}

class _AppNoticeKeepClearState extends State<AppNoticeKeepClear> {
  void _measure() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final box = mounted ? context.findRenderObject() : null;
    if (box is RenderBox && box.attached && box.hasSize) {
      AppNoticeKeepClear._report(
        this,
        box.localToGlobal(Offset(0, box.size.height)).dy,
      );
    }
  });

  @override
  void dispose() {
    // The tree is locked while it unmounts.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => AppNoticeKeepClear._report(this, null),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Also depends on the window size, to measure again when it changes.
    MediaQuery.sizeOf(context);
    _measure();
    return widget.child;
  }
}

/// The column of cards. Only the cards take the pointer; everything beside
/// them stays clickable.
class _NoticeLayer extends StatelessWidget {
  const _NoticeLayer({required this.model});

  final _NoticeModel model;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, AppNoticeKeepClear._bottom]),
    builder: (context, _) {
      final items = model._items;
      if (items.isEmpty) return const SizedBox.shrink();
      final media = MediaQuery.of(context);
      // Below the tab bar and the window buttons that share its row.
      final bar = WindowBarMetrics.of(context, WindowChromeScope.of(context));
      var top = media.padding.top + bar.height + 8;
      // Only for controls near the top: below a bottom sheet's header a
      // notice would land in the middle of the screen.
      final clear = AppNoticeKeepClear._bottom.value;
      if (media.size.width < 600 &&
          clear + 8 > top &&
          clear < media.size.height / 3) {
        top = clear + 8;
      }
      return Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: EdgeInsets.only(
            top: top,
            right: media.padding.right + 12,
            left: media.padding.left + 12,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppNoticeCard.maxWidth),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final item in items)
                  AppNoticeCard._(
                    item,
                    key: item.key ?? ValueKey('app-notice-${item.id}'),
                    shows: item.shows,
                    onGone: () => model._remove(item),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// One notice. Leaves by itself; a click or a pointer resting on it are the
/// reader's say: the click takes it down, the pointer keeps it up.
class AppNoticeCard extends StatefulWidget {
  const AppNoticeCard._(
    this._notice, {
    required this.shows,
    required this.onGone,
    super.key,
  });

  static const maxWidth = 320.0;

  final _Notice _notice;

  /// Repeats of the message so far; a change starts its time again.
  final int shows;
  final VoidCallback onGone;

  String get message => _notice.message;
  AppNoticeTone get tone => _notice.tone;

  @override
  State<AppNoticeCard> createState() => _AppNoticeCardState();
}

class _AppNoticeCardState extends State<AppNoticeCard>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: MotionDurations.standard,
    reverseDuration: MotionDurations.quick,
  );
  late final _shown = CurvedAnimation(
    parent: _controller,
    curve: MotionCurves.enter,
    reverseCurve: MotionCurves.exit,
  );
  Timer? _timer;
  bool _leaving = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _controller.forward();
    _arm(widget._notice.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduced(context);
    _controller
      ..duration = reduced ? Duration.zero : MotionDurations.standard
      ..reverseDuration = reduced ? Duration.zero : MotionDurations.quick;
  }

  @override
  void didUpdateWidget(AppNoticeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shows != oldWidget.shows && !_leaving && !_hovered) {
      _arm(widget._notice.duration);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _shown.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _arm(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _leave);
  }

  void _leave() {
    if (_leaving || !mounted) return;
    _leaving = true;
    _timer?.cancel();
    _controller.reverse().whenCompleteOrCancel(() {
      if (mounted) widget.onGone();
    });
  }

  Widget _marked(Widget child) => switch (widget._notice.frame) {
    final frame? => McpUiScope.frame(frame, child: child),
    null => child,
  };

  void _hover(bool value) {
    if (_leaving || _hovered == value) return;
    _hovered = value;
    if (value) {
      _timer?.cancel();
    } else {
      // Read while the pointer was on it: a short rest, then it goes.
      _arm(const Duration(milliseconds: 1500));
    }
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget._notice;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final (tint, foreground) = switch (notice.tone) {
      AppNoticeTone.plain => (palette.surfaceSoft, palette.text),
      AppNoticeTone.warning => (palette.warningContainer, palette.text),
      AppNoticeTone.error => (
        palette.errorContainer,
        palette.onErrorContainer,
      ),
    };
    final action = notice.action;
    final textStyle = TextStyle(
      color: foreground,
      fontSize: 12.5,
      height: 1.3,
      fontWeight: FontWeight.w400,
      decoration: TextDecoration.none,
    );
    final card = GlassSurface(
      borderRadius: BorderRadius.circular(density.radiusMd),
      tint: tint,
      opacity: palette.isDark ? .9 : .94,
      elevated: true,
      padding: EdgeInsets.fromLTRB(11, 7, action == null ? 11 : 5, 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (notice.icon case final icon?) ...[
            Icon(icon, size: 15, color: notice.iconColor ?? foreground),
            const SizedBox(width: 7),
          ],
          Flexible(
            // The notice's own semantics carry the whole message.
            child: ExcludeSemantics(
              child: Text(
                notice.message,
                maxLines: notice.maxLines,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: 4),
            TextButton(
              key: action.key,
              style: TextButton.styleFrom(
                foregroundColor: notice.tone == AppNoticeTone.error
                    ? palette.onErrorContainer
                    : palette.accentText,
                minimumSize: const Size(0, 26),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                // A finger gets the usual 48; a mouse keeps the card low.
                tapTargetSize: AppDensity.of(context).isCompact
                    ? MaterialTapTargetSize.shrinkWrap
                    : MaterialTapTargetSize.padded,
                visualDensity: AppDensity.of(context).isCompact
                    ? VisualDensity.compact
                    : VisualDensity.standard,
                // From the text theme: it carries the CJK fallback.
                textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onPressed: () {
                _leave();
                action.onPressed();
              },
              child: Text(action.label),
            ),
          ],
        ],
      ),
    );
    final moves = AppMotion.levelOf(context) == MotionLevel.full;
    final shown = _shown;
    return SizeTransition(
      sizeFactor: shown,
      alignment: Alignment.topRight,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: FadeTransition(
          opacity: shown,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: moves ? const Offset(.08, 0) : Offset.zero,
              end: Offset.zero,
            ).animate(shown),
            // For screen readers, UI Automation and the MCP ui_* tools: the
            // message is read out when it appears (a live region, like a
            // SnackBar), can be dismissed, and its action is a button of
            // its own. A click on the card is not offered as a "button".
            child: _marked(
              Semantics(
                container: true,
                liveRegion: true,
                label: notice.message,
                onDismiss: _leave,
                child: MouseRegion(
                  onEnter: (_) => _hover(true),
                  onExit: (_) => _hover(false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: _leave,
                    child: card,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
