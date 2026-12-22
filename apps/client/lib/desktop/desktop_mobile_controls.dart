import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart' show TerminalKey;

import '../l10n/l10n.dart';
import '../platform/window_keyboard_insets.dart';
import '../ui/app_density.dart';
import '../ui/app_motion.dart';
import '../ui/touch_keybar.dart';
import 'desktop_pan_handle.dart';

/// X11 keysyms of the keybar's soft modifiers (the left-hand keys), pressed
/// on the remote desktop while the modifier is armed or locked.
const desktopModifierKeysyms = <KeybarModifier, int>{
  KeybarModifier.ctrl: 0xffe3, // Control_L
  KeybarModifier.alt: 0xffe9, // Alt_L
  KeybarModifier.shift: 0xffe1, // Shift_L
  KeybarModifier.meta: 0xffeb, // Super_L, the Windows key
};

/// The X11 keysym a remote desktop receives for a keybar key, or null for a
/// key the keybar does not have.
int? desktopKeysymOf(TerminalKey key) => switch (key) {
  TerminalKey.escape => 0xff1b,
  TerminalKey.tab => 0xff09,
  TerminalKey.enter => 0xff0d,
  TerminalKey.backspace => 0xff08,
  TerminalKey.insert => 0xff63,
  TerminalKey.delete => 0xffff,
  TerminalKey.home => 0xff50,
  TerminalKey.end => 0xff57,
  TerminalKey.pageUp => 0xff55,
  TerminalKey.pageDown => 0xff56,
  TerminalKey.arrowLeft => 0xff51,
  TerminalKey.arrowUp => 0xff52,
  TerminalKey.arrowRight => 0xff53,
  TerminalKey.arrowDown => 0xff54,
  TerminalKey.f1 => 0xffbe,
  TerminalKey.f2 => 0xffbf,
  TerminalKey.f3 => 0xffc0,
  TerminalKey.f4 => 0xffc1,
  TerminalKey.f5 => 0xffc2,
  TerminalKey.f6 => 0xffc3,
  TerminalKey.f7 => 0xffc4,
  TerminalKey.f8 => 0xffc5,
  TerminalKey.f9 => 0xffc6,
  TerminalKey.f10 => 0xffc7,
  TerminalKey.f11 => 0xffc8,
  TerminalKey.f12 => 0xffc9,
  _ => null,
};

/// How the soft keyboard of a remote desktop delivers what is typed.
enum DesktopImeMode {
  /// The input method composes text in any language; it is sent on commit.
  composed,

  /// Every key is sent at once. Android IMEs offer only their Latin keyboard.
  direct,
}

/// A pane-local IME client. The dock always stays on an edge of the pane;
/// keyboard events go to its session, never through the SSH terminal input.
///
/// While the keyboard is open the SSH terminal's keybar ([TouchKeybar]) sits
/// above it, with the same keys, soft modifiers and preferences. Its keys
/// reach the remote desktop as X11 keysyms ([desktopKeysymOf]); a soft
/// modifier is the real key, held down remotely while it is armed or locked
/// and released after the next key ([desktopModifierKeysyms]).
class DesktopMobileControls extends StatefulWidget {
  const DesktopMobileControls({
    super.key,
    required this.focus,
    this.unicodeText = true,
    required this.onActivate,
    required this.send,
    required this.connected,
    required this.trackpad,
    required this.onTogglePointer,
    required this.onKeyboardChanged,
    required this.keybarHeight,
    this.keybarRows = 2,
    this.onKeybarHeightChanged,
    this.onPaste,
    this.panHandle,
    this.menu,
    this.sound,
  });
  final FocusNode focus;

  /// RDP needs Unicode text packets for uppercase/punctuation without Shift.
  /// VNC uses its standard Latin-1 keysyms; Unicode keysyms start above 255.
  final bool unicodeText;
  final VoidCallback onActivate;
  final void Function(List<Object>) send;
  final bool connected, trackpad;
  final VoidCallback onTogglePointer;
  final ValueChanged<bool> onKeyboardChanged;

  /// Height of the open keybar, as last reported to [onKeybarHeightChanged].
  final double keybarHeight;

