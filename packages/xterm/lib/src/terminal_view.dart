import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:xterm/src/core/buffer/cell_offset.dart';

import 'package:xterm/src/core/input/keys.dart';
import 'package:xterm/src/terminal.dart';
import 'package:xterm/src/ui/browser_paste.dart';
import 'package:xterm/src/ui/controller.dart';
import 'package:xterm/src/ui/cursor_type.dart';
import 'package:xterm/src/ui/custom_text_edit.dart';
import 'package:xterm/src/ui/foreground_decorator.dart';
import 'package:xterm/src/ui/gesture/gesture_handler.dart';
import 'package:xterm/src/ui/input_map.dart';
import 'package:xterm/src/ui/keyboard_listener.dart';
import 'package:xterm/src/ui/keyboard_visibility.dart';
import 'package:xterm/src/ui/render.dart';
import 'package:xterm/src/ui/scroll_handler.dart';
import 'package:xterm/src/ui/shortcut/actions.dart';
import 'package:xterm/src/ui/shortcut/shortcuts.dart';
import 'package:xterm/src/ui/terminal_text_style.dart';
import 'package:xterm/src/ui/terminal_theme.dart';
import 'package:xterm/src/ui/themes.dart';
import 'package:xterm/src/ui/touch_selection.dart';

class TerminalView extends StatefulWidget {
  const TerminalView(
    this.terminal, {
    super.key,
    this.controller,
    this.theme = TerminalThemes.defaultTheme,
    this.textStyle = const TerminalStyle(),
    this.textScaler,
    this.padding,
    this.scrollController,
    this.autoResize = true,
    this.backgroundOpacity = 1,
    this.focusNode,
    this.autofocus = false,
    this.onTapUp,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.mouseCursor = SystemMouseCursors.text,
    this.keyboardType = TextInputType.emailAddress,
    this.keyboardAppearance = Brightness.dark,
    this.cursorType = TerminalCursorType.block,
    this.alwaysShowCursor = false,
    this.deleteDetection,
    this.shortcuts,
    this.onKeyEvent,
    this.readOnly = false,
    this.hardwareKeyboardOnly = false,
    this.showKeyboardOnTap = true,
    this.simulateScroll = true,
    this.foregroundDecorator,
    this.onBeforePaste,
    this.onLinkTap,
  });

  /// The underlying terminal that this widget renders.
  final Terminal terminal;

  final TerminalController? controller;

  /// The theme to use for this terminal.
  final TerminalTheme theme;

  /// The style to use for painting characters.
  final TerminalStyle textStyle;

  final TextScaler? textScaler;

  /// Padding around the inner [Scrollable] widget.
  final EdgeInsets? padding;

  /// Scroll controller for the inner [Scrollable] widget.
  final ScrollController? scrollController;

  /// Should this widget automatically notify the underlying terminal when its
  /// size changes. [true] by default.
  final bool autoResize;

  /// Opacity of the terminal background. Set to 0 to make the terminal
  /// background transparent.
  final double backgroundOpacity;

  /// An optional focus node to use as the focus node for this widget.
  final FocusNode? focusNode;

  /// True if this widget will be selected as the initial focus when no other
  /// node in its scope is currently focused.
  final bool autofocus;

  /// Callback for when the user taps on the terminal.
  final void Function(TapUpDetails, CellOffset)? onTapUp;

  /// Function called when the user taps on the terminal with a secondary
  /// button.
  final void Function(TapDownDetails, CellOffset)? onSecondaryTapDown;

  /// Function called when the user stops holding down a secondary button.
  final void Function(TapUpDetails, CellOffset)? onSecondaryTapUp;

  /// The mouse cursor for mouse pointers that are hovering over the terminal.
  /// [SystemMouseCursors.text] by default.
  final MouseCursor mouseCursor;

  /// The type of information for which to optimize the text input control.
  /// [TextInputType.emailAddress] by default.
  final TextInputType keyboardType;

  /// The appearance of the keyboard. [Brightness.dark] by default.
  ///
  /// This setting is only honored on iOS devices.
  final Brightness keyboardAppearance;

  /// The type of cursor to use. [TerminalCursorType.block] by default.
  final TerminalCursorType cursorType;

  /// Whether to always show the cursor. This is useful for debugging.
  /// [false] by default.
  final bool alwaysShowCursor;

  /// Workaround to detect delete key for platforms and IMEs that do not
  /// emit hardware delete events. Automatically enabled on native iOS and
  /// Android when omitted (`null`).
  final bool? deleteDetection;

