import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../platform/installed_memory.dart';
import '../storage/app_animations_store.dart';
import 'app_theme.dart';

/// Installed memory below which Windows and macOS start with the app's
/// animations off.
const appAnimationsMemoryThreshold = 16 * 1024 * 1024 * 1024;

/// Whether this platform has the Animations setting and its memory default.
bool get appAnimationsOffered =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS);

bool _detectLowMemory() {
  if (!appAnimationsOffered) return false;
  final bytes = readInstalledMemoryBytes();
  return bytes != null && bytes < appAnimationsMemoryThreshold;
}

/// Device-local choice of the app's animations.
///
/// Until the user chooses, animations are on, except on Windows and macOS
/// computers with less than [appAnimationsMemoryThreshold] of memory. A choice
/// is kept as it is, also when the memory changes. Off works like the
/// system's reduce-motion setting: every window shows the final state at once
/// (see AppMotion).
class AppAnimationsController extends ChangeNotifier {
  AppAnimationsController({bool? lowMemory}) : _lowMemory = lowMemory;

  static AppAnimationsController? _instance;

  /// Process-wide controller read by every window root.
  static AppAnimationsController get instance =>
      _instance ??= AppAnimationsController();

  @visibleForTesting
  static set debugInstance(AppAnimationsController? controller) =>
      _instance = controller;

  AppAnimationsStore? _store;
  bool? _lowMemory;
  bool? _choice;
  int _selectionRevision = 0;
  bool _writeFailed = false;
  int _writeRevision = 0;
  Future<void>? _writeChain;
  bool _disposed = false;

  /// Whether this computer starts with animations off. Read once.
  bool get lowMemory => _lowMemory ??= _detectLowMemory();

  /// Whether the app animates.
  bool get enabled => _choice ?? !lowMemory;

  /// Whether no choice was made: [enabled] is this computer's default.
  bool get automatic => _choice == null;

  /// Whether persisting the latest choice failed; it still applies now.
  bool get writeFailed => _writeFailed;

  /// Reads the stored choice; anything unreadable means no choice. Never
  /// throws.
  Future<void> load(AppAnimationsStore store) async {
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
    final next = switch (stored?.trim()) {
      '1' => true,
      '0' => false,
      _ => null,
    };
    if (next != _choice) {
      final was = enabled;
      _choice = next;
      if (enabled != was) notifyListeners();
    }
  }

  /// Applies [value] at once and keeps it as the user's choice; writes are
  /// serialized so the last choice wins on disk.
  Future<void> setEnabled(bool value) {
    _selectionRevision++;
    if (_choice != value) {
      _choice = value;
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

/// Turns the app's animations off below [child] while
/// [AppAnimationsController.enabled] is false, the way the system's
/// reduce-motion setting does. The tree is the same either way, so changing
/// the setting never rebuilds sessions or loses focus.
class AppAnimationsGate extends StatelessWidget {
  const AppAnimationsGate({required this.child, this.controller, super.key});

  final Widget child;

  /// Defaults to [AppAnimationsController.instance].
  final AppAnimationsController? controller;

  @override
  Widget build(BuildContext context) {
    final animations = controller ?? AppAnimationsController.instance;
    return ListenableBuilder(
      listenable: animations,
      builder: (context, child) {
        final data = MediaQuery.maybeOf(context);
        if (data == null) return child!;
        return MediaQuery(
          data: animations.enabled
              ? data
              : data.copyWith(disableAnimations: true),
          child: child!,
        );
      },
      child: child,
    );
  }
}

/// "Animations" setting of Windows and macOS. Applies at once.
class AppAnimationsSetting extends StatelessWidget {
  const AppAnimationsSetting({this.controller, super.key});

  /// Defaults to [AppAnimationsController.instance].
  final AppAnimationsController? controller;

  @override
  Widget build(BuildContext context) {
    final animations = controller ?? AppAnimationsController.instance;
    return ListenableBuilder(
      listenable: animations,
      builder: (context, _) {
        final l10n = context.l10n;
        return Column(
          key: const ValueKey('app_animations_setting'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              key: const ValueKey('app_animations_switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.appAnimationsTitle),
              subtitle: Text(
                animations.automatic && animations.lowMemory
                    ? l10n.appAnimationsLowMemory
                    : l10n.appAnimationsDescription,
              ),
              value: animations.enabled,
              onChanged: (value) => unawaited(animations.setEnabled(value)),
            ),
            if (animations.writeFailed)
              Semantics(
                liveRegion: true,
                child: Text(
                  l10n.syncSettingsPreferenceSaveFailed,
                  key: const ValueKey('app_animations_save_failed'),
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