  /// At most this many rows of keys; the rest scroll sideways.
  final int keybarRows;
  final ValueChanged<double>? onKeybarHeightChanged;

  /// The keybar's Paste key.
  final Future<void> Function()? onPaste;
  final Widget? panHandle;
  final Widget? menu;

  /// The mute button, while the session has sound controls.
  final Widget? sound;
  @override
  State<DesktopMobileControls> createState() => DesktopMobileControlsState();
}

class DesktopMobileControlsState extends State<DesktopMobileControls>
    with TextInputClient, WidgetsBindingObserver {
  static const _seed = TextEditingValue(
    text: '\u200b',
    selection: TextSelection.collapsed(offset: 1),
  );

  /// Chosen on the special-key bar; kept for the rest of the app run.
  static DesktopImeMode imeMode = DesktopImeMode.composed;
  TextInputConnection? _connection;
  TextEditingValue _value = _seed;

  /// Committed text that was already sent while the IME is still composing
  /// behind it. It stays in the IME's buffer until that composition ends.
  String _sent = '';

  /// The composing (preedit) text, shown locally until the IME commits it.
  String _preedit = '';
  bool _open = false, _imeSeen = false;
  Alignment _edge = Alignment.centerRight;
  Offset _anchor = const Offset(1, .3);
  ui.FlutterView? _view;
  bool _usesWindowKeyboardInsets = false;
  bool _keyboardVisible = false;
  Timer? _keyboardHide;
  bool get _android =>
      !kIsWeb && Theme.of(context).platform == TargetPlatform.android;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.of(context);
    final keyboardInsets = WindowKeyboardInsets.maybeOf(context);
    _usesWindowKeyboardInsets = keyboardInsets != null;
    _updateKeyboardVisibility(
      (keyboardInsets?.bottom ?? _view!.viewInsets.bottom) > 0,
    );
  }

  /// The keybar's soft modifiers, pressed remotely while they apply.
  late final _latches = KeybarModifierLatches(
    modifiers: const [
      KeybarModifier.ctrl,
      KeybarModifier.alt,
      KeybarModifier.shift,
      KeybarModifier.meta,
    ],
    onTransition: (modifier, active) =>
        _key(desktopModifierKeysyms[modifier]!, active),
  );

  /// The edge dock follows a drag.
  bool _dockMoving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.focus.addListener(_focusChanged);
    // Read before the keyboard first opens, so neither the key rows nor the
    // slide handle jump into place then.
    unawaited(TerminalKeybarPreferences.instance.ensureLoaded());
    unawaited(DesktopPanHandlePosition.instance.ensureLoaded());
  }

  @override
  void didUpdateWidget(DesktopMobileControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus) {
      oldWidget.focus.removeListener(_focusChanged);
      widget.focus.addListener(_focusChanged);
      releaseInput();
    }
    if (!widget.connected && oldWidget.connected) {
      final wasOpen = _open;
      releaseInput(notify: false);
      if (wasOpen)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onKeyboardChanged(false);
        });
    }
  }

  void _focusChanged() {
    if (!widget.focus.hasFocus) releaseInput();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _updateKeyboardVisibility(_keyboardVisible);
      return;
    }
    if (_android && state == AppLifecycleState.inactive) {
      // Gboard's language picker temporarily takes window focus. Keep the
      // editor attached, but release any keys held down in the remote session.
      _keyboardHide?.cancel();
      _keyboardHide = null;
      if (_open) setState(_releaseModifiers);
      return;
    }
    releaseInput();
  }

  @override
  void didChangeMetrics() {
    if (!_usesWindowKeyboardInsets) {
      _updateKeyboardVisibility((_view?.viewInsets.bottom ?? 0) > 0);
    }
  }

  void _updateKeyboardVisibility(bool visible) {
    _keyboardVisible = visible;
    if (!_open) return;
    if (visible) {
      _imeSeen = true;
      _keyboardHide?.cancel();
      _keyboardHide = null;
    } else if (_imeSeen &&
        _keyboardHide == null &&
        (!_android ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.inactive)) {
      // An Android IME can briefly report zero insets while restarting.
      // Back still dismisses the dock when the IME stays hidden.
      _keyboardHide = Timer(
        _android ? const Duration(milliseconds: 750) : Duration.zero,
        () {
          _keyboardHide = null;
          if (mounted && _open) releaseInput();
        },
      );
    }
  }

  void _setOpen(bool value) {
    if (_open == value) return;
    setState(() => _open = value);
    widget.onKeyboardChanged(value);
  }

  void _toggleKeyboard() {
    if (_open) {
      releaseInput();
      return;
    }
    if (!widget.connected) return;
    widget.onActivate();
    _imeSeen = false;
    _attach();
    _setOpen(true);
  }

  /// Starts a fresh IME client for the current [imeMode]. Android has no
  /// TextInput.updateConfig, so a mode change replaces the client: the IME
  /// restarts with the new input type while its window stays up.
  void _attach() {
    _value = _seed;
    _sent = '';
    _preedit = '';
    _connection = TextInput.attach(
      this,
      TextInputConfiguration(
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
        autocorrect: false,
        // Android turns disabled suggestions into a visible-password field,
        // for which IMEs offer only their Latin keyboard: no Chinese,
        // Japanese or Korean can be composed there.
        enableSuggestions: imeMode == DesktopImeMode.composed,
        enableIMEPersonalizedLearning: false,
        viewId: View.of(context).viewId,
      ),
    );
    _connection!.setEditingState(_value);
    _connection!.show();
  }

  void _toggleImeMode() {
    setState(() {
      imeMode = imeMode == DesktopImeMode.composed
          ? DesktopImeMode.direct
          : DesktopImeMode.composed;
    });
    // An unfinished composition is dropped; nothing of it is sent.
    if (_connection != null) _attach();
  }

  void _key(int sym, bool down) {
    if (widget.connected) widget.send(['key', sym, down ? 1 : 0]);
  }

  void stroke(int sym) {
    if (!widget.connected) return;
    _key(sym, true);
    _key(sym, false);
    consumeModifiers();
  }

  /// Releases armed (not locked) soft modifiers once a key went out.
  void consumeModifiers() => _latches.consumeArmed();

  void _releaseModifiers() => _latches.releaseAll();

  /// Pastes what was just put on the remote clipboard: Ctrl+V. A soft Ctrl
  /// the keybar holds down stays held.
  void sendPasteShortcut() {
    if (!widget.connected) return;
    const control = 0xffe3, v = 0x76;
    final held = _latches.isActive(KeybarModifier.ctrl);
    if (!held) _key(control, true);
    _key(v, true);
    _key(v, false);
    if (!held) _key(control, false);
  }

  void _sendKey(TerminalKey key) {
    final sym = desktopKeysymOf(key);
    if (sym != null) stroke(sym);
  }

  Key? _keyFor(Object key) {
    final sym = switch (key) {
      final KeybarModifier modifier => desktopModifierKeysyms[modifier],
      final TerminalKey key => desktopKeysymOf(key),
      _ => null,
    };
    return sym == null ? null : ValueKey('desktop_key_$sym');
  }

  /// Also called before replacing or closing the owning DesktopSession.
  void releaseInput({bool notify = true}) {
    _releaseModifiers();
    _keyboardHide?.cancel();
    _keyboardHide = null;
    _connection?.close();
    _connection = null;
    _value = _seed;
    _sent = '';
    _preedit = '';
    _imeSeen = false;
    if (!notify) _open = false;
    if (notify && mounted) {
      if (_open) {
        _setOpen(false);
      } else {
        setState(() {});
      }
    }
  }

  @override
  TextEditingValue get currentTextEditingValue => _value;
  @override
  AutofillScope? get currentAutofillScope => null;
  @override
  void updateEditingValue(TextEditingValue value) {
    if (!_open || !widget.connected || !widget.focus.hasFocus) return;
    _value = value;
    final range = value.composing;
    // A soft modifier turns the next key into a shortcut, so text the IME
    // would keep composing is sent at once instead.
    final composing =
        range.isValid &&
        !range.isCollapsed &&
        range.end <= value.text.length &&
        !_latches.anyActive;
    // Preedit belongs to the IME. Only text in front of it is final.
    var committed = composing
        ? value.text.substring(0, range.start)
        : value.text;
    if (committed.startsWith(_seed.text)) committed = committed.substring(1);
    final before = _sent.runes.toList();
    final after = committed.replaceAll('\r\n', '\n').runes.toList();
    var kept = 0;
    while (kept < before.length &&
        kept < after.length &&
        before[kept] == after[kept]) {
      kept++;
    }
    for (var i = kept; i < before.length; i++) {
      stroke(0xff08);
    }
    for (final rune in after.skip(kept)) {
      stroke(switch (rune) {
        10 || 13 => 0xff0d,
        9 => 0xff09,
        8 => 0xff08,
        _ =>
          rune <= 255 && (!widget.unicodeText || _latches.anyActive)
              ? rune
              : 0x01000000 | rune,
      });
    }
    if (composing) {
      // Leave the IME's buffer alone: rewriting it would end the composition.
      _sent = String.fromCharCodes(after);
      _showPreedit(range.textInside(value.text).replaceAll(_seed.text, ''));
      return;
    }
    // The sentinel lets Backspace work at an empty IME.
    if (value.text.isEmpty) stroke(0xff08);
    _sent = '';
    _value = _seed;
    _connection?.setEditingState(_value);
    _showPreedit('');
  }

  void _showPreedit(String text) {
    if (_preedit != text && mounted) setState(() => _preedit = text);
  }

  @override
  void performAction(TextInputAction action) {
    if (action == TextInputAction.done) {
      releaseInput();
    } else if (action == TextInputAction.newline) {
      stroke(0xff0d);
    }
  }

  @override
  void connectionClosed() {
    _connection = null;
    releaseInput();
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}
  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}
  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void dispose() {
    releaseInput(notify: false);
    _latches.dispose();
    widget.focus.removeListener(_focusChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// What the IME is composing, just above the key bar: the remote desktop
  /// receives it only once it is committed.
  Widget _preeditBubble() {
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: Material(
            key: const ValueKey('desktop_ime_preedit'),
            color: colors.inverseSurface,
            elevation: 3,
            borderRadius: BorderRadius.circular(
              AppDensity.of(context).radiusMd,
            ),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              // Keep the end, where the user is typing, in view.
              scrollDirection: Axis.horizontal,
              reverse: true,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                _preedit,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 16,
                  color: colors.onInverseSurface,
                  decoration: TextDecoration.underline,
                  decorationColor: colors.onInverseSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The SSH terminal's keybar, sending keysyms. The input mode switch sits
  /// in front of its keys, so it is always reachable.
  Widget _keybar() {
    final l10n = context.l10n;
    final direct = imeMode == DesktopImeMode.direct;
    return _ReportHeight(
      onHeight: widget.onKeybarHeightChanged,
      child: TouchKeybar(
        key: const ValueKey('desktop_special_keybar'),
        modifiers: _latches,
        readOnly: !widget.connected,
        // Opaque: no blur over the live remote picture.
        blurBackdrop: false,
        maxRows: widget.keybarRows,
        // The bar exists only while the keyboard is open. The dock's button
        // shows and hides both, so the bar leaves its room to keys.
        keyboardShown: true,
        onKey: _sendKey,
        onPaste: widget.onPaste,
        leading: [
          TouchKeybarAction(
            key: const ValueKey('desktop_ime_mode_toggle'),
            icon: direct ? Icons.abc : Icons.translate,
            label: direct
                ? l10n.desktopImeModeUseComposed
                : l10n.desktopImeModeUseDirect,
            value: direct
                ? l10n.desktopImeModeDirect
                : l10n.desktopImeModeComposed,
            onPressed: _toggleImeMode,
          ),
        ],
        trailing: widget.panHandle,
        keyFor: _keyFor,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    descendantsAreFocusable: false,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final buttonCount =
            2 +
            (widget.sound == null ? 0 : 1) +
            (widget.menu == null ? 0 : 1);
        final side = _edge.x.abs() == 1;
        final vertical = side || constraints.maxWidth < buttonCount * 48;
        final available = Size(
          constraints.maxWidth,
          math.max(0, constraints.maxHeight - widget.keybarHeight),
        );
        final dockSize = Size(
          vertical ? 48 : buttonCount * 48.0,
          vertical ? buttonCount * 48.0 : 48,
        );
        final x = _edge.x < 0
            ? 0.0
            : _edge.x > 0
            ? math.max(0.0, available.width - dockSize.width)
            : (_anchor.dx * available.width - dockSize.width / 2).clamp(
                0.0,
                math.max(0.0, available.width - dockSize.width),
              );
        final y = _edge.y < 0
            ? 0.0
            : _edge.y > 0
            ? math.max(0.0, available.height - dockSize.height)
            : (_anchor.dy * available.height - dockSize.height / 2).clamp(
                0.0,
                math.max(0.0, available.height - dockSize.height),
              );
        final buttons = <Widget>[
          IconButton(
            key: const ValueKey('desktop_keyboard_toggle'),
            tooltip: _open
                ? context.l10n.desktopKeyboardHide
                : context.l10n.desktopKeyboardShow,
            isSelected: _open,
            onPressed: widget.connected ? _toggleKeyboard : null,
            icon: Icon(_open ? Icons.keyboard_hide : Icons.keyboard),
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          ),
          Semantics(
            value: widget.trackpad
                ? context.l10n.desktopTrackpadMode
                : context.l10n.desktopTouchMode,
            child: IconButton(
              key: const ValueKey('desktop_pointer_mode_toggle'),
              tooltip: widget.trackpad
                  ? context.l10n.desktopTouchMode
                  : context.l10n.desktopTrackpadMode,
              isSelected: widget.trackpad,
              onPressed: widget.onTogglePointer,
              icon: Icon(
                widget.trackpad
                    ? Icons.mouse_outlined
                    : Icons.touch_app_outlined,
              ),
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            ),
          ),
          if (widget.sound != null) widget.sound!,
          if (widget.menu != null)
            SizedBox(width: 48, height: 48, child: widget.menu),
        ];
        return Stack(
          children: [
            if (_open)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_preedit.isNotEmpty) _preeditBubble(),
                    _keybar(),
                  ],
                ),
              ),
            Positioned(
              left: x.toDouble(),
              top: y.toDouble(),
              child: GestureDetector(
                key: const ValueKey('desktop_edge_dock'),
                onPanStart: (_) => setState(() => _dockMoving = true),
                onPanEnd: (_) => setState(() => _dockMoving = false),
                onPanCancel: () => setState(() => _dockMoving = false),
                onPanUpdate: (details) {
                  final box = context.findRenderObject()! as RenderBox;
                  final point = box.globalToLocal(details.globalPosition);
                  setState(() {
                    _anchor = Offset(
                      (point.dx / math.max(1, available.width)).clamp(0, 1),
                      (point.dy / math.max(1, available.height)).clamp(0, 1),
                    );
                    final distances = <Alignment, double>{
                      Alignment.centerLeft: point.dx,
                      Alignment.centerRight: available.width - point.dx,
                      Alignment.topCenter: point.dy,
                      Alignment.bottomCenter: available.height - point.dy,
                    };
                    _edge = distances.entries
                        .reduce((a, b) => a.value < b.value ? a : b)
                        .key;
                  });
                },
                child: MotionPickUp(
                  active: _dockMoving,
                  child: Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh
                        .withValues(alpha: .94),
                    elevation: _dockMoving ? 6 : 3,
                    // A floating block: the block radius, no outline.
                    borderRadius: BorderRadius.circular(
                      AppDensity.of(context).radiusLg,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SizedBox(
                      width: math.min(dockSize.width, available.width),
                      height: math.min(dockSize.height, available.height),
                      child: SingleChildScrollView(
                        scrollDirection: vertical
                            ? Axis.vertical
                            : Axis.horizontal,
                        child: vertical
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                children: buttons,
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: buttons,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Tells [onHeight] the laid-out height of [child] after the frame, once per
/// change: the remote desktop lays its picture out around the keybar.
class _ReportHeight extends SingleChildRenderObjectWidget {
  const _ReportHeight({required this.onHeight, required super.child});

  final ValueChanged<double>? onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReportHeight renderObject,
  ) => renderObject.onHeight = onHeight;
}

class _RenderReportHeight extends RenderProxyBox {
  _RenderReportHeight(this.onHeight);

  ValueChanged<double>? onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    // Layout must not rebuild the ancestors; they hear of it after the frame.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached && _reported == height) onHeight?.call(height);
    });
  }
}