  /// Shortcuts for this terminal. This has higher priority than input handler
  /// of the terminal If not provided, [defaultTerminalShortcuts] will be used.
  final Map<ShortcutActivator, Intent>? shortcuts;

  /// Keyboard event handler of the terminal. This has higher priority than
  /// [shortcuts] and input handler of the terminal.
  final FocusOnKeyEventCallback? onKeyEvent;

  /// True if no input should send to the terminal.
  final bool readOnly;

  /// True if only hardware keyboard events should be used as input. This will
  /// also prevent any on-screen keyboard to be shown.
  final bool hardwareKeyboardOnly;

  /// Whether a primary tap on the terminal shows the software keyboard. When
  /// false, a tap only focuses the terminal (hardware keys and IME commits
  /// still arrive) and the keyboard opens through
  /// [TerminalViewState.requestKeyboard], for example from an explicit
  /// keyboard button. [true] by default.
  final bool showKeyboardOnTap;

  /// If true, when the terminal is in alternate buffer (for example running
  /// vim, man, etc), if the application does not declare that it can handle
  /// scrolling, the terminal will simulate scrolling by sending up/down arrow
  /// keys to the application. This is standard behavior for most terminal
  /// emulators. True by default.
  final bool simulateScroll;

  /// Display-only recoloring of plain (default-colored) text, for example
  /// keyword highlighting. The terminal buffer is not changed. Null (the
  /// default) paints the buffer as is.
  final TerminalForegroundDecorator? foregroundDecorator;

  /// 在通过快捷键或触控菜单向终端粘贴前的可选异步确认拦截器；返回 `null` 取消粘贴。
  final TerminalPasteInterceptor? onBeforePaste;

  /// Enables recognition of visible web URLs and reports a primary tap on one.
  final void Function(BuildContext, Uri)? onLinkTap;

  @override
  State<TerminalView> createState() => TerminalViewState();
}

class TerminalViewState extends State<TerminalView> {
  late FocusNode _focusNode;

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  late final ShortcutManager _shortcutManager;

  final _customTextEditKey = GlobalKey<CustomTextEditState>();

  final _scrollableKey = GlobalKey<ScrollableState>();

  final _viewportKey = GlobalKey();

  final _touchSelectionKey = GlobalKey<TerminalTouchSelectionState>();

  String? _composingText;
  Uri? _pressedLink;

  late TerminalController _controller;

  late ScrollController _scrollController;

  ScrollPosition? get scrollPosition => _scrollableKey.currentState?.position;

  RenderTerminal get renderTerminal =>
      _viewportKey.currentContext!.findRenderObject() as RenderTerminal;

  /// Touch selection chrome (magnifier, context preview, Copy/Paste toolbar)
  /// of this view, or null before the first build.
  TerminalTouchSelectionState? get touchSelection =>
      _touchSelectionKey.currentState;

  @override
  void initState() {
    _focusNode = widget.focusNode ?? FocusNode();
    _focusNode.addListener(_onFocusChange);
    _controller = widget.controller ?? TerminalController();
    _scrollController = widget.scrollController ?? ScrollController();
    _shortcutManager = ShortcutManager(
      shortcuts: widget.shortcuts ?? defaultTerminalShortcuts,
    );
    super.initState();
    _onFocusChange();
  }

