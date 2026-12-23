import 'dart:async';

import 'app_menu.dart';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as paths;

import '../domain/sftp_entries.dart';
import '../platform/file_drop_region.dart';
import '../sftp/external_edit_manager.dart';
import '../sftp/remote_file_operations.dart' show isSameOrDescendantPath;
import '../ssh/file_workspace_controller.dart';
import '../ssh/peer_file_copy.dart';
import 'app_notice.dart';
import 'file_copy_route_dialog.dart';
import 'file_permissions_dialog.dart';
import 'file_drag_out.dart';
import 'file_row_hold.dart';
import 'app_motion.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'external_edit_footer.dart';
import 'sftp_text_editor_dialog.dart';
import 'remote_file_icon.dart';
import 'transfer_dialog.dart';
import '../l10n/l10n.dart';

enum _FileAction {
  download,
  open,
  endExternalEdit,
  edit,
  openExternal,
  rename,
  permissions,
  copy,
  cut,
  pasteInto,
  copyPath,
  delete,
  paste,
  upload,
  mkdir,
  refresh,
  copyFolderPath,
}

/// Captures the source tab and path at the start of a workspace drag.
class _RemoteEntryDrag {
  const _RemoteEntryDrag(this.owner, this.parent, this.entry);
  final FileWorkspaceController owner;
  final String parent;
  final SftpName entry;
  String get path => sftpChildPath(parent, entry.filename);

  bool canCopyTo(FileWorkspaceController target) =>
      !identical(owner, target) &&
      identical(owner.exchange, target.exchange) &&
      !owner.isClosed &&
      !target.isClosed &&
      !owner.busy &&
      !target.busy &&
      !target.loading &&
      (entry.attr.isDirectory ||
          entry.attr.mode?.type == SftpFileType.regularFile);

  /// Moving within the same tab into [directory], which may be a folder the
  /// drag opened on the way: never into the folder it is already in, and a
  /// folder never into itself.
  bool canMoveWithin(FileWorkspaceController target, String directory) =>
      identical(owner, target) &&
      !target.isClosed &&
      !target.busy &&
      !target.loading &&
      directory != parent &&
      !isSameOrDescendantPath(directory, path);
}

/// Marks a folder row so a drop point can be mapped to the folder under it.
class _FolderRowTag {
  const _FolderRowTag(this.owner, this.parent, this.entry);
  final FileWorkspaceController owner;
  final String parent;
  final SftpName entry;
}

/// Holding a drag over a folder this long opens it (spring-loading).
const _springLoadDelay = Duration(seconds: 1);

const double _toolGap = 4;

/// Listing rows have a fixed height (keyboard navigation scrolls by it). A
/// narrow pane puts date and size under the name in a taller row.
const double _rowExtent = 36;

/// A finger's row and ⋯ column.
const double _touchExtent = 48;
const double _compactRowExtent = 52;
const double _compactWidth = 440;

/// Extensions a double click opens in the built-in text editor where no
/// external application can open files (the browser).
final _textExtensions = {
  ...('txt text md markdown rst log csv tsv json jsonc yaml yml toml ini conf '
          'cfg cnf env properties xml plist service socket timer mount sh '
          'bash zsh fish ps1 bat cmd dart py js mjs cjs ts tsx jsx rs go java '
          'kt kts swift c cc cpp h hpp cs php rb pl lua r sql html htm css '
          'scss less vue svelte gradle tf hcl nix patch diff gitignore '
          'dockerignore editorconfig lock pub pem crt csr')
      .split(' '),
};

/// Whether a double click opens [name] as text where no external application
/// can open files (the browser); anything else is downloaded there.
bool _textLikeName(String name) {
  final lower = name.toLowerCase();
  final dot = lower.lastIndexOf('.');
  // No extension, or a dotfile such as .bashrc / .env.local.
  if (dot <= 0 || lower.startsWith('.env')) return true;
  return _textExtensions.contains(lower.substring(dot + 1));
}

Future<bool> _confirmFileAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool destructive = false,
}) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<RemoteFileConflictChoice> _fileConflictAt(
  BuildContext context,
  String name,
) async =>
    await showAppDialog<RemoteFileConflictChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.fileManagerNameConflictTitle),
        content: Text(context.l10n.fileManagerReplaceConflict(name)),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, RemoteFileConflictChoice.cancel),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(context, RemoteFileConflictChoice.skip),
            child: Text(context.l10n.fileManagerSkip),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(context, RemoteFileConflictChoice.replace),
            child: Text(context.l10n.fileManagerReplace),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, RemoteFileConflictChoice.keepBoth),
            child: Text(context.l10n.fileManagerKeepBoth),
          ),
        ],
      ),
    ) ??
    RemoteFileConflictChoice.cancel;

Future<void> _copyBetween(
  BuildContext context,
  FileWorkspaceController source,
  String path,
  FileWorkspaceController target,
  String directory, {
  required bool Function() isCurrent,
}) async {
  final parent = target.path;
  bool valid() =>
      context.mounted &&
      isCurrent() &&
      target.path == parent &&
      !target.isClosed &&
      !source.isClosed;
  var route = FileCopyRoute.local;
  if (!source.sharesFilesystem(target)) {
    final choice = await showAppDialog<FileCopyRoute>(
      context: context,
      builder: (_) => FileCopyRouteDialog(
        source: '${source.host?.name ?? ''} $path'.trim(),
        destination: '${target.host?.name ?? ''} $directory'.trim(),
      ),
    );
    if (choice == null) return;
    route = choice;
  }
  if (!valid()) return;
  await target.copyFrom(
    source,
    path,
    directory,
    route: route,
    onConflict: (name) async => context.mounted && valid()
        ? _fileConflictAt(context, name)
        : RemoteFileConflictChoice.cancel,
    onFallback: () {
      if (context.mounted) {
        AppNotices.of(context).show(context.l10n.fileCopyFallingBack);
      }
    },
  );
}

/// Dropping on a background tab copies to the folder it currently displays.
class FileTabDropTarget extends StatelessWidget {
  const FileTabDropTarget({
    required this.controller,
    required this.child,
    super.key,
  });
  final FileWorkspaceController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => DragTarget<_RemoteEntryDrag>(
    onWillAcceptWithDetails: (details) => details.data.canCopyTo(controller),
    onAcceptWithDetails: (details) async {
      final drag = details.data;
      if (!drag.canCopyTo(controller)) return;
      try {
        await _copyBetween(
          context,
          drag.owner,
          drag.path,
          controller,
          controller.path,
          isCurrent: () => !controller.isClosed,
        );
      } catch (error) {
        if (context.mounted) {
          AppNotices.of(context).show(fileWorkspaceErrorText(error));
        }
      }
    },
    // A file held over the tab tints it toward the accent (no outline).
    builder: (context, candidates, _) => DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        color: candidates.isEmpty
            ? null
            : context.palette.accent.withValues(alpha: .16),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: child,
    ),
  );
}

/// Mouse-driven platforms get internal drag-to-folder; touch keeps scrolling
/// and uses the long-press menu (Cut / Paste into folder) instead.
bool get _pointerDragPlatform =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux ||
    defaultTargetPlatform == TargetPlatform.macOS;

/// Embedded directly below the workspace tabs; the caller owns the controller.
class RemoteFileWorkspace extends StatefulWidget {
  const RemoteFileWorkspace({
    required this.controller,
    this.onDirectoryChanged,
    super.key,
  });
  final ValueChanged<String>? onDirectoryChanged;
  final FileWorkspaceController controller;

