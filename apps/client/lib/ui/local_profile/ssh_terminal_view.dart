import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../../domain/vault_preference.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../../terminal/keyword_highlighter.dart';
import '../../terminal/local_shell_history.dart';
import '../../terminal/terminal_search.dart';
import '../../terminal/terminal_shortcuts.dart';
import '../../terminal/terminal_tools.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../new_window.dart';
import '../paste_safety_dialog.dart';
import '../terminal_context_menu.dart';
import '../terminal_font_zoom.dart';
import '../terminal_keybar.dart';
import '../terminal_link_dialog.dart';
import '../terminal_palette.dart';
import '../terminal_tools_sidebar.dart';
import '../wallpaper.dart';
import 'terminal_session.dart';

typedef LocalTerminalPreferences = ({
  int fontSize,
  VaultTerminalThemeChoice theme,
  TerminalShortcutBindings shortcuts,
});

// A session keeps its pane across workspace rearrangements. The view owns the
// Flutter key so the transport layer does not need to import the widget.
class _PaneKey extends GlobalObjectKey<LocalSshTerminalViewState> {
  const _PaneKey(LocalTerminalSession super.value);
}

extension LocalTerminalPane on LocalTerminalSession {
  GlobalKey<LocalSshTerminalViewState> get viewKey => _PaneKey(this);
}

class LocalSshTerminalView extends StatefulWidget {
  const LocalSshTerminalView({
    required this.session,
    required this.repository,
    required this.preferences,
    required this.tools,
    required this.active,
    required this.visible,
    required this.onDisconnect,
    required this.onToolsChanged,
    super.key,
  });

  final LocalTerminalSession session;
  final LocalHostRepository repository;
  final bool active;
  final bool visible;
  final VoidCallback onDisconnect;
  final VoidCallback onToolsChanged;
  final LocalTerminalPreferences preferences;
  final TerminalToolsWorkspace tools;

  @override
  State<LocalSshTerminalView> createState() => LocalSshTerminalViewState();
}

class LocalSshTerminalViewState extends State<LocalSshTerminalView> {
  Widget? get toolsSidebar => _searchOpen ? _toolsSidebar() : null;

  /// Input focus of this pane, driven by the workspace's shared keybar.
  FocusNode get terminalFocus => _terminalFocus;

  void _updateTools(VoidCallback change) {
    setState(change);
    widget.onToolsChanged();
  }

  void toggleTools() {
    if (_searchOpen) {
      _closeSearch();
      _terminalFocus.requestFocus();
    } else {
      _openTools(TerminalToolsSection.search);
    }
  }

  Terminal get _terminal => widget.session.terminal;
  final TerminalController _terminalController = TerminalController();
  final FocusNode _terminalFocus = FocusNode(debugLabel: 'Local SSH input');
  final ScrollController _terminalScrollController = ScrollController();
  TextEditingController get _searchQuery => widget.tools.query;
  FocusNode get _searchFocusNode => widget.tools.focus;
  final List<TerminalHighlight> _searchHighlights = [];
  TerminalHighlight? _selectedSearchHighlight;
  List<TerminalSearchMatch> _searchMatches = const [];
  Timer? _searchTimer;
  int _selectedSearchMatch = -1;
  bool get _searchOpen => widget.tools.open;
  TerminalToolsSection get _toolsSection => widget.tools.section;
  TerminalSearchHistory get _searchHistory => widget.tools.history;
  late final LocalShellHistory _history;
  late final bool _restoreFocusWithoutKeyboard;
  bool _searching = false;
  bool _searchTruncated = false;
  bool _searchQueryTooLong = false;

  /// True while a refresh is owed to something the user did (a new query,
  /// stepping with no results yet, returning to this tab). Only that refresh
  /// scrolls to the selected hit: refreshes caused by new terminal output keep
  /// the hits current but leave the scroll position alone, otherwise a
  /// terminal that keeps printing would pull the view back to the selected
  /// hit every time the user scrolls away from it.
  bool _revealSearchAfterRefresh = false;

