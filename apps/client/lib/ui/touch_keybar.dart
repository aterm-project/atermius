import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:xterm/xterm.dart' show TerminalKey;

import '../l10n/l10n.dart';
import '../platform/window_keyboard_insets.dart';
import '../storage/terminal_keybar_store.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'ios_native/ios_native.dart';
import 'surfaces.dart';
import 'wallpaper.dart';

/// Device-wide touch keybar preferences shared by every terminal pane and
/// remote desktop.
///
/// Pinning keeps the expanded key rows open across typing, IME show/hide,
/// resizing, tab/split switches and restarts. The value is loaded lazily the
/// first time a visible keybar mounts, so app roots need no extra wiring.
class TerminalKeybarPreferences extends ChangeNotifier {
  TerminalKeybarPreferences({TerminalKeybarStore Function()? storeFactory})
    : _storeFactory = storeFactory ?? createTerminalKeybarStore;

  static TerminalKeybarPreferences? _instance;

  /// Process-wide preferences used by every [TouchKeybar].
  static TerminalKeybarPreferences get instance =>
      _instance ??= TerminalKeybarPreferences();

  @visibleForTesting
  static set debugInstance(TerminalKeybarPreferences? preferences) =>
      _instance = preferences;

  static const _pinnedValue = 'pinned';
  static const _unpinnedValue = 'off';

  final TerminalKeybarStore Function() _storeFactory;
  TerminalKeybarStore? _store;
  Future<void>? _loading;
  bool _pinned = false;
  bool _writeFailed = false;
  int _revision = 0;
  Future<void>? _writeChain;
  bool _disposed = false;

  /// Whether expanded keys stay open in every keybar.
  bool get pinned => _pinned;

  /// Whether the last attempt to persist a choice failed. The choice still
  /// applies for this run.
  bool get writeFailed => _writeFailed;

  /// Loads the stored preference once. Failures keep the unpinned default.
  Future<void> ensureLoaded() => _loading ??= _load(_storeFactory());

  /// Loads from [store]; later [setPinned] calls persist to it.
  Future<void> load(TerminalKeybarStore store) => _loading = _load(store);

  Future<void> _load(TerminalKeybarStore store) async {
    _store = store;
    final revision = _revision;
    String? stored;
    try {
      stored = await store.read();
    } on Object {
      stored = null;
    }
    // A choice made while the read was in flight wins over the stored value.
    if (_disposed || revision != _revision) return;
    final next = stored == _pinnedValue;
    if (next != _pinned) {
      _pinned = next;
      notifyListeners();
    }
  }