  @override
  State<RemoteFileWorkspace> createState() => _RemoteFileWorkspaceState();
}

class _RemoteFileWorkspaceState extends State<RemoteFileWorkspace> {
  late final TextEditingController _path;
  final _pathFocus = FocusNode();
  final _listingFocus = FocusNode(debugLabel: 'Remote file listing');
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Remote file search');
  final _listScroll = ScrollController();
  bool _editingPath = false;

  /// Set by the last layout of the listing.
  bool _compact = false;
  double _extent = _rowExtent;

  /// Toolbar buttons and the path/search fields share one height; a finger's
  /// target on touch devices.
  double get _toolExtent => AppDensity.of(context).isCompact ? 36 : 48;
  bool _searching = false;
  FileWorkspaceController get model => widget.controller;

  /// Folder row an in-app drag is held over.
  String? _dragTargetName;

  /// Folder row files dragged in from outside the app are held over.
  String? _fileDropName;

  /// Whether the Up button is the target of a held drag.
  bool _upDragTarget = false;
  bool _upFileDropTarget = false;

  /// The folder the filter and pending gestures belong to.
  late FileWorkspaceController _shownOwner;
  late String _shownPath;

  /// First tap of a possible double tap (same row, within the timeout).
  Timer? _tapTimer;
  String? _tapName;
  Offset _tapPosition = Offset.zero;

  Timer? _springTimer;
  String? _springName;

  /// Where files dragged in from outside the app were last held over the
  /// listing (null when none are).
  Offset? _fileHoverPoint;

  /// The last move of a pointer still held down (any in-window drag, also
  /// one that started in another tab).
  PointerMoveEvent? _heldMove;

