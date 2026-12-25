import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../storage/tab_duplicate_store.dart';
import 'app_theme.dart';

/// Device-local "Duplicate tab" behaviour, shared by the cloud workspace and
/// the local profile.
///
/// Off by default: Duplicate tab adds the copy to the tab bar and leaves the
/// selected tab (or page) as it is. On: the copy is selected, as before.
class TabDuplicateController extends ChangeNotifier {
  TabDuplicateController({bool switchToCopy = false})
    : _switchToCopy = switchToCopy; // ignore: prefer_initializing_formals

  static TabDuplicateController? _instance;

  /// Process-wide controller read by both workspace shells.
  static TabDuplicateController get instance =>
      _instance ??= TabDuplicateController();

  @visibleForTesting
  static set debugInstance(TabDuplicateController? controller) =>
      _instance = controller;

  TabDuplicateStore? _store;
  bool _switchToCopy;
  int _selectionRevision = 0;
  bool _writeFailed = false;
  int _writeRevision = 0;
  Future<void>? _writeChain;
  bool _disposed = false;

  /// Whether Duplicate tab selects the copy.
  bool get switchToCopy => _switchToCopy;

  /// Whether persisting the latest choice failed; it still applies now.
  bool get writeFailed => _writeFailed;

  /// Reads the stored choice; anything unreadable keeps the default (off).
  /// Never throws.
  Future<void> load(TabDuplicateStore store) async {
    _store = store;
    final revision = _selectionRevision;
    String? stored;
    try {
      stored = await store.read().timeout(const Duration(seconds: 2));
    } on Object {
      stored = null;
    }
    // A choice made while the read was in flight wins over the stored value.
    if (_disposed || revision != _selectionRevision) return;
    final next = stored?.trim() == '1';
    if (next != _switchToCopy) {
      _switchToCopy = next;
      notifyListeners();
    }
  }

  /// Applies [value] at once and persists it; writes are serialized so the
  /// last choice wins on disk.
  Future<void> setSwitchToCopy(bool value) {
    _selectionRevision++;
    if (_switchToCopy != value) {
      _switchToCopy = value;
      notifyListeners();
    }
    final store = _store;
    if (store == null) return Future<void>.value();
    final revision = ++_writeRevision;
    final previous = _writeChain ?? Future<void>.value();
    final next = previous.then((_) async {
      if (revision != _writeRevision || _disposed) return;
      var failed = false;
      try {
        await store.write(value ? '1' : '0');
      } on Object {
        failed = true;
      }
      if (revision != _writeRevision || _disposed) return;
      if (failed != _writeFailed) {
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

/// "Tabs" settings card: whether Duplicate tab switches to the copy.
class TabDuplicateSetting extends StatelessWidget {
  const TabDuplicateSetting({this.controller, super.key});

  /// Defaults to [TabDuplicateController.instance].
  final TabDuplicateController? controller;

  @override
  Widget build(BuildContext context) {
    final duplicate = controller ?? TabDuplicateController.instance;
    return ListenableBuilder(
      listenable: duplicate,
      builder: (context, _) {
        final l10n = context.l10n;
        return Column(
          key: const ValueKey('tab_duplicate_setting'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.tabSettingsTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            appSwitchListTile(
              context,
              key: const ValueKey('tab_duplicate_switch_to_copy'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tabDuplicateSwitchToCopy),
              value: duplicate.switchToCopy,
              onChanged: (value) => unawaited(duplicate.setSwitchToCopy(value)),
            ),
            if (duplicate.writeFailed)
              Semantics(
                liveRegion: true,
                child: Text(
                  l10n.syncSettingsPreferenceSaveFailed,
                  key: const ValueKey('tab_duplicate_save_failed'),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: context.palette.orange,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