  /// Applies [pinned] immediately and persists it. Writes are serialized and
  /// coalesced; only the latest choice may update [writeFailed].
  Future<void> setPinned(bool pinned) {
    final revision = ++_revision;
    if (pinned != _pinned) {
      _pinned = pinned;
      notifyListeners();
    }
    final store = _store;
    if (store == null) return Future<void>.value();
    final value = pinned ? _pinnedValue : _unpinnedValue;
    // Created per call so the chain runs in the caller's zone.
    final previous = _writeChain ?? Future<void>.value();
    final next = previous.then((_) async {
      if (revision != _revision || _disposed) return;
      var failed = false;
      try {
        await store.write(value);
      } on Object {
        failed = true;
      }
      if (revision != _revision || _disposed) return;
      if (_writeFailed != failed) {
        _writeFailed = failed;
        notifyListeners();
      }
    });
    _writeChain = next;
    return next;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A soft modifier of a [TouchKeybar]. [meta] is the Windows (Super) key,
/// which only a remote desktop offers.
enum KeybarModifier { ctrl, alt, shift, meta }

/// How a soft modifier applies: not at all, to the next key only, or to every
/// key until it is released.
enum KeybarLatch { off, armed, locked }

/// The soft modifier state behind a [TouchKeybar], owned by the host so that
/// the input path it drives (IME text, hardware keys) can use and release an
/// armed modifier too.
///
/// A tap arms a modifier for the next key only. Arming never waits for a
/// possible second tap; a second tap within [kDoubleTapTimeout] upgrades it to
/// a lock that stays until the modifier is tapped again or [releaseAll].
class KeybarModifierLatches extends ChangeNotifier {
  KeybarModifierLatches({
    this.modifiers = const [
      KeybarModifier.ctrl,
      KeybarModifier.alt,
      KeybarModifier.shift,
    ],
    this.onTransition,
  });

  /// The modifiers the keybar offers, in the order it shows them.
  final List<KeybarModifier> modifiers;

  /// Called synchronously, before listeners are notified, whenever a modifier
  /// starts or stops applying (off to armed or locked, and back). A remote
  /// desktop presses or releases the real key here.
  final void Function(KeybarModifier modifier, bool active)? onTransition;

  final _latches = <KeybarModifier, KeybarLatch>{};
  KeybarModifier? _doubleTapCandidate;
  Timer? _doubleTapTimer;
  bool _disposed = false;

  KeybarLatch operator [](KeybarModifier modifier) =>
      _latches[modifier] ?? KeybarLatch.off;

  /// Whether [modifier] applies to the next key, armed or locked.
  bool isActive(KeybarModifier modifier) => this[modifier] != KeybarLatch.off;

  bool get anyActive => modifiers.any(isActive);

  void _cancelDoubleTap() {
    _doubleTapTimer?.cancel();
    _doubleTapTimer = null;
    _doubleTapCandidate = null;
  }

  /// A tap on [modifier]'s key.
  void tap(KeybarModifier modifier) {
    final secondTap = _doubleTapCandidate == modifier;
    _cancelDoubleTap();
    final next = switch (this[modifier]) {
      KeybarLatch.off => KeybarLatch.armed,
      KeybarLatch.armed => secondTap ? KeybarLatch.locked : KeybarLatch.off,
      KeybarLatch.locked => KeybarLatch.off,
    };
    if (next == KeybarLatch.armed) {
      // Arm immediately; a second tap inside the window upgrades to a lock.
      _doubleTapCandidate = modifier;
      _doubleTapTimer = Timer(kDoubleTapTimeout, () {
        _doubleTapTimer = null;
        _doubleTapCandidate = null;
      });
    }
    _apply({modifier: next});
  }

  /// Locks [modifier] at once (the assistive-technology lock action).
  void lock(KeybarModifier modifier) {
    _cancelDoubleTap();
    _apply({modifier: KeybarLatch.locked});
  }

  /// Releases every modifier, armed or locked.
  void releaseAll() {
    _cancelDoubleTap();
    _apply({for (final modifier in modifiers) modifier: KeybarLatch.off});
  }

  /// Releases armed (not locked) modifiers after an effective key. Returns
  /// whether any was armed.
  bool consumeArmed() {
    if (!modifiers.any((modifier) => this[modifier] == KeybarLatch.armed)) {
      return false;
    }
    _cancelDoubleTap();
    _apply({
      for (final modifier in modifiers)
        if (this[modifier] == KeybarLatch.armed) modifier: KeybarLatch.off,
    });
    return true;
  }

  void _apply(Map<KeybarModifier, KeybarLatch> next) {
    if (_disposed) return;
    var changed = false;
    for (final modifier in modifiers) {
      final before = this[modifier];
      final after = next[modifier] ?? before;
      if (before == after) continue;
      changed = true;
      _latches[modifier] = after;
      if ((before == KeybarLatch.off) != (after == KeybarLatch.off)) {
        onTransition?.call(modifier, after != KeybarLatch.off);
      }
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelDoubleTap();
    super.dispose();
  }
}

/// An icon button placed in a fixed slot of a [TouchKeybar], drawn like its
/// keyboard and pin buttons.
@immutable
class TouchKeybarAction {
  const TouchKeybarAction({
    required this.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.value,
  });

  final Key key;
  final IconData icon;

  /// Tooltip and accessible name.
  final String label;
  final VoidCallback? onPressed;

  /// Accessible value, such as the mode a toggle is in.
  final String? value;
}

/// The touch keybar of SSH terminals and remote desktops: the keys a touch
/// keyboard lacks, in one look and one behavior.
///
/// Ctrl, Alt, Shift (and Win where [KeybarModifierLatches.modifiers] has
/// [KeybarModifier.meta]) are sticky soft modifiers kept in [modifiers]: a
/// tap arms one for the next key, a double tap locks it, Reset releases
/// them. Arrows, Del and Backspace repeat while held. More shows the rest of
/// the keys; the pin keeps them open in every keybar of the device
/// ([TerminalKeybarPreferences]).
///
/// Rows are packed to the available width without shrinking tap targets.
/// When the pane is too short for every expanded key, the bar keeps at most
/// half of the pane (and at least two key rows for the content above) and at
/// most [maxRows] rows, and the rows scroll horizontally instead.
class TouchKeybar extends StatefulWidget {
  const TouchKeybar({
    super.key,
    required this.modifiers,
    required this.onKey,
    this.readOnly = false,
    this.onPaste,
    this.onFocusTarget,
    this.onToggleKeyboard,
    this.keyboardShown,
    this.terminalBackground,
    this.blurBackdrop = true,
    this.availablePaneHeight,
    this.maxRows,
    this.textScale,
    this.leading = const [],
    this.trailing,
    this.keyFor,
  });

  final KeybarModifierLatches modifiers;

  /// Sends a non-modifier key. Applying [modifiers] to it is the host's job.
  final ValueChanged<TerminalKey> onKey;
  final bool readOnly;

  /// The Paste key; hidden when null.
  final Future<void> Function()? onPaste;

  /// Called after keys, modifiers and bar toggles, to keep input focus on
  /// the view the bar drives.
  final VoidCallback? onFocusTarget;

  /// Shows a keyboard button; called with whether the software keyboard is
  /// shown at the time of the tap.
  final ValueChanged<bool>? onToggleKeyboard;

  /// Whether the software keyboard is shown, when the host knows it; null
  /// tracks the window's keyboard inset.
  final bool? keyboardShown;

  /// Background of the terminal driven by this bar. A whole-window wallpaper
  /// uses the same overlay as that terminal and its workspace tab bar.
  final Color? terminalBackground;

  /// False over a live picture (a remote desktop): the bar is opaque rather
  /// than blurring what is under it.
  final bool blurBackdrop;

  /// Bounded height of the containing pane, including this keybar. Short
  /// panes keep fewer, horizontally scrollable key rows so the content above
  /// retains room. Defaults to the screen height.
  final double? availablePaneHeight;

  /// At most this many rows of keys, even when the pane has room for more.
  final int? maxRows;

  /// The content's text scale; adds a key that resets it to 1.
  final ValueNotifier<double>? textScale;

  /// Fixed buttons at the start of the first row, outside its scrolling keys.
  final List<TouchKeybarAction> leading;

  /// A 48 px wide control at the end of the first row, after More and the
  /// pin (a remote desktop's slide handle).
  final Widget? trailing;

  /// Keys for the buttons of [TerminalKey]s and [KeybarModifier]s.
  final Key? Function(Object key)? keyFor;

  @override
  State<TouchKeybar> createState() => _TouchKeybarState();
}

class _TouchKeybarState extends State<TouchKeybar> with WidgetsBindingObserver {
  static const _horizontalPadding = 6.0;
  // Guards against sub-pixel differences between measuring and painting.
  static const _measureSlack = 4.0;
  static const _lockIconSize = 14.0;
  static const _lockIconGap = 2.0;
  static const _pinIconSize = 18.0;
  static const _keyboardIconSize = 20.0;

  late final TerminalKeybarPreferences _preferences;
  bool _expanded = false;
  bool _keyboardShown = false;
  bool _usesWindowKeyboardInsets = false;

  bool get _tracksKeyboard =>
      widget.onToggleKeyboard != null && widget.keyboardShown == null;
  bool get _shown => widget.keyboardShown ?? _keyboardShown;

  @override
  void initState() {
    super.initState();
    _preferences = TerminalKeybarPreferences.instance
      ..addListener(_preferencesChanged);
    unawaited(_preferences.ensureLoaded());
    widget.modifiers.addListener(_modifiersChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_tracksKeyboard) return;
    final keyboardInsets = WindowKeyboardInsets.maybeOf(context);
    _usesWindowKeyboardInsets = keyboardInsets != null;
    _keyboardShown = (keyboardInsets?.bottom ?? _rawKeyboardBottom) > 0;
  }

  // The raw view inset: Scaffold bodies see a MediaQuery without it.
  double get _rawKeyboardBottom => View.of(context).viewInsets.bottom;

  @override
  void didChangeMetrics() {
    if (!mounted || !_tracksKeyboard || _usesWindowKeyboardInsets) return;
    final shown = _rawKeyboardBottom > 0;
    if (shown != _keyboardShown) setState(() => _keyboardShown = shown);
  }

  @override
  void didUpdateWidget(covariant TouchKeybar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.modifiers, widget.modifiers)) {
      oldWidget.modifiers.removeListener(_modifiersChanged);
      widget.modifiers.addListener(_modifiersChanged);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _preferences.removeListener(_preferencesChanged);
    widget.modifiers.removeListener(_modifiersChanged);
    super.dispose();
  }

  void _preferencesChanged() {
    if (mounted) setState(() {});
  }

  /// Modifiers change at once; input can use one up while widgets build, so
  /// only the repaint waits for the end of that frame.
  void _modifiersChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _focusTarget() => widget.onFocusTarget?.call();

  void _tapModifier(KeybarModifier modifier) {
    if (widget.readOnly) return;
    if (isIosPhone(context)) AppleHaptics.light(context);
    widget.modifiers.tap(modifier);
    _focusTarget();
  }

  void _lockModifier(KeybarModifier modifier) {
    if (widget.readOnly) return;
    if (isIosPhone(context)) AppleHaptics.light(context);
    widget.modifiers.lock(modifier);
    _focusTarget();
  }

  void _send(TerminalKey key) {
    if (widget.readOnly) return;
    if (isIosPhone(context)) {
      AppleHaptics.light(context);
    } else {
      AppleHaptics.selection(context);
    }
    widget.onKey(key);
    _focusTarget();
  }

  Future<void> _paste() async {
    final paste = widget.onPaste;
    if (widget.readOnly || paste == null) return;
    if (isIosPhone(context)) AppleHaptics.light(context);
    await paste();
  }

  void _toggleKeyboard() {
    if (widget.readOnly) return;
    if (isIosPhone(context)) AppleHaptics.light(context);
    widget.onToggleKeyboard?.call(_shown);
  }

  void _toggleExpanded(bool expanded) {
    if (isIosPhone(context)) AppleHaptics.light(context);
    setState(() => _expanded = !expanded);
    // Collapsing is the explicit way out of a pinned layout.
    if (expanded && _preferences.pinned) {
      unawaited(_preferences.setPinned(false));
    }
    _focusTarget();
  }

  void _togglePinned() {
    if (isIosPhone(context)) AppleHaptics.light(context);
    final pinned = !_preferences.pinned;
    // The pin is only shown while expanded; unpinning keeps this bar open.
    setState(() => _expanded = true);
    unawaited(_preferences.setPinned(pinned));
    _focusTarget();
  }

  double _iosBottomSafePad(BuildContext context) {
    final mq = MediaQuery.of(context);
    final view = View.of(context);
    final dpr = view.devicePixelRatio;
    final rawInsetBottom = dpr > 0 ? view.viewInsets.bottom / dpr : 0.0;
    final keyboardOpen =
        _shown || mq.viewInsets.bottom > 0 || rawInsetBottom > 0;
    return keyboardOpen ? 0.0 : mq.padding.bottom;
  }

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) {
      final c = IosColors.of(context);
      final mq = MediaQuery.of(context);
      final bottomSafePad = _iosBottomSafePad(context);
      // Over a whole-window wallpaper the bar is the terminal's overlay down
      // to the home indicator, with its keys in the dark palette, as below
      // for the other touch devices. Otherwise it stays the keyboard
      // accessory glass of the app theme. The key rows keep their slot.
      final onOverlay =
          widget.terminalBackground != null &&
          wallpaperTerminalBarTinted(context);
      final fill = c.isDark ? const Color(0xB31C1C1E) : const Color(0xCCD1D3D9);
      final rows = ExcludeFocus(
        // Pointer/semantics activation must not take focus from the IME.
        child: Padding(
          padding: EdgeInsets.only(
            left: mq.padding.left,
            right: mq.padding.right,
            bottom: bottomSafePad,
          ),
          child: LayoutBuilder(builder: _buildRows),
        ),
      );
      return Theme(
        data: onOverlay ? darkAppThemeOf(context) : Theme.of(context),
        child: WallpaperTerminalBar(
          terminalBackground: widget.terminalBackground,
          child: widget.blurBackdrop
              ? IosGlassBar(
                  sigma: 20,
                  plain: onOverlay,
                  fill: fill,
                  child: rows,
                )
              : ColoredBox(color: fill.withValues(alpha: 1), child: rows),
        ),
      );
    }
    final tinted =
        widget.terminalBackground != null &&
        wallpaperTerminalBarTinted(context);
    final textScale = widget.textScale;
    return Theme(
      data: tinted ? darkAppThemeOf(context) : Theme.of(context),
      child: WallpaperTerminalBar(
        terminalBackground: widget.terminalBackground,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: tinted
                  ? const SizedBox.shrink()
                  : widget.blurBackdrop
                  ? GlassSurface(
                      tint: Theme.of(context).colorScheme.surfaceContainerLow,
                      sigma: 22,
                      material: false,
                      child: const SizedBox.expand(),
                    )
                  // No blur over a live picture: the glass's own fill.
                  : ColoredBox(
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                    ),
            ),
            // Keep the key rows in the same slot as the wallpaper changes so
            // expanded rows, scrolling and held modifiers keep their state.
            Material(
              type: MaterialType.transparency,
              child: ExcludeFocus(
                // Pointer/semantics activation must not take focus from the IME.
                child: textScale != null
                    ? ValueListenableBuilder<double>(
                        valueListenable: textScale,
                        builder: (context, _, _) =>
                            LayoutBuilder(builder: _buildRows),
                      )
                    : LayoutBuilder(builder: _buildRows),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRows(BuildContext context, BoxConstraints constraints) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final iosPhone = isIosPhone(context);
    final iosColors = iosPhone ? IosColors.of(context) : null;
    final textStyle = iosPhone
        ? IosType.mono.copyWith(fontSize: 15, fontWeight: FontWeight.w500)
        : (theme.textTheme.labelLarge ?? const TextStyle(fontSize: 14));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : MediaQuery.sizeOf(context).width;
    final readOnly = widget.readOnly;
    final latches = widget.modifiers;
    Key? keyOf(Object key) => widget.keyFor?.call(key);

    double measure(String label, {double extra = 0}) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: textStyle),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final measured = painter.width;
      painter.dispose();
      return math.max(
        kMinInteractiveDimension,
        (measured + extra + 2 * _horizontalPadding + _measureSlack)
            .ceilToDouble(),
      );
    }

    final linePainter = TextPainter(
      text: TextSpan(text: 'Mg', style: textStyle),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final rowExtent = math.max(
      kMinInteractiveDimension,
      (linePainter.height + 16).ceilToDouble(),
    );
    linePainter.dispose();

    final buttonStyle = iosPhone
        ? TextButton.styleFrom(
            minimumSize: const Size(kMinInteractiveDimension, 36),
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 7),
            backgroundColor: Colors.transparent,
            overlayColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            foregroundColor: iosColors!.label,
            disabledForegroundColor: iosColors.tertiaryLabel,
            textStyle: textStyle,
          )
        : TextButton.styleFrom(
            minimumSize: const Size(kMinInteractiveDimension, 36),
            padding: const EdgeInsets.symmetric(horizontal: _horizontalPadding),
            textStyle: textStyle,
          );

    Color iosActiveForeground(IosColors c) =>
        ThemeData.estimateBrightnessForColor(c.tint) == Brightness.light
        ? const Color(0xFF000000)
        : const Color(0xFFFFFFFF);

    Widget wrapKeycap(
      Widget child, {
      bool active = false,
      bool enabled = true,
    }) {
      if (!iosPhone) return child;
      final c = iosColors!;
      final fg = !enabled
          ? c.tertiaryLabel
          : (active ? iosActiveForeground(c) : c.label);
      final bg = active
          ? c.tint
          : (c.isDark
                ? c.fill
                : Colors.white.withValues(alpha: enabled ? 0.92 : 0.55));
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: bg,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(
              AppDensity.of(context).radiusSm,
            ),
          ),
          shadows: enabled
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: c.isDark ? 0.28 : 0.12,
                    ),
                    blurRadius: 0,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: SizedBox.expand(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Center(
              child: IconTheme.merge(
                data: IconThemeData(color: fg),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: fg),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
    }

    ButtonStyle selectedStyle(bool selected) => iosPhone || !selected
        ? buttonStyle
        : buttonStyle.copyWith(
            backgroundColor: WidgetStatePropertyAll(
              theme.colorScheme.secondaryContainer,
            ),
            foregroundColor: WidgetStatePropertyAll(
              theme.colorScheme.onSecondaryContainer,
            ),
          );

    _KeySpec button(
      String label,
      String tooltip,
      VoidCallback? onPressed, {
      bool selected = false,
      TooltipTriggerMode? tooltipTriggerMode,
      Key? buttonKey,
    }) => _KeySpec(
      measure(label),
      Tooltip(
        message: tooltip,
        triggerMode: tooltipTriggerMode,
        child: TextButton(
          key: buttonKey,
          style: selectedStyle(selected),
          onPressed: onPressed,
          child: Semantics(
            toggled: selected ? true : null,
            child: wrapKeycap(
              _label(label),
              active: selected,
              enabled: onPressed != null,
            ),
          ),
        ),
      ),
    );

    _KeySpec key(
      String label,
      TerminalKey key, [
      String? tooltip,
      bool repeatable = false,
    ]) {
      if (!repeatable) {
        return button(
          label,
          tooltip ?? label,
          readOnly ? null : () => _send(key),
          buttonKey: keyOf(key),
        );
      }
      return _KeySpec(
        measure(label),
        _RepeatableKeyListener(
          enabled: !readOnly,
          onTrigger: () => _send(key),
          builder: (_, onPressed) => button(
            label,
            tooltip ?? label,
            onPressed,
            // 长按连发键禁止长按弹出 Tooltip 气球遮挡操作区（悬停提示不受影响）。
            tooltipTriggerMode: TooltipTriggerMode.manual,
            buttonKey: keyOf(key),
          ).child,
        ),
      );
    }

    // Arrows are drawn with a heavy stroke: font arrow glyphs are hairlines.
    final arrowSize = scaler.scale(textStyle.fontSize ?? 14) * 1.3;
    _KeySpec arrow(AxisDirection direction, TerminalKey key, String name) =>
        _KeySpec(
          measure('←'),
          _RepeatableKeyListener(
            enabled: !readOnly,
            onTrigger: () => _send(key),
            builder: (_, onPressed) => Tooltip(
              message: name,
              triggerMode: TooltipTriggerMode.manual,
              child: TextButton(
                key:
                    keyOf(key) ??
                    ValueKey('terminal-keybar-arrow-${direction.name}'),
                style: buttonStyle,
                onPressed: onPressed,
                child: Semantics(
                  label: name,
                  child: wrapKeycap(
                    Builder(
                      builder: (context) => CustomPaint(
                        size: Size.square(arrowSize),
                        painter: _ArrowPainter(
                          direction,
                          DefaultTextStyle.of(context).style.color ??
                              theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    enabled: !readOnly,
                  ),
                ),
              ),
            ),
          ),
        );

    _KeySpec modifier(
      KeybarModifier modifier,
      String label,
      String guidance,
      String lockAction,
    ) {
      final latch = latches[modifier];
      final scheme = theme.colorScheme;
      final (background, foreground) = switch (latch) {
        KeybarLatch.off => (null, null),
        KeybarLatch.armed => (
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
        ),
        KeybarLatch.locked => (scheme.primary, scheme.onPrimary),
      };
      final enabled = !readOnly;
      final active = latch != KeybarLatch.off;
      return _KeySpec(
        // Reserve the lock icon so locking never reflows the rows.
        measure(label, extra: _lockIconSize + _lockIconGap),
        Tooltip(
          message: guidance,
          child: TextButton(
            key: keyOf(modifier),
            style: iosPhone
                ? buttonStyle
                : buttonStyle.copyWith(
                    backgroundColor: background == null
                        ? null
                        : WidgetStatePropertyAll(background),
                    foregroundColor: foreground == null
                        ? null
                        : WidgetStatePropertyAll(foreground),
                  ),
            onPressed: enabled ? () => _tapModifier(modifier) : null,
            child: Semantics(
              toggled: active,
              value: switch (latch) {
                KeybarLatch.off => l10n.keybarModifierOff,
                KeybarLatch.armed => l10n.keybarModifierArmed,
                KeybarLatch.locked => l10n.keybarModifierLocked,
              },
              customSemanticsActions: enabled && latch != KeybarLatch.locked
                  ? {
                      CustomSemanticsAction(label: lockAction): () =>
                          _lockModifier(modifier),
                    }
                  : null,
              child: wrapKeycap(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _label(
                      label,
                      // Armed is underlined, locked shows a lock: not color only.
                      decoration: latch == KeybarLatch.armed
                          ? TextDecoration.underline
                          : null,
                    ),
                    if (latch == KeybarLatch.locked) ...[
                      const SizedBox(width: _lockIconGap),
                      Icon(
                        iosPhone ? IosIcons.lock : Icons.lock,
                        key: ValueKey('terminal-keybar-lock-${modifier.name}'),
                        size: _lockIconSize,
                      ),
                    ],
                  ],
                ),
                active: active,
                enabled: enabled,
              ),
            ),
          ),
        ),
      );
    }

    _KeySpec iconButton({
      required Key key,
      required String label,
      required IconData icon,
      required double iconSize,
      required VoidCallback? onPressed,
      bool? selected,
      String? value,
    }) => _KeySpec(
      kMinInteractiveDimension,
      Tooltip(
        message: label,
        child: TextButton(
          key: key,
          style: selectedStyle(selected ?? false),
          onPressed: onPressed,
          child: Semantics(
            // Icon-only: the tooltip alone is not the accessible name.
            label: label,
            value: value,
            toggled: selected,
            child: wrapKeycap(
              Icon(icon, size: iconSize),
              active: selected ?? false,
              enabled: onPressed != null,
            ),
          ),
        ),
      ),
    );

    String modifierLabel(KeybarModifier modifier) => switch (modifier) {
      KeybarModifier.ctrl => 'Ctrl',
      KeybarModifier.alt => 'Alt',
      KeybarModifier.shift => 'Shift',
      KeybarModifier.meta => 'Win',
    };

    final hasMeta = latches.modifiers.contains(KeybarModifier.meta);
    final pinned = _preferences.pinned;
    final expanded = _expanded || pinned;
    final primaryKeys = <_KeySpec>[
      key('Esc', TerminalKey.escape),
      for (final m in latches.modifiers)
        modifier(
          m,
          modifierLabel(m),
          switch (m) {
            KeybarModifier.ctrl => l10n.keybarCtrlGuidance,
            KeybarModifier.alt => l10n.keybarAltGuidance,
            KeybarModifier.shift => l10n.keybarShiftGuidance,
            KeybarModifier.meta => l10n.keybarWinGuidance,
          },
          switch (m) {
            KeybarModifier.ctrl => l10n.lockControlModifier,
            KeybarModifier.alt => l10n.lockAltModifier,
            KeybarModifier.shift => l10n.lockShiftModifier,
            KeybarModifier.meta => l10n.keybarLockWinModifier,
          },
        ),
      key('Tab', TerminalKey.tab),
      arrow(AxisDirection.left, TerminalKey.arrowLeft, l10n.leftArrow),
      arrow(AxisDirection.up, TerminalKey.arrowUp, l10n.upArrow),
      arrow(AxisDirection.down, TerminalKey.arrowDown, l10n.downArrow),
      arrow(AxisDirection.right, TerminalKey.arrowRight, l10n.rightArrow),
      if (widget.onPaste != null)
        button(l10n.keybarPaste, l10n.pasteClipboard, readOnly ? null : _paste),
      button(
        l10n.keybarReset,
        hasMeta ? l10n.keybarReleaseModifiersWithWin : l10n.releaseModifiers,
        latches.anyActive
            ? () {
                if (iosPhone) AppleHaptics.light(context);
                latches.releaseAll();
                _focusTarget();
              }
            : null,
      ),
    ];
    final moreLabel = expanded ? l10n.keybarLess : l10n.keybarMore;
    final more = button(
      moreLabel,
      l10n.moreTerminalKeys,
      () => _toggleExpanded(expanded),
    );
    final keyboardLabel = _shown
        ? l10n.keybarHideKeyboard
        : l10n.keybarShowKeyboard;
    final leading = [
      for (final action in widget.leading)
        iconButton(
          key: action.key,
          label: action.label,
          icon: action.icon,
          iconSize: _keyboardIconSize,
          onPressed: action.onPressed,
          value: action.value,
        ),
    ];
    final trailing = <_KeySpec>[
      if (widget.onToggleKeyboard != null)
        iconButton(
          key: const ValueKey('terminal-keybar-keyboard'),
          label: keyboardLabel,
          icon: iosPhone
              ? (_shown ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded)
              : (_shown ? Icons.keyboard_hide : Icons.keyboard),
          iconSize: _keyboardIconSize,
          onPressed: readOnly ? null : _toggleKeyboard,
        ),
      // Same width for More and Less so toggling never reflows the rows.
      _KeySpec(
        math.max(measure(l10n.keybarMore), measure(l10n.keybarLess)),
        more.child,
      ),
      if (expanded)
        iconButton(
          key: const ValueKey('terminal-keybar-pin'),
          label: l10n.keybarPinExpanded,
          icon: iosPhone
              ? (pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined)
              : (pinned ? Icons.push_pin : Icons.push_pin_outlined),
          iconSize: _pinIconSize,
          onPressed: _togglePinned,
          selected: pinned,
        ),
      if (widget.trailing case final control?)
        _KeySpec(kMinInteractiveDimension, Center(child: control)),
    ];
    final textScale = widget.textScale;
    final keys = <_KeySpec>[
      ...primaryKeys,
      if (expanded) ...[
        if (textScale != null)
          button(
            l10n.keybarResetTextSize,
            l10n.resetTerminalTextScale,
            textScale.value == 1.0
                ? null
                : () {
                    textScale.value = 1.0;
                    _focusTarget();
                  },
          ),
        key('Home', TerminalKey.home),
        key('End', TerminalKey.end),
        key('PgUp', TerminalKey.pageUp),
        key('PgDn', TerminalKey.pageDown),
        key('Ins', TerminalKey.insert),
        key('Del', TerminalKey.delete, null, true),
        key('⌫', TerminalKey.backspace, 'Backspace', true),
        key('Enter', TerminalKey.enter),
        for (var index = 0; index < 12; index++)
          key(
            'F${index + 1}',
            TerminalKey.values[TerminalKey.f1.index + index],
          ),
      ],
    ];

    // Keep at least two key rows of content and give the bar at most half
    // of the pane, so short, split and IME-shrunk panes stay usable.
    final rawPane =
        widget.availablePaneHeight ?? MediaQuery.sizeOf(context).height;
    final pane = iosPhone
        ? math.max(rowExtent, rawPane - _iosBottomSafePad(context))
        : rawPane;
    var maxRows = expanded
        ? math.max(
            1,
            math.min(
              ((pane - 2 * rowExtent) / rowExtent).floor(),
              (pane / 2 / rowExtent).floor(),
            ),
          )
        : 1;
    if (widget.maxRows case final cap?) {
      maxRows = math.max(1, math.min(cap, maxRows));
    }
    final fixedWidth = [
      ...leading,
      ...trailing,
    ].fold(0.0, (sum, spec) => sum + spec.width);
    // Very narrow panes cannot spare a fixed area; scroll it instead.
    final fixed = width >= fixedWidth + kMinInteractiveDimension;
    final flow = fixed ? keys : [...leading, ...keys, ...trailing];
    final firstWidth = fixed ? width - fixedWidth : width;
    final widths = [for (final spec in flow) spec.width];
    final spread = _packRows(widths, firstWidth, width, maxRows);
    final starts =
        spread ?? _scrollRows(widths, math.min(maxRows, flow.length));
    final rows = <Widget>[];
    for (var row = 0; row < starts.length; row++) {
      final end = row + 1 < starts.length ? starts[row + 1] : flow.length;
      final specs = flow.sublist(starts[row], end);
      Widget content = spread != null
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final spec in specs)
                  Expanded(
                    // Spread every key by its natural width; never below it.
                    flex: (spec.width * 16).round(),
                    child: spec.child,
                  ),
              ],
            )
          : _maybeHorizontalEdgeFade(
              enabled: iosPhone,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (spec, width) in _wholeKeys(
                      specs,
                      row == 0 && fixed ? firstWidth : width,
                    ))
                      SizedBox(width: width, child: spec.child),
                  ],
                ),
              ),
            );
      if (row == 0 && fixed) {
        content = Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final spec in leading)
              SizedBox(width: spec.width, child: spec.child),
            Expanded(child: content),
            for (final spec in trailing)
              SizedBox(width: spec.width, child: spec.child),
          ],
        );
      }
      rows.add(SizedBox(height: rowExtent, child: content));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }

  /// The widths of a scrolled row, stretched so that the keys in sight at
  /// its start fill [extent] exactly: none of them is cut in half.
  static Iterable<(_KeySpec, double)> _wholeKeys(
    List<_KeySpec> specs,
    double extent,
  ) {
    var shown = 0.0;
    for (final spec in specs) {
      if (shown + spec.width > extent) break;
      shown += spec.width;
    }
    final stretch = shown > 0 ? extent / shown : 1.0;
    return [for (final spec in specs) (spec, spec.width * stretch)];
  }

  static Widget _maybeHorizontalEdgeFade({
    required bool enabled,
    required Widget child,
  }) {
    if (!enabled) return child;
    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;
        if (!totalWidth.isFinite || totalWidth <= 32) return child;
        final stop = (12.0 / totalWidth).clamp(0.01, 0.15);
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            colors: const [
              Color(0x00FFFFFF),
              Color(0xFFFFFFFF),
              Color(0xFFFFFFFF),
              Color(0x00FFFFFF),
            ],
            stops: [0.0, stop, 1.0 - stop, 1.0],
          ).createShader(rect),
          child: child,
        );
      },
    );
  }

  static Widget _label(String text, {TextDecoration? decoration}) => FittedBox(
    // Only shrinks if measurement and painting disagree; targets keep size.
    fit: BoxFit.scaleDown,
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      style: decoration == null ? null : TextStyle(decoration: decoration),
    ),
  );
}