  /// The focused terminal takes the text the browser would insert into the
  /// Web text input itself (see browser_paste_web.dart).
  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      claimBrowserPaste(this, _takeBrowserPaste);
    } else {
      releaseBrowserPaste(this);
    }
  }

  bool _takeBrowserPaste(String text) {
    if (widget.readOnly) return false;
    _pasteText(text);
    return true;
  }

  @override
  void didUpdateWidget(TerminalView oldWidget) {
    if (oldWidget.focusNode != widget.focusNode) {
      _focusNode.removeListener(_onFocusChange);
      if (oldWidget.focusNode == null) {
        _focusNode.dispose();
      }
      _focusNode = widget.focusNode ?? FocusNode();
      _focusNode.addListener(_onFocusChange);
      _onFocusChange();
    }
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller == null) {
        _controller.dispose();
      }
      _controller = widget.controller ?? TerminalController();
    }
    if (oldWidget.scrollController != widget.scrollController) {
      if (oldWidget.scrollController == null) {
        _scrollController.dispose();
      }
      _scrollController = widget.scrollController ?? ScrollController();
    }
    _shortcutManager.shortcuts = widget.shortcuts ?? defaultTerminalShortcuts;
    super.didUpdateWidget(oldWidget);
  }

  @override
  void dispose() {
    releaseBrowserPaste(this);
    _focusNode.removeListener(_onFocusChange);
    if (widget.focusNode == null) {
      _focusNode.dispose();
    }
    if (widget.controller == null) {
      _controller.dispose();
    }
    if (widget.scrollController == null) {
      _scrollController.dispose();
    }
    _shortcutManager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget child = Scrollable(
      key: _scrollableKey,
      controller: _scrollController,
      viewportBuilder: (context, offset) {
        return _TerminalView(
          key: _viewportKey,
          terminal: widget.terminal,
          controller: _controller,
          offset: offset,
          padding: MediaQuery.of(context).padding,
          autoResize: widget.autoResize,
          textStyle: widget.textStyle,
          textScaler: widget.textScaler ?? MediaQuery.textScalerOf(context),
          theme: widget.theme,
          focusNode: _focusNode,
          cursorType: widget.cursorType,
          alwaysShowCursor: widget.alwaysShowCursor,
          onEditableRect: _onEditableRect,
          composingText: _composingText,
          foregroundDecorator: widget.foregroundDecorator,
          linksEnabled: widget.onLinkTap != null,
          readOnly: widget.readOnly,
        );
      },
    );

    child = TerminalScrollGestureHandler(
      terminal: widget.terminal,
      simulateScroll: widget.simulateScroll,
      readOnly: widget.readOnly,
      getCellOffset: (offset) => renderTerminal.getCellOffset(offset),
      getLineHeight: () => renderTerminal.lineHeight,
      child: child,
    );

    if (!widget.hardwareKeyboardOnly) {
      final effectiveDeleteDetection =
          widget.deleteDetection ??
          (!kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.iOS ||
                  defaultTargetPlatform == TargetPlatform.android));
      child = CustomTextEdit(
        key: _customTextEditKey,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        inputType: widget.keyboardType,
        keyboardAppearance: widget.keyboardAppearance,
        deleteDetection: effectiveDeleteDetection,
        onInsert: _onInsert,
        onDelete: () {
          _scrollToBottom();
          // Allow client soft-modifier handlers (e.g. TerminalKeybar Ctrl/Alt)
          // to intercept soft-keyboard Backspace first.
          final syntheticBackspace = const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.backspace,
            logicalKey: LogicalKeyboardKey.backspace,
            timeStamp: Duration.zero,
          );
          final override = widget.onKeyEvent?.call(
            _focusNode,
            syntheticBackspace,
          );
          if (override == KeyEventResult.handled) {
            return;
          }
          widget.terminal.keyInput(TerminalKey.backspace);
        },
        onComposing: _onComposing,
        onAction: (action) {
          _scrollToBottom();
          // Browser TextInput clients report Enter with the configured
          // newline action; terminal Enter must be forwarded as a key event.
          if (action == TextInputAction.done ||
              action == TextInputAction.newline) {
            widget.terminal.keyInput(TerminalKey.enter);
          }
        },
        onKeyEvent: _handleKeyEvent,
        readOnly: widget.readOnly,
        child: child,
      );
    } else if (!widget.readOnly) {
      // Only listen for key input from a hardware keyboard.
      child = CustomKeyboardListener(
        child: child,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        onInsert: _onInsert,
        onComposing: _onComposing,
        onKeyEvent: _handleKeyEvent,
      );
    }

    child = TerminalActions(
      terminal: widget.terminal,
      controller: _controller,
      readOnly: widget.readOnly,
      onBeforePaste: widget.onBeforePaste,
      child: child,
    );

    // Android delivers metrics for keyboards owned by other windows.
    // Follow the cursor when our input is requested or used.
    if (!_android) {
      child = KeyboardVisibilty(onKeyboardShow: _onKeyboardShow, child: child);
    }

    child = TerminalGestureHandler(
      terminalView: this,
      terminalController: _controller,
      onSingleTapUp: _onTapUp,
      onTapDown: _onTapDown,
      onSecondaryTapDown: widget.onSecondaryTapDown != null
          ? _onSecondaryTapDown
          : null,
      onSecondaryTapUp: widget.onSecondaryTapUp != null
          ? _onSecondaryTapUp
          : null,
      readOnly: widget.readOnly,
      child: child,
    );

    child = TerminalTouchSelection(
      key: _touchSelectionKey,
      terminal: widget.terminal,
      controller: _controller,
      focusNode: _focusNode,
      scrollController: _scrollController,
      renderTerminal: () =>
          _viewportKey.currentContext?.findRenderObject() as RenderTerminal?,
      textStyle: widget.textStyle,
      readOnly: widget.readOnly,
      onPaste: _pasteText,
      onSelectAll: () =>
          invoke(const SelectAllTextIntent(SelectionChangedCause.toolbar)),
      child: child,
    );

    child = MouseRegion(cursor: widget.mouseCursor, child: child);

    child = Container(
      color: widget.theme.background.withOpacity(widget.backgroundOpacity),
      padding: widget.padding,
      child: child,
    );

    return child;
  }

  /// The selection of this view, the given controller or its own.
  TerminalController get controller => _controller;

  /// Runs [intent] (copy, paste, select all) as its shortcut would, for menus.
  void invoke(Intent intent) {
    final inner = _viewportKey.currentContext;
    if (inner != null) Actions.maybeInvoke(inner, intent);
  }

  void requestKeyboard() {
    final editor = _customTextEditKey.currentState;
    if (editor == null || widget.readOnly) return;
    editor.requestKeyboard();
    if (_android) _scrollToBottom();
  }

  void closeKeyboard() {
    _customTextEditKey.currentState?.closeKeyboard();
  }

  /// Focuses the terminal without showing the software keyboard.
  void requestFocusWithoutKeyboard() {
    final textEdit = _customTextEditKey.currentState;
    if (textEdit != null) {
      textEdit.requestFocusWithoutKeyboard();
    } else {
      _focusNode.requestFocus();
    }
  }

  Rect get cursorRect {
    return renderTerminal.cursorOffset & renderTerminal.cellSize;
  }

  Rect get globalCursorRect {
    // Through the full transform: the view may be drawn scaled.
    return MatrixUtils.transformRect(
      renderTerminal.getTransformTo(null),
      renderTerminal.cursorOffset & renderTerminal.cellSize,
    );
  }

  void _onTapUp(TapUpDetails details) {
    final pressedLink = _pressedLink;
    _pressedLink = null;
    if (pressedLink == null && widget.onTapUp == null) return;
    final render = renderTerminal;
    final position = render.globalToLocal(details.globalPosition);
    if (pressedLink != null && pressedLink == render.getLinkAt(position)) {
      widget.onLinkTap?.call(context, pressedLink);
      return;
    }
    widget.onTapUp?.call(details, render.getCellOffset(position));
  }

  void _onTapDown(TapDownDetails details) {
    _pressedLink = null;
    if (_controller.selection != null) {
      _controller.clearSelection();
      return;
    }
    if (widget.onLinkTap != null) {
      final render = renderTerminal;
      _pressedLink =
          render.getLinkAt(render.globalToLocal(details.globalPosition));
      if (_pressedLink != null) return;
    }
    if (widget.hardwareKeyboardOnly) {
      _focusNode.requestFocus();
    } else if (widget.showKeyboardOnTap) {
      requestKeyboard();
    } else {
      requestFocusWithoutKeyboard();
    }
  }

  void _onSecondaryTapDown(TapDownDetails details) {
    final offset = renderTerminal.getCellOffset(details.localPosition);
    widget.onSecondaryTapDown?.call(details, offset);
  }

  void _onSecondaryTapUp(TapUpDetails details) {
    final offset = renderTerminal.getCellOffset(details.localPosition);
    widget.onSecondaryTapUp?.call(details, offset);
  }

  /// Pastes [text] the way the paste shortcut does: through
  /// [TerminalView.onBeforePaste], then [Terminal.paste].
  void _pasteText(String text) {
    if (widget.readOnly) return;
    final interceptor = widget.onBeforePaste;
    if (interceptor == null) {
      widget.terminal.paste(text);
      _scrollToBottom();
      return;
    }
    final terminal = widget.terminal;
    unawaited(() async {
      final approved = await interceptor(context, text);
      if (!mounted ||
          widget.readOnly ||
          !identical(terminal, widget.terminal) ||
          approved == null) {
        return;
      }
      terminal.paste(approved);
      _scrollToBottom();
    }());
  }

  bool get hasInputConnection {
    return _customTextEditKey.currentState?.hasInputConnection == true;
  }

  void _onInsert(String text) {
    // A keyboard commit with a line break and text is pasted text (a phone
    // keyboard's clipboard, a text expander): typing sends Enter as a key or
    // an input action, never inside a commit. Sent as typing, the program
    // would run it line by line, and an editor would indent every line
    // again on top of the indentation the text already has.
    if (_isPastedCommit(text)) {
      _pasteText(text);
      return;
    }

    final key = charToTerminalKey(text.trim());

    // On mobile platforms there is no guarantee that virtual keyboard will
    // generate hardware key events. So we need first try to send the key
    // as a hardware key event. If it fails, then we send it as a text input.
    final consumed = key == null ? false : widget.terminal.keyInput(key);

    if (!consumed) {
      widget.terminal.textInput(text);
    }

    _scrollToBottom();
  }

  static final _lineBreaks = RegExp('[\r\n]');

  static bool _isPastedCommit(String text) =>
      text.contains(_lineBreaks) &&
      text.replaceAll(_lineBreaks, '').isNotEmpty;

  void _onComposing(String? text) {
    setState(() => _composingText = text);
  }

  KeyEventResult _handleKeyEvent(FocusNode focusNode, KeyEvent event) {
    final resultOverride = widget.onKeyEvent?.call(focusNode, event);
    if (resultOverride != null && resultOverride != KeyEventResult.ignored) {
      return resultOverride;
    }

    // ignore: invalid_use_of_protected_member
    final shortcutResult = _shortcutManager.handleKeypress(
      focusNode.context!,
      event,
    );

    if (shortcutResult != KeyEventResult.ignored) {
      return shortcutResult;
    }

    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    final key = keyToTerminalKey(event.logicalKey);

    if (key == null) {
      return KeyEventResult.ignored;
    }

    final handled = widget.terminal.keyInput(
      key,
      ctrl: HardwareKeyboard.instance.isControlPressed,
      alt: HardwareKeyboard.instance.isAltPressed,
      shift: HardwareKeyboard.instance.isShiftPressed,
    );
    if (handled) {
      _scrollToBottom();
    }

    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  void _onKeyboardShow() {
    if (!_focusNode.hasFocus || !hasInputConnection) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focusNode.hasFocus && hasInputConnection) {
        _scrollToBottom();
      }
    });
  }

  void _onEditableRect(Rect rect, Rect caretRect) {
    _customTextEditKey.currentState?.setEditableRect(rect, caretRect);
  }

  void _scrollToBottom() {
    final position = scrollPosition;
    if (position != null) {
      position.jumpTo(position.maxScrollExtent);
    }
  }
}

