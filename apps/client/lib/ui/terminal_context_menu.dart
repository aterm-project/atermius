import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/l10n.dart';
import 'workspace_controls.dart';

/// Copy, Paste and Select all for [view]'s terminal, as their shortcuts do
/// them: the paste check and bracketed paste included.
List<WorkspaceAction> terminalClipboardActions(
  BuildContext context, {
  required String id,
  required TerminalViewState? view,
  required bool canPaste,
}) {
  final platform = defaultTargetPlatform;
  final apple = platform == TargetPlatform.macOS;
  final keys =
      platform != TargetPlatform.android && platform != TargetPlatform.iOS;
  String? shortcut(String key) =>
      !keys ? null : (apple ? '⌘$key' : 'Ctrl+Shift+$key');
  return [
    WorkspaceAction(
      'terminal-copy-$id',
      context.l10n.copy,
      Icons.content_copy,
      () => view?.invoke(CopySelectionTextIntent.copy),
      enabled: view?.controller.selection != null,
      shortcut: shortcut('C'),
    ),
    WorkspaceAction(
      'terminal-paste-$id',
      context.l10n.paste,
      Icons.content_paste,
      () => view?.invoke(const PasteTextIntent(SelectionChangedCause.toolbar)),
      enabled: canPaste,
      shortcut: shortcut('V'),
    ),
    WorkspaceAction(
      'terminal-select-all-$id',
      context.l10n.selectAll,
      Icons.select_all,
      () => view?.invoke(
        const SelectAllTextIntent(SelectionChangedCause.toolbar),
      ),
      shortcut: shortcut('A'),
    ),
  ];
}

/// The right-click menu of a terminal that has no other entries to offer:
/// opens on the [TerminalView] inside [child].
class TerminalContextMenu extends StatelessWidget {
  const TerminalContextMenu({
    super.key,
    required this.id,
    required this.canPaste,
    required this.child,
  });

  final String id;
  final bool Function() canPaste;
  final Widget child;

  static TerminalViewState? _viewIn(BuildContext context) {
    TerminalViewState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is TerminalViewState) {
        found = element.state as TerminalViewState;
        return;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    // On release: a program that takes the mouse wins the click.
    onSecondaryTapUp: (event) => unawaited(
      showWorkspaceContextMenu(
        context,
        event.globalPosition,
        terminalClipboardActions(
          context,
          id: id,
          view: _viewIn(context),
          canPaste: canPaste(),
        ),
      ),
    ),
    child: child,
  );
}