/// 长按连发监听器：面向移动端运维方向键（← ↑ ↓ →）与退格/删除键（⌫ / Del）。
///
/// 使用被动 [Listener] 而不抢占手势竞技场，并与内部按钮的 `onPressed` 协同去重：
/// - 短按（< 380ms）由内部按钮正常触发 1 次；
/// - 按住静止超过 380ms 后以 55ms 步进连续触发 [onTrigger]，松手时抑制内部按钮的
///   抬起点击回调，彻底消除长按松手后“多移动一格 / 多删一字符”的卡顿误操作；
/// - 一旦手指滑出（横向滚动键栏超过 12px）、抬起、取消、禁用或组件销毁立即撤除定时器，绝不卡键。
class _RepeatableKeyListener extends StatefulWidget {
  const _RepeatableKeyListener({
    required this.enabled,
    required this.onTrigger,
    required this.builder,
  });

  final bool enabled;
  final VoidCallback onTrigger;
  final Widget Function(BuildContext context, VoidCallback? onPressed) builder;

  @override
  State<_RepeatableKeyListener> createState() => _RepeatableKeyListenerState();
}

class _RepeatableKeyListenerState extends State<_RepeatableKeyListener> {
  static const _initialDelay = Duration(milliseconds: 380);
  static const _repeatInterval = Duration(milliseconds: 55);
  static const _cancelSlopSquared = 12.0 * 12.0;

