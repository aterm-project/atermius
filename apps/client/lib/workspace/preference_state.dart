import '../domain/vault_preference.dart';
import '../domain/window_combination.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';

enum WorkspacePreferenceSaveOutcome {
  savedToActiveVault,
  queuedInOriginalVault,
}

/// Only these workspace-wide records have a duplicate-repair workflow.
/// The order also determines which conflict gets explained first.
enum WorkspaceSetting {
  section(VaultPreferenceRecord.defaultSectionKey),
  fontSize(VaultPreferenceRecord.terminalFontSizeKey),
  theme(VaultPreferenceRecord.terminalThemeKey),
  shortcuts(VaultPreferenceRecord.terminalShortcutsKey);

  const WorkspaceSetting(this.key);
  final String key;

  bool matches(VaultPreferenceRecord item) =>
      item.scope == VaultPreferenceRecord.workspaceScope &&
      item.platformFamily == VaultPreferenceRecord.allPlatforms &&
      item.key == key;

  bool matchesMarker(PendingDefaultPreferenceRepair marker) =>
      marker.scope == VaultPreferenceRecord.workspaceScope &&
      marker.platformFamily == VaultPreferenceRecord.allPlatforms &&
      marker.key == key;

  String get conflictMessage => switch (this) {
    section => currentL10n.theDefaultWorkspacePreferenceInThis,
    fontSize => currentL10n.theTerminalFontSizePreferenceIn,
    theme => currentL10n.theTerminalColorPreferenceInThis,
    shortcuts => currentL10n.theTerminalShortcutPreferenceInThis,
  };

  String get label => switch (this) {
    section => currentL10n.defaultWorkspace,
    fontSize => currentL10n.terminalFontSize,
    theme => currentL10n.terminalColors,
    shortcuts => currentL10n.terminalShortcuts,
  };
}

class PreferenceConflict {
  List<VaultPreferenceRecord> candidates = const [];
  final _observedIds = <String>{};
  bool repairRequired = false;
  bool repairBusy = false;
  bool verificationBlocked = false;
  bool _conflictingMarkers = false;
  String? retainedRecordId;
  int? _observedRevision;

  void requireRepair(int revision) {
    _observedRevision ??= revision;
    repairRequired = true;
  }

  /// A singleton alone is not proof that a local delete reached the server.
  /// Only previously observed candidates or the user's explicit choice count.
  bool observe({
    required List<VaultPreferenceRecord> records,
    required List<PendingDefaultPreferenceRepair> markers,
    required int revision,
    required bool scanFailed,
  }) {
    candidates = List.unmodifiable(records);
    if (records.length > 1) {
      requireRepair(revision);
      _observedIds.addAll(records.map((item) => item.id));
    }
    if (markers.isNotEmpty) {
      requireRepair(revision);
      final ids = markers.map((m) => m.retainedRecordId).toSet();
      retainedRecordId = ids.length == 1 ? ids.single : null;
      if (ids.length > 1) _conflictingMarkers = true;
    }
    if (scanFailed && repairRequired) _observedIds.clear();
    verificationBlocked = _conflictingMarkers || (scanFailed && repairRequired);
    return repairRequired &&
        !repairBusy &&
        !verificationBlocked &&
        markers.isEmpty &&
        records.length == 1 &&
        (_observedRevision == null || revision > _observedRevision!) &&
        (_observedIds.contains(records.single.id) ||
            retainedRecordId == records.single.id);
  }
}

/// Preferences and repair evidence belong to a single selected Vault.
/// A regular record reload preserves outstanding repair evidence.
class WorkspacePreferences {
  final records = <VaultPreferenceRecord>[];
  final _conflicts = <WorkspaceSetting, PreferenceConflict>{};
  bool _scanFailed = false;
  String? _unsupported;
  String? error;
  bool get hasUnsupportedRecords => _unsupported != null;
  bool get scanFailed => _scanFailed;
  bool get repairing => _conflicts.values.any((item) => item.repairBusy);

  PreferenceConflict conflict(WorkspaceSetting setting) =>
      _conflicts.putIfAbsent(setting, PreferenceConflict.new);

  List<VaultPreferenceRecord> matching(WorkspaceSetting setting) =>
      records.where(setting.matches).toList(growable: false);

  VaultPreferenceRecord? single(WorkspaceSetting setting) {
    final candidates = matching(setting);
    return candidates.length == 1 ? candidates.single : null;
  }

  VaultPreferenceRecord? _usable(WorkspaceSetting setting) =>
      _scanFailed || conflict(setting).repairRequired ? null : single(setting);

  int get fontSize =>
      _usable(WorkspaceSetting.fontSize)?.terminalFontSizeValue ??
      VaultPreferenceRecord.defaultTerminalFontSize;

  VaultTerminalThemeChoice get theme =>
      _usable(WorkspaceSetting.theme)?.terminalThemeValue ??
      VaultPreferenceRecord.defaultTerminalTheme;

  TerminalShortcutBindings get shortcuts =>
      _usable(WorkspaceSetting.shortcuts)?.terminalShortcutBindings ??
      VaultPreferenceRecord.defaultTerminalShortcuts;

  String? get initialSection => _usable(WorkspaceSetting.section)?.value;

  VaultPreferenceRecord? get windowRecord {
    final windows = records.where(
      (item) =>
          item.key == VaultPreferenceRecord.windowCombinationsKey &&
          item.scope == VaultPreferenceRecord.workspaceScope &&
          item.platformFamily == VaultPreferenceRecord.allPlatforms,
    );
    if (windows.length > 1) throw StateError(currentL10n.theWindowSetHasASync);
    return windows.firstOrNull;
  }

  List<WindowCombination> get windows {
    final record = windowRecord;
    return record == null ? [] : WindowCombination.decode(record.value);
  }

  void reset() {
    _conflicts.clear();
    records.clear();
    _scanFailed = false;
    _unsupported = null;
    error = null;
  }

  void refreshError() {
    error =
        _unsupported ??
        (_scanFailed
            ? currentL10n.thePreferenceRepairStateCantBe
            : WorkspaceSetting.values
                  .where((s) => _conflicts[s]?.repairRequired == true)
                  .firstOrNull
                  ?.conflictMessage);
  }

  void resolved(WorkspaceSetting setting) {
    _conflicts.remove(setting);
    refreshError();
  }

  Future<void> reconcile({
    required List<PendingDefaultPreferenceRepair> markers,
    required bool scanFailed,
    required String? unsupported,
    required int serverRevision,
    required bool Function() isCurrent,
    required bool Function() isIdle,
    required Future<int> Function() countPending,
  }) async {
    _unsupported = unsupported;
    _scanFailed = scanFailed;
    final eligible = <WorkspaceSetting, PreferenceConflict>{};
    for (final setting in WorkspaceSetting.values) {
      final state = conflict(setting);
      if (state.observe(
        records: matching(setting),
        markers: markers.where(setting.matchesMarker).toList(growable: false),
        revision: serverRevision,
        scanFailed: scanFailed,
      )) {
        eligible[setting] = state;
      }
    }
    refreshError();
    if (eligible.isEmpty || unsupported != null || scanFailed || !isIdle()) {
      return;
    }
    final pending = await countPending();
    if (!isCurrent() || !isIdle() || pending != 0) return;
    for (final entry in eligible.entries) {
      if (!entry.value.repairBusy &&
          identical(entry.value, _conflicts[entry.key])) {
        _conflicts.remove(entry.key);
      }
    }
    refreshError();
  }
}