class _TerminalView extends LeafRenderObjectWidget {
  const _TerminalView({
    super.key,
    required this.terminal,
    required this.controller,
    required this.offset,
    required this.padding,
    required this.autoResize,
    required this.textStyle,
    required this.textScaler,
    required this.theme,
    required this.focusNode,
    required this.cursorType,
    required this.alwaysShowCursor,
    this.onEditableRect,
    this.composingText,
    this.foregroundDecorator,
    required this.linksEnabled,
    required this.readOnly,
  });

  final Terminal terminal;

  final TerminalController controller;

  final ViewportOffset offset;

  final EdgeInsets padding;

  final bool autoResize;

  final TerminalStyle textStyle;

  final TextScaler textScaler;

  final TerminalTheme theme;

  final FocusNode focusNode;

  final TerminalCursorType cursorType;

  final bool alwaysShowCursor;

  final EditableRectCallback? onEditableRect;

  final String? composingText;

  final TerminalForegroundDecorator? foregroundDecorator;
  final bool linksEnabled;
  final bool readOnly;

  @override
  RenderTerminal createRenderObject(BuildContext context) {
    return RenderTerminal(
      terminal: terminal,
      controller: controller,
      offset: offset,
      padding: padding,
      autoResize: autoResize,
      textStyle: textStyle,
      textScaler: textScaler,
      theme: theme,
      focusNode: focusNode,
      cursorType: cursorType,
      alwaysShowCursor: alwaysShowCursor,
      onEditableRect: onEditableRect,
      composingText: composingText,
      foregroundDecorator: foregroundDecorator,
      linksEnabled: linksEnabled,
      readOnly: readOnly,
    );
  }

  @override
  void updateRenderObject(BuildContext context, RenderTerminal renderObject) {
    renderObject
      ..linksEnabled = linksEnabled
      ..readOnly = readOnly
      ..terminal = terminal
      ..controller = controller
      ..offset = offset
      ..padding = padding
      ..autoResize = autoResize
      ..textStyle = textStyle
      ..textScaler = textScaler
      ..theme = theme
      ..focusNode = focusNode
      ..cursorType = cursorType
      ..alwaysShowCursor = alwaysShowCursor
      ..onEditableRect = onEditableRect
      ..composingText = composingText
      ..foregroundDecorator = foregroundDecorator;
  }
}