  Timer? _delayTimer;
  Timer? _repeatTimer;
  int? _activePointer;
  Offset? _downPosition;
  bool _didRepeat = false;
  bool _suppressNextTap = false;

  void _cancel({bool keepTapSuppression = false}) {
    final repeated = _didRepeat;
    _delayTimer?.cancel();
    _delayTimer = null;
    _repeatTimer?.cancel();
    _repeatTimer = null;
    _activePointer = null;
    _downPosition = null;
    _didRepeat = false;
    if (keepTapSuppression && repeated) {
      _suppressNextTap = true;
      // 若手势最终未触发按钮 onPressed（如手指滑出区域外抬起），在当前事件轮结束后自动复位，
      // 防止吞掉用户的下一次正常单击。
      scheduleMicrotask(() {
        if (mounted) _suppressNextTap = false;
      });
    } else if (!keepTapSuppression) {
      _suppressNextTap = false;
    }
  }

  void _start(PointerDownEvent event) {
    if (!widget.enabled) return;
    _cancel();
    _activePointer = event.pointer;
    _downPosition = event.position;
    _delayTimer = Timer(_initialDelay, () {
      _delayTimer = null;
      if (!mounted || !widget.enabled) return;
      _didRepeat = true;
      widget.onTrigger();
      _repeatTimer = Timer.periodic(_repeatInterval, (_) {
        if (!mounted || !widget.enabled) {
          _cancel();
          return;
        }
        widget.onTrigger();
      });
    });
  }

