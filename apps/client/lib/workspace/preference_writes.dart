import '../domain/vault_preference.dart';
import '../domain/window_combination.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';
import 'preference_state.dart';
import 'preference_writes_scope.dart';

/// A prepared encrypted-record write. Updating a record with an unknown
/// revision is still an update. Each plan pins its writer and the rule for
/// deciding whether it can publish the result into the visible projection.
class PreferenceWrite {
  PreferenceWrite({
    required this._repository,
    required this.isCurrent,
    required this.recordId,
    required this.plaintext,
    required bool replacing,
    required String? previousRevision,
    required Map<String, String> revisions,
    required this._publish,
  }) : operation = replacing ? 'update' : 'create',
       baseRevisionId = replacing
           ? revisions[recordId] ?? previousRevision
           : null,
       _revisions = revisions;

  final SyncRepository _repository;
  final bool Function(PreferenceSelection) isCurrent;
  final String recordId;
  final Map<String, Object?> plaintext;
  final String operation;
  final String? baseRevisionId;
  final Map<String, String> _revisions;
  final void Function(String) _publish;

  Future<Map<String, Object?>> enqueue() => _repository.saveRecord(
    recordId: recordId,
    plaintext: plaintext,
    baseRevisionId: baseRevisionId,
    operation: operation,
  );

  bool applyIfCurrent(PreferenceSelection next, Map<String, Object?> envelope) {
    if (!isCurrent(next)) return false;
    final header = envelope['header'] as Map<String, Object?>;
    final revision = header['revision_id'] as String;
    _revisions[recordId] = revision;
    _publish(revision);
    return true;
  }
}

/// Keep each typed value together with its tuple and the messages used for it.
/// Constructing the record is deferred until the existing id is known.
class PreferenceChange {
  PreferenceChange._(
    this.setting,
    this._create, {
    required this.blocked,
    required this.saved,
  });

  final WorkspaceSetting setting;
  final VaultPreferenceRecord Function(String?) _create;
  final String blocked;
  final String saved;

  factory PreferenceChange.section(String section) => PreferenceChange._(
    WorkspaceSetting.section,
    (id) =>
        VaultPreferenceRecord.defaultWorkspaceSection(value: section, id: id),
    blocked: currentL10n.theDefaultWorkspacePreferenceNeedsAn,
    saved: currentL10n.defaultWorkspacePreferenceSavedEncryptedIt,
  );

  factory PreferenceChange.fontSize(int fontSize) => PreferenceChange._(
    WorkspaceSetting.fontSize,
    (id) => VaultPreferenceRecord.terminalFontSize(fontSize: fontSize, id: id),
    blocked: currentL10n.theTerminalFontSizePreferenceNeeds,
    saved: currentL10n.terminalFontSizePreferenceSavedEncrypted,
  );

  factory PreferenceChange.theme(VaultTerminalThemeChoice theme) =>
      PreferenceChange._(
        WorkspaceSetting.theme,
        (id) => VaultPreferenceRecord.terminalTheme(theme: theme, id: id),
        blocked: currentL10n.theTerminalColorPreferenceNeedsAn,
        saved: currentL10n.terminalColorPreferenceSavedEncryptedIt,
      );

  factory PreferenceChange.shortcuts(TerminalShortcutBindings bindings) =>
      PreferenceChange._(
        WorkspaceSetting.shortcuts,
        (id) =>
            VaultPreferenceRecord.terminalShortcuts(bindings: bindings, id: id),
        blocked: currentL10n.theTerminalShortcutPreferenceNeedsAn,
        saved: currentL10n.terminalShortcutPreferenceSavedEncryptedIt,
      );
}

/// Prepares a replacement against the current projection without mutating it
/// until the repository has committed the record to the encrypted outbox.
class PreferenceWrites {
  const PreferenceWrites(this.preferences, this.revisions);

  final WorkspacePreferences preferences;
  final Map<String, String> revisions;

  PreferenceWrite setting(
    PreferenceSelection selection,
    PreferenceChange change,
  ) {
    final setting = change.setting;
    if (preferences.conflict(setting).repairRequired ||
        preferences.error != null) {
      throw StateError(change.blocked);
    }
    if (!selection.writable) {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly);
    }
    final repository = selection.writeRepository;
    final existing = preferences.single(setting);
    return _prepare(
      repository,
      selection.current,
      existing,
      change._create(existing?.id),
      setting: setting,
    );
  }

  PreferenceWrite windows(
    PreferenceSelection selection,
    List<WindowCombination> values,
  ) {
    if (preferences.error != null) {
      throw StateError(currentL10n.resolveThePreferenceReadErrorFirst);
    }
    if (!selection.writable) {
      throw StateError(currentL10n.theCurrentVaultIsntWritable);
    }
    final existing = preferences.windowRecord;
    // Validate the stored layout before allowing a replacement.
    if (existing != null) WindowCombination.decode(existing.value);
    final record = VaultPreferenceRecord.windowCombinations(
      value: WindowCombination.encode(values),
      id: existing?.id,
    );
    return _prepare(
      selection.writeRepository,
      selection.sameOpenVault,
      existing,
      record,
    );
  }

  PreferenceWrite _prepare(
    SyncRepository repository,
    bool Function(PreferenceSelection) isCurrent,
    VaultPreferenceRecord? existing,
    VaultPreferenceRecord record, {
    WorkspaceSetting? setting,
  }) => PreferenceWrite(
    repository: repository,
    isCurrent: isCurrent,
    recordId: record.id,
    plaintext: record.toJson(),
    replacing: existing != null,
    previousRevision: existing?.revisionId,
    revisions: revisions,
    publish: (revision) {
      preferences.records
        ..removeWhere(setting?.matches ?? (item) => item.key == record.key)
        ..add(record.copyWith(revisionId: revision));
      if (setting != null) preferences.error = null;
    },
  );
}