  @override
  void initState() {
    super.initState();
    _terminal.addListener(_onTerminalChanged);
    _restoreFocusWithoutKeyboard =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        widget.session.sshViewShown;
    if (widget.active) widget.session.sshViewShown = true;
    _history = LocalShellHistory(
      repository: widget.repository,
      hostId: widget.session.host.id,
      terminalId: widget.session.id,
    );
    _terminal.onPrivateOSC = _history.accept;
    unawaited(_history.load());
    // The workspace builds its shared keybar from this mounted state.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onToolsChanged();
      if (widget.active && _searchOpen && _searchQuery.text.isNotEmpty) {
        _searchAndReveal();
      }
      if (widget.active && !_searchOpen && _restoreFocusWithoutKeyboard) {
        _focusActiveTerminal();
      }
    });
  }

  @override
  void didUpdateWidget(covariant LocalSshTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _terminalFocus.unfocus();
      if (oldWidget.active) {
        _searchTimer?.cancel();
        _searchTimer = null;
        _clearSearchHighlights();
        _searchMatches = const [];
        _selectedSearchMatch = -1;
        _revealSearchAfterRefresh = false;
      }
    }
    if (widget.active && !oldWidget.active) {
      widget.session.sshViewShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        if (_searchOpen) _searchAndReveal();

        _focusActiveTerminal();
      });
    }
  }

  void _focusActiveTerminal() {
    final view = terminalTouchKeyboardOnDemand
        ? _terminalFocus.context?.findAncestorStateOfType<TerminalViewState>()
        : null;
    if (view != null) {
      view.requestFocusWithoutKeyboard();
    } else {
      _terminalFocus.requestFocus();
    }
  }

  @override
  void dispose() {
    _history.dispose();
    _terminal.onPrivateOSC = null;
    _searchTimer?.cancel();
    _terminal.removeListener(_onTerminalChanged);
    _clearSearchHighlights();
    _terminalController.dispose();
    _terminalFocus.dispose();
    _terminalScrollController.dispose();
    super.dispose();
  }

  void _onTerminalChanged() {
    if (!widget.active || !_searchOpen || _searchQuery.text.isEmpty) return;
    _searchTimer ??= Timer(const Duration(milliseconds: 120), _refreshMatches);
  }

  void _onSearchChanged(String query) {
    _searchTimer?.cancel();
    _clearSearchHighlights();
    _updateTools(() {
      _searchMatches = const [];
      _selectedSearchMatch = -1;
      _searching = query.isNotEmpty;
      _searchTruncated = false;
      _searchQueryTooLong = false;
    });
    _revealSearchAfterRefresh = query.isNotEmpty;
    if (query.isEmpty) return;
    _searchTimer = Timer(const Duration(milliseconds: 160), _refreshMatches);
  }

  /// Searches now on the user's behalf and scrolls to the selected hit.
  void _searchAndReveal() {
    _revealSearchAfterRefresh = true;
    _refreshMatches();
  }

  void _refreshMatches() {
    _searchTimer = null;
    final reveal = _revealSearchAfterRefresh;
    _revealSearchAfterRefresh = false;
    final result = searchTerminalBuffer(_terminal, _searchQuery.text);
    if (!mounted) return;
    _updateTools(() {
      _searchMatches = result.matches;
      _selectedSearchMatch = refreshedSearchIndex(
        result.matches,
        _selectedSearchHighlight?.p1,
      );
      _searching = false;
      _searchTruncated = result.truncated;
      _searchQueryTooLong = result.queryTooLong;
    });
    _paintSearchMatches();
    if (reveal && _searchMatches.isNotEmpty) _revealSelectedMatch();
  }

  void openSearch() {
    if (!mounted) return;
    _updateTools(() {
      widget.tools.show(TerminalToolsSection.search);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && _searchOpen && widget.tools.showQuery) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void toggleSearchField() =>
      _updateTools(() => widget.tools.toggleQuery(_terminalFocus));

  void _closeSearch() {
    _searchTimer?.cancel();
    _searchTimer = null;
    widget.tools.close();
    _clearSearchHighlights();
    _revealSearchAfterRefresh = false;
    _updateTools(() {
      _searchMatches = const [];
      _selectedSearchMatch = -1;
      _searching = false;
      _searchTruncated = false;
      _searchQueryTooLong = false;
    });
  }

  void _moveSearch(bool forward) {
    if (!_searchOpen) {
      openSearch();
      return;
    }
    if (_searchQuery.text.isEmpty) return;
    if (_searchMatches.isEmpty) {
      if (!_searching) _searchAndReveal();
      return;
    }
    _updateTools(() {
      _selectedSearchMatch = forward
          ? (_selectedSearchMatch + 1) % _searchMatches.length
          : (_selectedSearchMatch - 1 + _searchMatches.length) %
                _searchMatches.length;
    });
    _paintSelectedSearchMatch();
    _revealSelectedMatch();
  }

  void _dispatchTerminalShortcut(TerminalShortcutAction action) {
    switch (action) {
      case TerminalShortcutAction.search:
        toggleSearchField();
      case TerminalShortcutAction.searchNext:
        _moveSearch(true);
      case TerminalShortcutAction.searchPrevious:
        _moveSearch(false);
      case TerminalShortcutAction.disconnect:
        widget.onDisconnect();
    }
  }

  KeyEventResult _handleTerminalKeyEvent(FocusNode _, KeyEvent event) {
    final windowResult = handleNewWindowKeyEvent(context, event);
    if (windowResult == KeyEventResult.handled) return windowResult;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    return dispatchTerminalShortcut(
      bindings: widget.preferences.shortcuts,
      logicalKey: event.logicalKey,
      controlPressed: HardwareKeyboard.instance.isControlPressed,
      metaPressed: HardwareKeyboard.instance.isMetaPressed,
      altPressed: HardwareKeyboard.instance.isAltPressed,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      platform: defaultTargetPlatform,
      onAction: _dispatchTerminalShortcut,
    );
  }

  String get _searchStatus => terminalSearchCountLabel(
    matchCount: _searchMatches.length,
    selectedIndex: _selectedSearchMatch,
    truncated: _searchTruncated,
    searching: _searching,
    queryTooLong: _searchQueryTooLong,
  );

  void _clearSearchHighlights() {
    _selectedSearchHighlight?.dispose();
    _selectedSearchHighlight = null;
    for (final highlight in _searchHighlights) {
      highlight.dispose();
    }
    _searchHighlights.clear();
  }

  void _paintSearchMatches() {
    _clearSearchHighlights();
    final buffer = _terminal.buffer;
    final theme = readTerminalColorTheme(context, widget.preferences.theme);
    for (final match in _searchMatches) {
      if (match.start.y >= buffer.lines.length ||
          match.end.y >= buffer.lines.length) {
        continue;
      }
      _searchHighlights.add(
        _terminalController.highlight(
          p1: buffer.createAnchorFromOffset(match.start),
          p2: buffer.createAnchorFromOffset(match.end),
          color: theme.searchHitBackground,
        ),
      );
    }
    _paintSelectedSearchMatch();
  }

  void _paintSelectedSearchMatch() {
    _selectedSearchHighlight?.dispose();
    _selectedSearchHighlight = null;
    if (_searchMatches.isEmpty ||
        _selectedSearchMatch < 0 ||
        _selectedSearchMatch >= _searchMatches.length) {
      return;
    }
    final match = _searchMatches[_selectedSearchMatch];
    final buffer = _terminal.buffer;
    if (match.start.y >= buffer.lines.length ||
        match.end.y >= buffer.lines.length) {
      return;
    }
    _selectedSearchHighlight = _terminalController.highlight(
      p1: buffer.createAnchorFromOffset(match.start),
      p2: buffer.createAnchorFromOffset(match.end),
      color: readTerminalColorTheme(
        context,
        widget.preferences.theme,
      ).searchHitBackgroundCurrent,
    );
  }

  void _revealSelectedMatch() {
    if (_selectedSearchMatch < 0 ||
        _selectedSearchMatch >= _searchMatches.length) {
      return;
    }
    final row = _searchMatches[_selectedSearchMatch].start.y;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_terminalScrollController.hasClients) return;
      final position = _terminalScrollController.position;
      final totalHeight = position.maxScrollExtent + position.viewportDimension;
      final rowCount = _terminal.buffer.lines.length;
      if (rowCount == 0) return;
      final rowHeight = totalHeight / rowCount;
      final target = (row * rowHeight - position.viewportDimension / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      _terminalScrollController.jumpTo(target);
    });
  }

  void _openTools(TerminalToolsSection section) {
    _terminalFocus.unfocus();
    openSearch();
    _updateTools(() => widget.tools.show(section));
  }

  Future<void> _configureHistory() async {
    await showAppDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(context.l10n.bashInputHistory),
          content: SizedBox(
            width: appDialogWidth(context, 460),
            child: Text(context.l10n.afterEnablingCopyTheSetupCommand),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.close2),
            ),
            if (_history.enabled)
              TextButton(
                onPressed: () {
                  _history.disable();
                  update(() {});
                },
                child: Text(context.l10n.stopCapture),
              ),
            FilledButton(
              onPressed: () async {
                try {
                  final setup = _history.enable();
                  await Clipboard.setData(ClipboardData(text: setup));
                  if (context.mounted) Navigator.pop(context);
                } catch (_) {
                  _history.disable();
                }
              },
              child: Text(context.l10n.enableAndCopySetupCommand),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolsSidebar() => TerminalToolsSidebar(
    section: _toolsSection,
    showQuery: widget.tools.showQuery,
    onSection: (section) => _updateTools(() => widget.tools.show(section)),
    onClose: _closeSearch,
    query: _searchQuery,
    queryFocus: _searchFocusNode,
    onQuery: _onSearchChanged,
    searchStatus: _searchStatus,
    previous: _searchMatches.isEmpty ? null : () => _moveSearch(false),
    next: _searchMatches.isEmpty ? null : () => _moveSearch(true),
    searchHistory: _searchHistory,
    onSearchKey: _handleTerminalKeyEvent,
    loadCommands: () async => terminalQuickCommands(
      (await widget.repository.listSnippets()).map((r) => r.snippet),
    ),
    editCommand: (item) async {
      final old = item == null
          ? null
          : await widget.repository.getSnippet(item.id);
      if (!mounted) return;
      if (item != null &&
          (old == null ||
              old.snippet.body != item.command ||
              terminalQuickCommands([old.snippet]).isEmpty)) {
        throw StateError(context.l10n.snippetChanged);
      }
      final draft = await editTerminalQuickCommand(context, existing: item);
      if (draft == null || !mounted || widget.session.isClosed) return;
      if (old == null) {
        await widget.repository.createSnippet(draft);
      } else {
        await widget.repository.updateSnippet(
          updateTerminalQuickCommand(old.snippet, draft),
          expectedRevisionId: old.revisionId,
        );
      }
    },
    deleteCommand: (item) async {
      final old = await widget.repository.getSnippet(item.id);
      if (old != null) {
        await widget.repository.deleteSnippet(
          old.id,
          expectedRevisionId: old.revisionId,
        );
      }
    },
    history: () => _history.items,
    historyChanges: _history,
    historyNotice: () => _history.storageFailed
        ? context.l10n.couldntSaveHistoryCommandsInMemory
        : _history.enabled
        ? null
        : context.l10n.completedCommandsAreRecordedAfterEnabling,
    onConfigureHistory: _configureHistory,
    onClearHistory: _history.clear,
    onInsert: (command) {
      if (!widget.active ||
          widget.session.isClosed ||
          !widget.session.connected.value ||
          !isSafeTerminalCommand(command)) {
        return false;
      }
      _terminal.onOutput?.call(command);
      _terminalFocus.requestFocus();
      return true;
    },
  );

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: !widget.active,
    child: Scaffold(
      body: Column(
        children: [
          Expanded(
            child: TerminalContextMenu(
              id: widget.session.id,
              canPaste: () => widget.session.connected.value,
              child: WallpaperTerminalBackdrop(
                child: TerminalFontZoom(
                  terminal: _terminal,
                  builder: (context, fontScale) => TerminalView(
                    _terminal,
                    foregroundDecorator: TerminalKeywordHighlighter.instance,
                    onLinkTap: showTerminalLink,
                    onBeforePaste: (ctx, text) => confirmTerminalPaste(
                      ctx,
                      text,
                      bracketedPasteActive: _terminal.bracketedPasteMode,
                    ),
                    key: const ValueKey('local_ssh_terminal_view'),
                    readOnly: !widget.session.connected.value,
                    // The Home IndexedStack still lays out its hidden terminal.
                    // Its transient space must not change the remote PTY grid.
                    autoResize: widget.visible,
                    controller: _terminalController,
                    scrollController: _terminalScrollController,
                    focusNode: _terminalFocus,
                    autofocus:
                        widget.active &&
                        !_searchOpen &&
                        !_restoreFocusWithoutKeyboard,
                    showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
                    keyboardAppearance: Theme.of(context).brightness,
                    onKeyEvent: _handleTerminalKeyEvent,
                    padding: TerminalToolsInset.padding(context, 12),
                    backgroundOpacity: wallpaperTerminalBackgroundOpacity(
                      context,
                    ),
                    textStyle: TerminalStyle(
                      fontSize:
                          widget.preferences.fontSize.toDouble() * fontScale,
                      fontFamily: 'monospace',
                    ),
                    theme: terminalColorThemeOf(
                      context,
                      widget.preferences.theme,
                      usesWallpaper: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