  void _handlePressed() {
    if (!widget.enabled) return;
    if (_suppressNextTap) {
      _suppressNextTap = false;
      return;
    }
    widget.onTrigger();
  }

  @override
  void didUpdateWidget(covariant _RepeatableKeyListener oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _cancel();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _start,
    onPointerMove: (event) {
      if (event.pointer != _activePointer || _downPosition == null) return;
      if ((event.position - _downPosition!).distanceSquared >
          _cancelSlopSquared) {
        _cancel(keepTapSuppression: true);
      }
    },
    onPointerUp: (event) {
      if (event.pointer == _activePointer) {
        _cancel(keepTapSuppression: true);
      }
    },
    onPointerCancel: (event) {
      if (event.pointer == _activePointer) _cancel();
    },
    child: widget.builder(context, widget.enabled ? _handlePressed : null),
  );
}

/// A thick arrow (shaft and open head) pointing in [direction].
class _ArrowPainter extends CustomPainter {
  const _ArrowPainter(this.direction, this.color);

  final AxisDirection direction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final extent = size.shortestSide;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2, extent * 0.15)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(switch (direction) {
      AxisDirection.up => 0,
      AxisDirection.right => math.pi / 2,
      AxisDirection.down => math.pi,
      AxisDirection.left => -math.pi / 2,
    });
    final half = extent * 0.38;
    final head = extent * 0.3;
    canvas.drawLine(Offset(0, half), Offset(0, -half), paint);
    canvas.drawPath(
      Path()
        ..moveTo(-head, -half + head)
        ..lineTo(0, -half)
        ..lineTo(head, -half + head),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ArrowPainter oldDelegate) =>
      oldDelegate.direction != direction || oldDelegate.color != color;
}