  @override
  void initState() {
    super.initState();
    _path = TextEditingController(text: model.path);
    _shownOwner = model;
    _shownPath = model.path;
    _pathFocus.addListener(_pathFocusChanged);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_trackHeldPointer);
    model.addListener(_changed);
    if (model.entries.isEmpty && !model.loading) model.refresh();
  }

  @override
  void didUpdateWidget(RemoteFileWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == model) return;
    oldWidget.controller.removeListener(_changed);
    model.addListener(_changed);
    _path.text = model.path;
    _folderChanged();
    if (model.entries.isEmpty && !model.loading) model.refresh();
  }

  void _changed() {
    if (!mounted) return;
    if (!model.loading && model.error == null) {
      widget.onDirectoryChanged?.call(model.path);
    }
    if (!model.loading && !_pathFocus.hasFocus) _path.text = model.path;
    if (!identical(_shownOwner, model) || _shownPath != model.path) {
      _folderChanged();
    }
    setState(() {});
  }

  /// Another folder (or tab) is shown: the filter, a half-finished double
  /// tap and a pending spring-load belonged to the previous one.
  void _folderChanged() {
    _shownOwner = model;
    _shownPath = model.path;
    _cancelTap();
    _disarmSpring();
    _dragTargetName = null;
    _fileDropName = null;
    if (_searching || _search.text.isNotEmpty) {
      final hadFocus = _searchFocus.hasFocus;
      _search.clear();
      _searching = false;
      if (hadFocus) _listingFocus.requestFocus();
    }
  }

  @override
  void dispose() {
    model.removeListener(_changed);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_trackHeldPointer);
    _tapTimer?.cancel();
    _springTimer?.cancel();
    _pathFocus.dispose();
    _listingFocus.dispose();
    _searchFocus.dispose();
    _search.dispose();
    _listScroll.dispose();
    _path.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ search

  String get _query => _search.text.trim().toLowerCase();

  bool _matches(SftpName entry) {
    final query = _query;
    return query.isEmpty || entry.filename.toLowerCase().contains(query);
  }

  /// The current folder's entries the filter lets through (client-side; the
  /// filter never searches below the folder).
  List<SftpName> get _visibleEntries {
    if (_query.isEmpty) return model.entries;
    return [
      for (final entry in model.entries)
        if (_matches(entry)) entry,
    ];
  }

  void _openSearch() {
    if (model.isClosed) return;
    if (!_searching) setState(() => _searching = true);
    _search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _search.text.length,
    );
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    final hadFocus = _searchFocus.hasFocus;
    setState(() {
      _search.clear();
      _searching = false;
    });
    if (hadFocus) _listingFocus.requestFocus();
  }

  void _searchChanged(String _) {
    // Keyboard actions must never act on a row the filter hides.
    final selected = model.selected;
    if (selected != null && !_matches(selected)) model.select(null);
    setState(() {});
  }

  /// Down / Enter in the search field continue in the filtered listing.
  void _searchToListing() {
    final items = _visibleEntries;
    if (items.isEmpty) return;
    if (!items.contains(model.selected)) model.select(items.first);
    _listingFocus.requestFocus();
  }

  Widget _searchControl() => SizedBox(
    height: _toolExtent,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
        const SingleActivator(LogicalKeyboardKey.arrowDown): _searchToListing,
      },
      child: TextField(
        textAlignVertical: TextAlignVertical.center,
        key: const ValueKey('remote_file_search_input'),
        controller: _search,
        focusNode: _searchFocus,
        autofocus: true,
        maxLines: 1,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 13),
        onChanged: _searchChanged,
        onSubmitted: (_) => _searchToListing(),
        decoration: InputDecoration(
          isDense: true,
          hintText: context.l10n.fileManagerSearchHint,
          contentPadding: EdgeInsets.symmetric(
            vertical: AppDensity.of(context).isCompact ? 8 : 14,
          ),
          prefixIcon: const Icon(Icons.search, size: 18),
          prefixIconConstraints: BoxConstraints.tightFor(
            width: _toolExtent,
            height: _toolExtent,
          ),
          suffixIcon: IconButton(
            key: const ValueKey('remote_file_search_close'),
            tooltip: context.l10n.closeSearch,
            onPressed: _closeSearch,
            padding: EdgeInsets.zero,
            iconSize: 18,
            icon: const Icon(Icons.close),
          ),
          suffixIconConstraints: BoxConstraints.tightFor(
            width: _toolExtent,
            height: _toolExtent,
          ),
        ),
      ),
    ),
  );

  // ------------------------------------------------------- open and select

  /// What a double click / double tap (or Enter, or the menu's Open) does:
  /// folders are entered; files open in their application where external
  /// editing exists (desktop and mobile apps), and in the browser text-like
  /// files open in the built-in editor while anything else is downloaded.
  void _openEntry(SftpName item) {
    if (model.loading || model.isClosed) return;
    if (item.attr.isDirectory == true) {
      model.enter(item);
      return;
    }
    if (item.attr.mode?.type != SftpFileType.regularFile) return;
    if (model.externalEdits.isSupported) {
      _perform(_FileAction.openExternal, item);
    } else if (_textLikeName(item.filename)) {
      _perform(_FileAction.edit, item);
    } else {
      _perform(_FileAction.download, item);
    }
  }

  void _cancelTap() {
    _tapTimer?.cancel();
    _tapTimer = null;
    _tapName = null;
  }

  /// A click or tap selects at once; a second one on the same row within the
  /// double-tap timeout opens it. Recognized here rather than with a
  /// double-tap recognizer so that single taps never wait for the timeout,
  /// with mouse and touch alike.
  void _rowTapped(SftpName item, TapUpDetails details) {
    model.select(item);
    final second =
        _tapTimer?.isActive == true &&
        _tapName == item.filename &&
        (details.globalPosition - _tapPosition).distance <= kDoubleTapSlop;
    _cancelTap();
    if (second) {
      _openEntry(item);
      return;
    }
    _tapName = item.filename;
    _tapPosition = details.globalPosition;
    _tapTimer = Timer(kDoubleTapTimeout, _cancelTap);
  }

  void _moveSelection(int delta, {bool toEnd = false}) {
    final items = _visibleEntries;
    if (items.isEmpty) return;
    final current = items.indexOf(model.selected ?? items.first);
    final int next;
    if (toEnd) {
      next = delta < 0 ? 0 : items.length - 1;
    } else if (model.selected == null || current < 0) {
      next = delta < 0 ? items.length - 1 : 0;
    } else {
      next = (current + delta).clamp(0, items.length - 1);
    }
    model.select(items[next]);
    _reveal(next);
  }

  /// Scrolls the listing just enough to show row [index].
  void _reveal(int index) {
    if (!_listScroll.hasClients) return;
    final position = _listScroll.position;
    final top = index * _extent;
    final bottom = top + _extent;
    if (top < position.pixels) {
      position.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      position.jumpTo(
        (bottom - position.viewportDimension).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _openSelected() {
    final selected = model.selected;
    if (selected != null && _visibleEntries.contains(selected)) {
      _openEntry(selected);
    }
  }

  void _goUp() {
    if (model.loading || model.isClosed) return;
    if (model.path == '/') return;
    model.up();
  }

  // ------------------------------------------------------- drag and drop

  String get _parentPath => paths.posix.dirname(model.path);

  /// Holding a drag over [folder] opens it after [_springLoadDelay], so the
  /// destination can be reached during the drag.
  void _armSpring(SftpName folder) {
    if (_springName == folder.filename && _springTimer?.isActive == true) {
      return;
    }
    _springTimer?.cancel();
    final owner = model;
    final parent = owner.path;
    _springName = folder.filename;
    _springTimer = Timer(_springLoadDelay, () {
      _springTimer = null;
      _springName = null;
      if (!mounted ||
          !identical(owner, model) ||
          owner.path != parent ||
          owner.isClosed ||
          owner.loading ||
          owner.busy) {
        return;
      }
      setState(() {
        _dragTargetName = null;
        _fileDropName = null;
      });
      owner.enter(folder).whenComplete(() {
        if (mounted && identical(owner, model) && owner.path != parent) {
          _retargetHeldDrag();
        }
      });
    });
  }

  void _trackHeldPointer(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _heldMove = event;
    } else if ((event is PointerUpEvent || event is PointerCancelEvent) &&
        event.pointer == _heldMove?.pointer) {
      _heldMove = null;
    }
  }

  /// A drag held still over a folder that just sprang open: the target is
  /// what lies under the pointer in the new listing, as soon as it is laid
  /// out. Neither kind of drag finds it alone until the pointer moves (an
  /// in-window drag would drop on the row that is gone; Linux sends files
  /// from outside no new position), so the highlight and the drop would
  /// disagree. Holding on over a subfolder opens that one in turn.
  void _retargetHeldDrag() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final hover = _fileHoverPoint;
      if (hover != null) _fileDragHover(hover);
      final held = _heldMove;
      if (held != null) {
        // The same position again: the in-window drag looks for its target
        // under the pointer now (a zero move changes nothing else).
        GestureBinding.instance.pointerRouter.route(
          held.copyWith(delta: Offset.zero, synthesized: true),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _disarmSpring([String? name]) {
    if (name != null && name != _springName) return;
    _springTimer?.cancel();
    _springTimer = null;
    _springName = null;
  }

  /// The folder row (of the folder shown now) at a global drop point.
  SftpName? _folderRowAt(Offset global) {
    if (!mounted) return null;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      global,
      View.of(context).viewId,
    );
    for (final entry in result.path) {
      final target = entry.target;
      if (target is! RenderMetaData) continue;
      final tag = target.metaData;
      if (tag is _FolderRowTag &&
          identical(tag.owner, model) &&
          tag.parent == model.path) {
        return tag.entry;
      }
    }
    return null;
  }

  /// Files dragged in from outside the app: the folder row under the
  /// pointer is the target (and springs open); elsewhere the listing is.
  void _fileDragHover(Offset? global) {
    if (!mounted) return;
    _fileHoverPoint = global;
    final folder = global == null ? null : _folderRowAt(global);
    final name = folder?.filename;
    if (name == _fileDropName) return;
    setState(() => _fileDropName = name);
    if (folder == null) {
      _disarmSpring();
    } else {
      _armSpring(folder);
    }
  }

  /// Captures, when the drop arrives, the tab and folder shown and the
  /// folder the files go to (the row under the pointer, or the shown one).
  FileDropCallback _listingDropAt(Offset global) {
    final owner = model;
    final shown = owner.path;
    final folder = _folderRowAt(global);
    final directory = folder == null
        ? shown
        : sftpChildPath(shown, folder.filename);
    return (result) => _onDrop(result, owner, shown, directory);
  }

  FileDropCallback _upDropAt(Offset _) {
    final owner = model;
    final shown = owner.path;
    final parent = paths.posix.dirname(shown);
    return (result) => _onDrop(result, owner, shown, parent);
  }

  /// In-app entry dropped into [directory] of this tab (a folder row, the
  /// listing background or the Up button): a move within the same tab, a
  /// copy from another tab.
  bool _acceptsEntryAt(_RemoteEntryDrag drag, String directory) =>
      (drag.canMoveWithin(model, directory) || drag.canCopyTo(model));

  void _dropEntryAt(_RemoteEntryDrag drag, String directory) {
    if (identical(drag.owner, model)) {
      if (drag.canMoveWithin(model, directory)) {
        _run(() => _move(drag, directory));
      }
    } else if (drag.canCopyTo(model)) {
      _run(() => _copyFrom(drag.owner, drag.path, directory));
    }
  }

  void _pathFocusChanged() {
    if (!_pathFocus.hasFocus && mounted) {
      setState(() {
        _editingPath = false;
        _path.text = model.path;
      });
    }
  }

  void _editPath() {
    setState(() {
      _editingPath = true;
      _path.value = TextEditingValue(
        text: model.path,
        selection: TextSelection(
          baseOffset: 0,
          extentOffset: model.path.length,
        ),
      );
    });
    _pathFocus.requestFocus();
  }

  Widget _pathControl(bool disabled) => SizedBox(
    key: const ValueKey('remote_file_path_control'),
    height: _toolExtent,
    child: _editingPath
        ? CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  _pathFocus.unfocus(),
            },
            child: TextField(
              key: const ValueKey('remote_file_path_input'),
              controller: _path,
              focusNode: _pathFocus,
              enabled: !disabled,
              maxLines: 1,
              textInputAction: TextInputAction.go,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: context.l10n.remotePath,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: AppDensity.of(context).isCompact ? 8 : 14,
                ),
              ),
              onSubmitted: (value) {
                _pathFocus.unfocus();
                model.navigate(value);
              },
            ),
          )
        : Tooltip(
            message: model.path,
            child: TextButton(
              key: const ValueKey('remote_file_path_display'),
              onPressed: disabled ? null : _editPath,
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: Theme.of(context).colorScheme.onSurface,
                backgroundColor: context.palette.fill,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppDensity.of(context).radiusMd,
                  ),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.folder_open_outlined, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TailPathText(
                      model.path,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),
  );

  void _snack(String message) {
    if (!mounted) return;
    AppNotices.of(context).show(message);
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (model.isClosed) return;
    try {
      await operation();
    } catch (error) {
      _snack(fileWorkspaceErrorText(error));
    }
  }

  Future<void> _uploadFile() async {
    final owner = model;
    final completed = await showSshTransferDialog(
      context: context,
      client: owner.connection.client,
      direction: SshTransferDirection.upload,
      remotePath: owner.path,
      uploadIntoDirectory: true,
      initialProtocol: owner.protocol,
      onBackgroundTransfer: _backgroundTransfer,
    );
    if (completed == true && !owner.isClosed) await owner.refresh();
  }

  void _backgroundTransfer(SshTransferTask task) {
    final owner = model;
    unawaited(
      owner.runTransfer(task).catchError((Object error) {
        if (mounted && !owner.isClosed) _snack(fileWorkspaceErrorText(error));
      }),
    );
  }

  Future<String?> _askName({
    required String title,
    required String action,
    String initial = '',
  }) => showAppDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, action: action, initial: initial),
  );

  Future<void> _createDirectory() async {
    final owner = model;
    final parent = owner.path;
    final result = await _askName(
      title: context.l10n.newFolder,
      action: context.l10n.create,
    );
    if (result == null || owner.isClosed) return;
    await owner.sftp.createDirectory(parent, result);
    await owner.refresh(selectName: result);
  }

  Future<void> _rename(SftpName item) async {
    final owner = model;
    final parent = owner.path;
    final name = await _askName(
      title: context.l10n.fileManagerRenameTitle(item.filename),
      action: context.l10n.fileManagerRename,
      initial: item.filename,
    );
    if (name == null || name == item.filename || owner.isClosed) return;
    await owner.renameEntry(parent, item, name);
  }

  Future<void> _delete(SftpName item) async {
    final owner = model;
    final parent = owner.path;
    final plan = await owner.planDelete(parent, item);
    if (!mounted || owner.isClosed) return;
    final contents = plan.entries.length - 1;
    final confirmed = await _confirmFileAction(
      context,
      title: context.l10n.confirmDeletion,
      message: contents <= 0
          ? context.l10n.fileManagerDeleteConfirm(item.filename)
          : context.l10n.fileManagerDeleteFolderConfirm(
              item.filename,
              contents,
            ),
      action: context.l10n.delete,
      destructive: true,
    );
    if (!confirmed || owner.isClosed) return;
    await owner.deletePlanned(parent, item, plan);
  }

  Future<void> _paste(String directory) async {
    final owner = model;
    final clip = owner.clipboard;
    if (clip == null) return;
    if (clip.owner != owner) {
      await _copyFrom(clip.owner, clip.path, directory);
    } else {
      await owner.paste(directory, onConflict: _conflict);
    }
  }

  Future<RemoteFileConflictChoice> _conflict(String name) async => mounted
      ? _fileConflictAt(context, name)
      : RemoteFileConflictChoice.cancel;

  Future<void> _permissions(SftpName item) async {
    final owner = model;
    final parent = owner.path;
    final mode = await owner.entryPermissions(parent, item);
    if (!mounted || owner.isClosed) return;
    final selected = await showAppDialog<int>(
      context: context,
      builder: (_) => FilePermissionsDialog(name: item.filename, mode: mode),
    );
    if (selected != null && !owner.isClosed) {
      await owner.setEntryPermissions(parent, item, selected);
    }
  }

  Future<void> _copyFrom(
    FileWorkspaceController source,
    String path,
    String directory,
  ) {
    final target = model;
    return _copyBetween(
      context,
      source,
      path,
      target,
      directory,
      isCurrent: () => mounted && identical(target, model),
    );
  }

  /// Moves a dragged entry of this tab into [destination] after
  /// confirmation. The drag may have opened other folders on the way; the
  /// source path was captured when it started.
  Future<void> _move(_RemoteEntryDrag drag, String destination) async {
    final owner = model;
    final shown = owner.path;
    if (!drag.canMoveWithin(owner, destination)) return;
    final confirmed = await _confirmFileAction(
      context,
      title: context.l10n.fileManagerMoveTitle,
      message: context.l10n.fileManagerMoveConfirm(
        drag.entry.filename,
        destination == '/' ? '/' : paths.posix.basename(destination),
      ),
      action: context.l10n.fileManagerMove,
    );
    if (!confirmed || owner.isClosed || owner.path != shown) return;
    await owner.moveEntry(
      drag.entry,
      destination,
      parent: drag.parent,
      onConflict: _conflict,
    );
  }

  Future<void> _copyPath(String path) async {
    final message = context.l10n.fileManagerPathCopied;
    await Clipboard.setData(ClipboardData(text: path));
    _snack(message);
  }

  Future<void> _edit(SftpName item) async {
    final owner = model;
    final document = await owner.sftp.openTextFile(
      parent: model.path,
      name: item.filename,
    );
    if (!mounted || owner.isClosed) {
      document.dispose();
      return;
    }
    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SftpTextEditorDialog(
        document: document,
        saveDocument: owner.sftp.saveTextFile,
        errorText: fileWorkspaceErrorText,
      ),
    );
    if (!model.isClosed) await model.refresh();
  }

  /// Downloads a private copy and opens it in the associated application.
  /// Saves there only mark the file changed; the footer's Upload sends it.
  Future<void> _openExternal(SftpName item) async {
    final owner = model;
    final edits = owner.externalEdits;
    if (!edits.isSupported) {
      _snack(context.l10n.fileEditUnavailable);
      return;
    }
    try {
      await edits.open(owner.entryPath(item), listedSize: item.attr.size);
    } catch (error) {
      if (mounted) _snack(externalEditErrorText(context, error));
    }
  }

  /// Explicit footer Upload: a server change since opening needs a separate
  /// confirmation before it is replaced.
  Future<void> _uploadExternal(ExternalEditItem item) async {
    final owner = model;
    final edits = owner.externalEdits;
    var result = await edits.upload(item);
    if (result == ExternalEditUploadResult.remoteChanged) {
      if (!mounted || owner.isClosed) return;
      final replace = await _confirmFileAction(
        context,
        title: context.l10n.fileEditConflictTitle,
        message: context.l10n.fileEditConflictMessage(item.name),
        action: context.l10n.fileEditReplace,
        destructive: true,
      );
      if (!replace || owner.isClosed) return;
      result = await edits.upload(item, replaceRemoteChange: true);
    }
    if (!mounted) return;
    switch (result) {
      case ExternalEditUploadResult.uploaded:
        _snack(context.l10n.fileEditUploaded(item.name));
      case ExternalEditUploadResult.uploadedChangedAgain:
        _snack(context.l10n.fileEditUploadedChangedAgain(item.name));
      case ExternalEditUploadResult.failed:
        final error = item.error;
        if (error != null) _snack(externalEditErrorText(context, error));
      case ExternalEditUploadResult.remoteChanged:
      case ExternalEditUploadResult.notPending:
        break;
    }
    final parent = item.remotePath.substring(
      0,
      item.remotePath.lastIndexOf('/'),
    );
    if ((result == ExternalEditUploadResult.uploaded ||
            result == ExternalEditUploadResult.uploadedChangedAgain) &&
        !owner.isClosed &&
        identical(owner, model) &&
        (parent.isEmpty ? '/' : parent) == owner.path) {
      await owner.refresh(selectName: item.name);
    }
  }

  /// [owner] and [shown] are the tab and folder that were showing when the
  /// drop arrived, [directory] the folder it landed on (the shown folder, a
  /// folder row in it, or its parent through the Up button); all captured
  /// by the region before any file is inspected.
  Future<void> _onDrop(
    FileDropResult result,
    FileWorkspaceController owner,
    String shown,
    String directory,
  ) async {
    if (!mounted) return;
    if (result.failed) {
      _snack(context.l10n.fileManagerDropFailed);
      return;
    }
    if (result.tooMany) {
      _snack(
        context.l10n.fileManagerDropTooManyFiles(fileManagerMaxDroppedFiles),
      );
      return;
    }
    // Reject a stale target: the tab now shows another controller or folder,
    // or was closed, while the dropped files were being inspected.
    if (!identical(owner, model) || owner.isClosed || owner.path != shown) {
      _snack(context.l10n.fileManagerDropTargetChanged);
      return;
    }
    if (owner.busy || owner.loading) {
      _snack(context.l10n.fileManagerBusy);
      return;
    }
    if (result.files.isEmpty) {
      _snack(context.l10n.fileManagerDropNothingAccepted);
      return;
    }
    await _run(() async {
      final summary = await owner.uploadLocalFiles(
        result.files,
        directory,
        onConflict: _uploadConflict,
      );
      if (!mounted) return;
      _snack(
        context.l10n.fileManagerUploadSummary(
          summary.uploaded,
          summary.skipped + result.rejected,
          summary.failed,
        ),
      );
    });
  }

  Future<UploadConflictChoice> _uploadConflict(String name) async {
    if (!mounted) return UploadConflictChoice.cancel;
    final choice = await showAppDialog<UploadConflictChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.fileManagerNameConflictTitle),
        content: Text(context.l10n.fileManagerReplaceConflict(name)),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, UploadConflictChoice.cancel),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, UploadConflictChoice.skip),
            child: Text(context.l10n.fileManagerSkip),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(context, UploadConflictChoice.replace),
            child: Text(context.l10n.fileManagerReplace),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, UploadConflictChoice.keepBoth),
            child: Text(context.l10n.fileManagerKeepBoth),
          ),
        ],
      ),
    );
    return choice ?? UploadConflictChoice.cancel;
  }

  // -------------------------------------------------------------------- menus

  List<PopupMenuEntry<_FileAction>> _entryMenuItems(SftpName item) {
    final l10n = context.l10n;
    final type = item.attr.mode?.type;
    final directory = item.attr.isDirectory == true;
    final regular = type == SftpFileType.regularFile;
    final folderPath = directory ? model.entryPath(item) : null;
    PopupMenuItem<_FileAction> entry(
      _FileAction value,
      IconData icon,
      String label, {
      bool enabled = true,
      Color? color,
    }) => appMenuItem(
      context,
      key: ValueKey('file_menu_${value.name}'),
      value: value,
      enabled:
          enabled &&
          (!model.busy ||
              !{
                _FileAction.rename,
                _FileAction.cut,
                _FileAction.delete,
                _FileAction.permissions,
                _FileAction.edit,
                _FileAction.download,
              }.contains(value)),
      child: AppMenuLabel(icon, label, color: color),
    );

    // Open does what a double click does; where that already is the
    // external application, a second "Open in external app" would repeat it.
    final opensExternally = model.externalEdits.isSupported;
    return [
      if (directory || regular)
        entry(
          _FileAction.open,
          directory ? Icons.folder_open : Icons.open_in_new,
          l10n.fileManagerOpen,
        ),
      if (regular && model.protocol == SshTransferProtocol.scp)
        entry(_FileAction.download, Icons.download_outlined, l10n.scpDownload),
      if (regular) entry(_FileAction.edit, Icons.edit_note, l10n.editText),
      if (regular && !opensExternally)
        entry(
          _FileAction.openExternal,
          Icons.open_in_new,
          l10n.fileEditOpenExternal,
        ),
      if (regular && model.externalEdits.itemFor(model.entryPath(item)) != null)
        entry(_FileAction.endExternalEdit, Icons.close, l10n.fileEditStop),
      const PopupMenuDivider(),
      entry(
        _FileAction.rename,
        Icons.drive_file_rename_outline,
        l10n.fileManagerRename,
      ),
      entry(_FileAction.copy, Icons.content_copy, l10n.fileManagerCopy),
      entry(_FileAction.cut, Icons.content_cut, l10n.fileManagerCut),
      if (folderPath != null && model.clipboard != null)
        entry(
          _FileAction.pasteInto,
          Icons.content_paste,
          l10n.fileManagerPasteInto,
          enabled: model.canPasteInto(folderPath),
        ),
      entry(_FileAction.copyPath, Icons.link, l10n.fileManagerCopyPath),
      if (directory || regular)
        entry(
          _FileAction.permissions,
          Icons.lock_outline,
          l10n.fileManagerPermissions,
        ),
      const PopupMenuDivider(),
      entry(
        _FileAction.delete,
        Icons.delete_outline,
        l10n.delete,
        color: Theme.of(context).colorScheme.error,
      ),
    ];
  }

  List<PopupMenuEntry<_FileAction>> _backgroundMenuItems() {
    final l10n = context.l10n;
    PopupMenuItem<_FileAction> entry(
      _FileAction value,
      IconData icon,
      String label, {
      bool enabled = true,
    }) => appMenuItem(
      context,
      key: ValueKey('file_menu_${value.name}'),
      value: value,
      enabled: enabled && (!model.busy || value != _FileAction.upload),
      child: AppMenuLabel(icon, label),
    );
    return [
      entry(
        _FileAction.paste,
        Icons.content_paste,
        l10n.fileManagerPaste,
        enabled: model.canPasteInto(model.path),
      ),
      const PopupMenuDivider(),
      entry(_FileAction.upload, Icons.upload_file, l10n.uploadFile),
      entry(
        _FileAction.mkdir,
        Icons.create_new_folder_outlined,
        l10n.newFolder,
      ),
      entry(_FileAction.refresh, Icons.refresh, l10n.refresh),
      entry(_FileAction.copyFolderPath, Icons.link, l10n.fileManagerCopyPath),
    ];
  }

  void _perform(_FileAction action, [SftpName? item]) {
    if (model.busy &&
        {
          _FileAction.rename,
          _FileAction.cut,
          _FileAction.delete,
          _FileAction.permissions,
          _FileAction.edit,
          _FileAction.download,
          _FileAction.upload,
        }.contains(action)) {
      return;
    }
    final owner = model;
    final parent = owner.path;
    switch (action) {
      case _FileAction.copy:
        if (item != null) owner.copyToClipboard(item);
      case _FileAction.cut:
        if (item != null) owner.cutToClipboard(item);
      case _FileAction.copyPath:
        if (item != null) {
          _copyPath(sftpChildPath(parent, item.filename));
        }
      case _FileAction.copyFolderPath:
        _copyPath(parent);
      case _FileAction.refresh:
        owner.refresh();
      case _FileAction.open:
        if (item != null) _openEntry(item);
      default:
        _run(() async {
          switch (action) {
            case _FileAction.endExternalEdit:
              final edit = owner.externalEdits.itemFor(owner.entryPath(item!));
              if (edit != null) await owner.externalEdits.keepLocal(edit);
            case _FileAction.edit:
              await _edit(item!);
            case _FileAction.openExternal:
              await _openExternal(item!);
            case _FileAction.rename:
              await _rename(item!);
            case _FileAction.permissions:
              await _permissions(item!);
            case _FileAction.delete:
              await _delete(item!);
            case _FileAction.pasteInto:
              await _paste(sftpChildPath(parent, item!.filename));
            case _FileAction.paste:
              await _paste(parent);
            case _FileAction.download:
              await showSshTransferDialog(
                context: context,
                client: owner.connection.client,
                direction: SshTransferDirection.download,
                remotePath: item == null ? '' : owner.entryPath(item),
                initialProtocol: owner.protocol,
                onBackgroundTransfer: _backgroundTransfer,
              );
            case _FileAction.upload:
              await _uploadFile();
            case _FileAction.mkdir:
              await _createDirectory();
            default:
              break;
          }
        });
    }
  }

  Future<void> _showMenuAt(Offset global, {SftpName? item}) async {
    final disabled = model.loading || model.isClosed;
    if (disabled) return;
    final owner = model;
    final parent = owner.path;
    if (item != null) model.select(item);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final local = overlay.globalToLocal(global);
    final action = await showMenu<_FileAction>(
      context: context,
      popUpAnimationStyle: AppMotion.menuStyle(context),
      position: RelativeRect.fromRect(
        Rect.fromLTWH(local.dx, local.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: item == null ? _backgroundMenuItems() : _entryMenuItems(item),
    );
    if (action == null ||
        !mounted ||
        model != owner ||
        model.path != parent ||
        model.isClosed) {
      return;
    }
    _perform(action, item);
  }

  // -------------------------------------------------------------------- build

  Widget _row(SftpName item, bool disabled) {
    final directory = item.attr.isDirectory == true;
    final colors = Theme.of(context).colorScheme;
    // Folder names read like file names; the folder icon tells them apart.
    final nameColor = colors.onSurface;
    final highlighted =
        _dragTargetName == item.filename || _fileDropName == item.filename;
    Widget row = Material(
      color: highlighted
          ? colors.primary.withValues(alpha: .18)
          : model.selected == item
          ? colors.primary.withValues(alpha: .10)
          : Colors.transparent,
      // A hold opens the entry menu; on Android and iOS it can also take
      // the row into another app (the menu then opens on release, never
      // under a drag).
      child: FileRowHold(
        outgoing: FileDragOutEntries(model, model.path, [item]),
        onHold: () => model.select(item),
        onMenu: disabled ? null : (at) => _showMenuAt(at, item: item),
        // Screen readers (and the MCP tools for a row out of view) activate
        // a row to open it, the way a double click does: an activation is
        // one tap to them. The selection shows as their "selected" state.
        child: Semantics(
          selected: model.selected == item,
          onTap: disabled
              ? null
              : () {
                  model.select(item);
                  _openEntry(item);
                },
          child: InkWell(
            // Single click / tap selects, double click / tap opens, on every
            // platform and pointer (see _rowTapped).
            onTapUp: disabled ? null : (details) => _rowTapped(item, details),
            onSecondaryTapUp: disabled
                ? null
                : (details) => _showMenuAt(details.globalPosition, item: item),
            // A row reached with Tab is selected, so Enter opens that row.
            onFocusChange: disabled
                ? null
                : (focused) {
                    if (focused && model.selected != item) model.select(item);
                  },
            child: _FileDetailsRow(
              name: Row(
                children: [
                  Icon(
                    remoteFileIcon(
                      item.filename,
                      directory: directory,
                      link: item.attr.mode?.type == SftpFileType.symbolicLink,
                    ),
                    size: 18,
                    color: directory ? colors.primary : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Tooltip(
                      message: item.filename,
                      // Touch long-press belongs to the entry menu.
                      triggerMode: _pointerDragPlatform
                          ? null
                          : TooltipTriggerMode.manual,
                      child: Text(
                        item.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: nameColor),
                      ),
                    ),
                  ),
                ],
              ),
              modified: _modifiedTime(item.attr.modifyTime),
              size: directory ? '—' : _fileSize(item.attr.size),
              compact: _compact,
              trailing: PopupMenuButton<_FileAction>(
                popUpAnimationStyle: AppMotion.menuStyle(context),
                enabled: !disabled,
                tooltip: context.l10n.filenameActions(item.filename),
                icon: Icon(appMoreIcon(context)),
                onOpened: () => model.select(item),
                onSelected: (action) => _perform(action, item),
                itemBuilder: (_) => _entryMenuItems(item),
              ),
            ),
          ),
        ),
      ),
    );
    // A mouse press selects at once (before a possible drag); touch selects
    // on tap so that scrolling never changes the selection.
    row = Listener(
      onPointerDown: disabled
          ? null
          : (event) {
              if (event.kind == PointerDeviceKind.mouse &&
                  event.buttons == kPrimaryMouseButton) {
                model.select(item);
              }
            },
      child: row,
    );
    if (directory) {
      final folder = sftpChildPath(model.path, item.filename);
      // Files dragged in from outside the app find the row by hit testing.
      final content = MetaData(
        metaData: _FolderRowTag(model, model.path, item),
        child: row,
      );
      row = DragTarget<_RemoteEntryDrag>(
        onWillAcceptWithDetails: (details) {
          final ok = !disabled && _acceptsEntryAt(details.data, folder);
          if (ok) {
            if (_dragTargetName != item.filename) {
              setState(() => _dragTargetName = item.filename);
            }
            _armSpring(item);
          }
          return ok;
        },
        onLeave: (_) {
          _disarmSpring(item.filename);
          if (_dragTargetName == item.filename) {
            setState(() => _dragTargetName = null);
          }
        },
        onAcceptWithDetails: (details) {
          _disarmSpring();
          setState(() => _dragTargetName = null);
          _dropEntryAt(details.data, folder);
        },
        builder: (context, _, _) => content,
      );
    }
    if (_pointerDragPlatform && !disabled) {
      final feedback = Material(
        elevation: 4,
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                remoteFileIcon(item.filename, directory: directory),
                size: 16,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  item.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: colors.onSurface),
                ),
              ),
            ],
          ),
        ),
      );
      row = FileDragOutDraggable<_RemoteEntryDrag>(
        data: _RemoteEntryDrag(model, model.path, item),
        outgoing: FileDragOutEntries(model, model.path, [item]),
        feedback: feedback,
        childWhenDragging: Opacity(opacity: .5, child: row),
        child: row,
      );
    }
    return KeyedSubtree(
      key: ValueKey('remote_file_row_${item.filename}'),
      child: row,
    );
  }

  /// Keyboard use of the listing once it has focus (a click or tap in it):
  /// Up/Down/Home/End select, Enter opens, Backspace or Alt+Up goes to the
  /// parent folder; copy/paste where internal drags exist.
  Widget _listingShortcuts(Widget child, bool disabled) {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    SingleActivator shortcut(LogicalKeyboardKey key) =>
        SingleActivator(key, meta: mac, control: !mac);
    final selected = model.selected;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _moveSelection(-1, toEnd: true),
        const SingleActivator(LogicalKeyboardKey.end): () =>
            _moveSelection(1, toEnd: true),
        if (_searching)
          const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
        if (!disabled) ...{
          const SingleActivator(LogicalKeyboardKey.enter): _openSelected,
          const SingleActivator(LogicalKeyboardKey.numpadEnter): _openSelected,
          const SingleActivator(LogicalKeyboardKey.backspace): _goUp,
          const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): _goUp,
          if (mac)
            const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true):
                _goUp,
        },
        if (_pointerDragPlatform && !disabled && selected != null)
          shortcut(LogicalKeyboardKey.keyC): () =>
              model.copyToClipboard(selected),
        if (_pointerDragPlatform && !disabled && model.canPasteInto(model.path))
          shortcut(LogicalKeyboardKey.keyV): () => _perform(_FileAction.paste),
      },
      child: Focus(
        focusNode: _listingFocus,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _listingFocus.requestFocus(),
          child: child,
        ),
      ),
    );
  }

  Widget _background({required Widget child, required bool disabled}) =>
      GestureDetector(
        key: const ValueKey('remote_file_background'),
        behavior: HitTestBehavior.opaque,
        // The toolbar's buttons offer the same actions to screen readers.
        excludeFromSemantics: true,
        onSecondaryTapUp: disabled
            ? null
            : (details) => _showMenuAt(details.globalPosition),
        onLongPressStart: disabled
            ? null
            : (details) => _showMenuAt(details.globalPosition),
        child: child,
      );

  /// One toolbar button; all of them share size and spacing.
  Widget _toolButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    Key? key,
    bool highlighted = false,
  }) => SizedBox.square(
    dimension: _toolExtent,
    child: IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      iconSize: 20,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: highlighted
            ? Theme.of(context).colorScheme.primary.withValues(alpha: .18)
            : null,
      ),
      icon: Icon(icon),
    ),
  );

  /// Up is also a drop target for the parent folder: entries dragged inside
  /// the app and files dragged in from outside it.
  Widget _upButton(bool disabled) {
    final atRoot = model.path == '/';
    final parent = _parentPath;
    final button = _toolButton(
      key: const ValueKey('remote_file_up'),
      tooltip: context.l10n.parentFolder,
      icon: Icons.arrow_upward,
      onPressed: disabled || atRoot ? null : _goUp,
      highlighted: _upDragTarget || _upFileDropTarget,
    );
    return FileDropRegion(
      enabled: !model.isClosed && !atRoot,
      maxFiles: fileManagerMaxDroppedFiles,
      highlight: false,
      onDragHover: (global) {
        final over = global != null;
        if (mounted && over != _upFileDropTarget) {
          setState(() => _upFileDropTarget = over);
        }
      },
      onDropAt: _upDropAt,
      onDrop: _upDropAt(Offset.zero),
      child: DragTarget<_RemoteEntryDrag>(
        onWillAcceptWithDetails: (details) {
          final ok =
              !disabled && !atRoot && _acceptsEntryAt(details.data, parent);
          if (ok && !_upDragTarget) setState(() => _upDragTarget = true);
          return ok;
        },
        onLeave: (_) {
          if (_upDragTarget) setState(() => _upDragTarget = false);
        },
        onAcceptWithDetails: (details) {
          setState(() => _upDragTarget = false);
          _dropEntryAt(details.data, parent);
        },
        builder: (context, _, _) => button,
      ),
    );
  }

  Widget _actionsMenu(bool disabled) => SizedBox.square(
    dimension: _toolExtent,
    child: PopupMenuButton<String>(
      popUpAnimationStyle: AppMotion.menuStyle(context),
      enabled: !disabled,
      tooltip: context.l10n.fileActions,
      icon: Icon(appMoreIcon(context)),
      iconSize: 20,
      style: IconButton.styleFrom(
        minimumSize: Size.square(_toolExtent),
        maximumSize: Size.square(_toolExtent),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      padding: EdgeInsets.zero,
      onSelected: (action) => switch (action) {
        'upload' => _perform(_FileAction.upload),
        'download' => _perform(_FileAction.download),
        'paste' => _perform(_FileAction.paste),
        _ => _perform(_FileAction.mkdir),
      },
      itemBuilder: (_) => [
        appMenuItem(
          context,
          value: 'upload',
          enabled: !model.busy,
          child: Text(context.l10n.uploadFile),
        ),
        if (model.protocol == SshTransferProtocol.scp)
          appMenuItem(
            context,
            value: 'download',
            enabled: !model.busy,
            child: Text(context.l10n.scpDownload),
          ),
        appMenuItem(
          context,
          value: 'mkdir',
          child: Text(context.l10n.newFolder),
        ),
        if (model.clipboard != null)
          appMenuItem(
            context,
            value: 'paste',
            enabled: model.canPasteInto(model.path),
            child: Text(context.l10n.fileManagerPaste),
          ),
      ],
    ),
  );

  /// Up · path (fills the row) · [search field] · search · refresh · ⋯.
  /// The outer buttons line up with the listing's icon and ⋯ columns. An
  /// open search field takes a fixed width beside the path on wide panes
  /// and the path's place on narrow ones.
  Widget _toolbar(bool disabled) => LayoutBuilder(
    builder: (context, constraints) {
      final narrow = constraints.maxWidth < 560;
      const gap = SizedBox(width: _toolGap);
      return Padding(
        // Up's icon centre meets the row icons' (12 + 18 / 2); ⋯ meets the
        // rows' ⋯ column (4 + 32 / 2 from the right).
        padding: const EdgeInsets.fromLTRB(3, 4, 2, 4),
        child: Row(
          children: [
            _upButton(disabled),
            gap,
            if (_searching && narrow)
              Expanded(child: _searchControl())
            else
              Expanded(child: _pathControl(disabled)),
            if (_searching && !narrow) ...[
              gap,
              SizedBox(width: 260, child: _searchControl()),
            ],
            if (!_searching) ...[
              gap,
              _toolButton(
                key: const ValueKey('remote_file_search'),
                tooltip: context.l10n.fileManagerSearch,
                icon: Icons.search,
                onPressed: model.isClosed ? null : _openSearch,
              ),
            ],
            gap,
            _toolButton(
              tooltip: context.l10n.refresh,
              icon: Icons.refresh,
              onPressed: disabled ? null : model.refresh,
            ),
            gap,
            _actionsMenu(disabled),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final disabled = model.loading || model.isClosed;
    // The drop callbacks close over the exact controller and folder shown in
    // this frame (and, per drop, the folder row under the pointer);
    // FileDropRegion resolves them when the drop arrives.
    final dropOwner = model;
    final dropDirectory = model.path;
    final entries = _visibleEntries;
    final Widget listing;
    if (model.entries.isEmpty && !model.loading && model.error == null) {
      listing = _background(
        disabled: disabled,
        child: Center(child: Text(context.l10n.thisFolderIsEmpty)),
      );
    } else if (model.entries.isEmpty && model.error != null) {
      // The message above says what happened; no column titles under it.
      listing = _background(disabled: disabled, child: const SizedBox.expand());
    } else if (entries.isEmpty && _query.isNotEmpty && !model.loading) {
      listing = _background(
        disabled: disabled,
        child: Center(
          child: Text(
            context.l10n.fileManagerNoMatches,
            key: const ValueKey('remote_file_no_matches'),
          ),
        ),
      );
    } else {
      listing = LayoutBuilder(
        builder: (context, constraints) {
          _compact = constraints.maxWidth < _compactWidth;
          _extent = _compact
              ? MediaQuery.textScalerOf(context).scale(_compactRowExtent)
              : AppDensity.of(context).isCompact
              ? _rowExtent
              : _touchExtent;
          return Column(
            children: [
              if (!_compact)
                _FileDetailsRow(
                  name: Text(context.l10n.name),
                  modified: context.l10n.modified,
                  size: context.l10n.size,
                  header: true,
                ),
              Expanded(
                child: _background(
                  disabled: disabled,
                  child: ListView.builder(
                    // A new folder starts at its top.
                    key: ValueKey((model, model.path)),
                    controller: _listScroll,
                    // Bottom room so the last row stays reachable for a
                    // background long-press/right-click.
                    padding: const EdgeInsets.only(bottom: 48),
                    itemExtent: _extent,
                    itemCount: entries.length,
                    itemBuilder: (context, index) =>
                        _row(entries[index], disabled),
                  ),
                ),
              ),
            ],
          );
        },
      );
    }
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyF, meta: mac, control: !mac):
            _openSearch,
      },
      child: Column(
        children: [
          _toolbar(disabled),
          if (model.loading) const LinearProgressIndicator(minHeight: 2),
          if (model.error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                model.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: FileDropRegion(
              enabled: !model.isClosed,
              maxFiles: fileManagerMaxDroppedFiles,
              // Over a folder row only that row is marked.
              highlight: _fileDropName == null,
              onDragHover: _fileDragHover,
              onDropAt: _listingDropAt,
              onDrop: (result) =>
                  _onDrop(result, dropOwner, dropDirectory, dropDirectory),
              child: DragTarget<_RemoteEntryDrag>(
                onWillAcceptWithDetails: (details) =>
                    !disabled && _acceptsEntryAt(details.data, model.path),
                onAcceptWithDetails: (details) =>
                    _dropEntryAt(details.data, dropDirectory),
                // An entry held over the listing tints it toward the accent
                // (under the rows; no outline).
                builder: (context, candidates, _) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: candidates.isEmpty
                        ? null
                        : context.palette.accent.withValues(alpha: .08),
                  ),
                  child: _listingShortcuts(listing, disabled),
                ),
              ),
            ),
          ),
          if (!model.isClosed)
            ExternalEditFooter(
              manager: model.externalEdits,
              onUpload: (item) => _uploadExternal(item),
            ),
          _FileManagerBar(
            model: model,
            onPaste: disabled ? null : () => _perform(_FileAction.paste),
          ),
        ],
      ),
    );
  }
}