@immutable
class _KeySpec {
  const _KeySpec(this.width, this.child);

  final double width;
  final Widget child;
}

/// Greedy line breaking of [widths] into at most [maxRows] rows, the first of
/// [firstWidth] and the others of [rowWidth], balanced so rows are similarly
/// full. Returns the first index of every row, or null when the keys only fit
/// with horizontal scrolling.
List<int>? _packRows(
  List<double> widths,
  double firstWidth,
  double rowWidth,
  int maxRows,
) {
  const epsilon = 0.01;
  List<int>? greedy(double scale, int limit) {
    final starts = <int>[0];
    var capacity = firstWidth * scale;
    var used = 0.0;
    for (var index = 0; index < widths.length; index++) {
      final width = widths[index];
      if (used > 0 && used + width > capacity + epsilon) {
        if (starts.length == limit) return null;
        starts.add(index);
        capacity = rowWidth * scale;
        used = 0;
      }
      if (width > capacity + epsilon) return null;
      used += width;
    }
    return starts;
  }

  final fit = greedy(1, maxRows);
  if (fit == null || fit.length == 1) return fit;
  var best = fit;
  var low = 0.0;
  var high = 1.0;
  for (var step = 0; step < 16; step++) {
    final middle = (low + high) / 2;
    final candidate = greedy(middle, fit.length);
    if (candidate != null) {
      best = candidate;
      high = middle;
    } else {
      low = middle;
    }
  }
  return best;
}

/// Splits [widths] into [rows] horizontally scrollable rows of similar width.
List<int> _scrollRows(List<double> widths, int rows) {
  if (rows <= 1 || widths.isEmpty) return const [0];
  final total = widths.fold(0.0, (sum, width) => sum + width);
  final target = total / rows;
  final starts = <int>[0];
  var before = 0.0;
  for (var index = 0; index < widths.length; index++) {
    final row = math.min(
      rows - 1,
      ((before + widths[index] / 2) / target).floor(),
    );
    if (row >= starts.length && index > starts.last) starts.add(index);
    before += widths[index];
  }
  return starts;
}