/// Name prompt for rename/new folder; owns its text controller so the exit
/// animation never touches a disposed controller.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.action,
    required this.initial,
  });

  final String title, action, initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.lastIndexOf('.') > 0
          ? widget.initial.lastIndexOf('.')
          : widget.initial.length,
    );

  String get _value => _controller.text.trim();
  bool get _valid => isSafeSftpBasename(_value) && _value.length <= 255;

  void _submit() {
    if (_valid) Navigator.pop(context, _value);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('file_manager_name_input'),
      controller: _controller,
      autofocus: true,
      decoration: InputDecoration(
        labelText: context.l10n.name,
        errorMaxLines: 4,
        errorText: _value.isEmpty || _valid
            ? null
            : context.l10n.fileManagerInvalidName,
      ),
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: _valid ? _submit : null,
        child: Text(widget.action),
      ),
    ],
  );
}

/// Compact, persistent status surface inside the file tab: clipboard state
/// and the running copy/move/delete/upload job with its Cancel action.
class _FileManagerBar extends StatelessWidget {
  const _FileManagerBar({required this.model, required this.onPaste});

  final FileWorkspaceController model;
  final VoidCallback? onPaste;

  @override
  Widget build(BuildContext context) {
    final activity = model.activity;
    final clip = model.clipboard;
    if (activity == null && clip == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Material(
      key: const ValueKey('file_manager_bar'),
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (activity != null)
                ListenableBuilder(
                  listenable: activity,
                  builder: (context, _) => Row(
                    children: [
                      Icon(
                        switch (activity.kind) {
                          RemoteFileActivityKind.copy => Icons.content_copy,
                          RemoteFileActivityKind.move =>
                            Icons.drive_file_move_outline,
                          RemoteFileActivityKind.delete => Icons.delete_outline,
                          RemoteFileActivityKind.upload => Icons.upload,
                          RemoteFileActivityKind.download => Icons.download,
                        },
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              switch (activity.kind) {
                                RemoteFileActivityKind.copy =>
                                  l10n.fileManagerCopying(activity.name),
                                RemoteFileActivityKind.move =>
                                  l10n.fileManagerMoving(activity.name),
                                RemoteFileActivityKind.delete =>
                                  l10n.fileManagerDeleting(activity.name),
                                RemoteFileActivityKind.upload =>
                                  l10n.fileManagerUploading(
                                    activity.name,
                                    activity.index + 1,
                                    activity.count,
                                  ),
                                RemoteFileActivityKind.download =>
                                  l10n.fileManagerDownloading(activity.name),
                              },
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: activity.fraction,
                              minHeight: 3,
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('file_manager_cancel'),
                        onPressed: activity.canCancel ? activity.cancel : null,
                        child: Text(l10n.cancel),
                      ),
                    ],
                  ),
                ),
              if (clip != null)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final narrow = constraints.maxWidth < _compactWidth;
                    final paste = TextButton(
                      key: const ValueKey('file_manager_paste_here'),
                      onPressed:
                          onPaste != null && model.canPasteInto(model.path)
                          ? onPaste
                          : null,
                      child: Text(l10n.fileManagerPasteHere),
                    );
                    final row = Row(
                      children: [
                        Icon(
                          clip.mode == RemoteFileClipboardMode.cut
                              ? Icons.content_cut
                              : Icons.content_copy,
                          size: 18,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Tooltip(
                            message: clip.path,
                            child: Text(
                              clip.mode == RemoteFileClipboardMode.cut
                                  ? l10n.fileManagerClipboardCut(clip.name)
                                  : l10n.fileManagerClipboardCopied(clip.name),
                              maxLines: narrow ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        if (!narrow) paste,
                        IconButton(
                          tooltip: l10n.fileManagerClearClipboard,
                          visualDensity: AppDensity.of(context).isCompact
                              ? VisualDensity.compact
                              : null,
                          onPressed: model.clearClipboard,
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    );
                    if (!narrow) return row;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [row, paste],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _modifiedTime(int? seconds) {
  if (seconds == null || seconds.abs() > 8640000000000) return '—';
  final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

String _fileSize(int? bytes) {
  if (bytes == null || bytes < 0) return '—';
  if (bytes < 1024) return '$bytes B';
  var value = bytes.toDouble();
  var unit = 0;
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[unit]}';
}

class _FileDetailsRow extends StatelessWidget {
  const _FileDetailsRow({
    required this.name,
    required this.modified,
    required this.size,
    this.trailing,
    this.header = false,
    this.compact = false,
  });
  final Widget name;
  final String modified, size;
  final Widget? trailing;
  final bool header;

  /// Date and size on a second line instead of in columns.
  final bool compact;

  @override
  // Merged, so the rows keep the app's font and its CJK fallback.
  Widget build(BuildContext context) {
    final touch = !AppDensity.of(context).isCompact;
    return DefaultTextStyle.merge(
      style: TextStyle(
        fontSize: 12,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      child: compact ? _twoLines(touch) : _columns(touch),
    );
  }

  Widget _twoLines(bool touch) => Padding(
    padding: const EdgeInsets.only(left: 12),
    child: Row(
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              name,
              Padding(
                // Under the name, past its icon.
                padding: const EdgeInsets.only(left: 26, top: 2),
                // Without the dash of whichever is unknown.
                child: Text(
                  modified == '—'
                      ? size
                      : size == '—'
                      ? modified
                      : '$modified · $size',
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: touch ? _touchExtent : 40, child: trailing),
      ],
    ),
  );

  Widget _columns(bool touch) => SizedBox(
    height: header
        ? 30
        : touch
        ? _touchExtent
        : _rowExtent,
    child: Padding(
      padding: const EdgeInsets.only(left: 12, right: 4),
      child: Row(
        children: [
          Expanded(child: name),
          const SizedBox(width: 12),
          SizedBox(width: 124, child: Text(modified)),
          const SizedBox(width: 8),
          SizedBox(
            width: 66,
            child: Text(size, textAlign: TextAlign.right),
          ),
          SizedBox(width: touch ? _touchExtent : 32, child: trailing),
        ],
      ),
    ),
  );
}
