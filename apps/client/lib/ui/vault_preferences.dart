import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'workspace_details.dart';
import 'workspace_widgets.dart';

const _vaultWorkspaceSectionKeys = <String>[
  'hosts',
  'credentials',
  'groups',
  'snippets',
];

String _vaultWorkspaceSectionLabel(AppLocalizations l10n, String section) =>
    switch (section) {
      'hosts' => l10n.hosts,
      'credentials' => l10n.credentials,
      'groups' => l10n.groups,
      'snippets' => l10n.snippets,
      _ => section,
    };

class VaultSyncedPreferencesPanel extends StatefulWidget {
  const VaultSyncedPreferencesPanel({super.key, required this.app});

  final AppController app;

  @override
  State<VaultSyncedPreferencesPanel> createState() =>
      _VaultSyncedPreferencesPanelState();
}

class _VaultSyncedPreferencesPanelState
    extends State<VaultSyncedPreferencesPanel> {
  static String get _repairRetryMessage =>
      currentL10n.repairIsNotConfirmedYetSync;
  static String get _repairRecoveredMessage =>
      currentL10n.theDefaultPreferenceWasConfirmedAfter;

  late String _selectedSection;
  late String _lastPersistedSection;
  late String _lastVaultId;
  late int _lastVaultSelectionGeneration;
  String? _selectedRepairRecordId;
  late String _lastRepairCandidateFingerprint;
  bool _saving = false;
  bool _repairing = false;
  bool _repairOutcomeMessage = false;
  String? _message;
  bool _saveSucceeded = false;

  AppController get app => widget.app;

  String _validSection(String section) =>
      _vaultWorkspaceSectionKeys.contains(section) ? section : 'hosts';

  String _repairCandidateFingerprint() => app.defaultSectionConflictCandidates
      .map(
        (candidate) =>
            '${candidate.id}:${candidate.value}:${candidate.revisionId ?? ''}',
      )
      .toList(growable: false)
      .join('|');

  bool get _isDirty =>
      _selectedSection != _validSection(app.defaultWorkspaceSection);

  bool get _hasVerifiedSingletonRecovery =>
      !app.hasDefaultSectionPreferenceConflict &&
      app.preferenceError == null &&
      app.preferences
              .where((candidate) => candidate.isDefaultWorkspaceSection)
              .length ==
          1;

  @override
  void initState() {
    super.initState();
    _selectedSection = _validSection(app.defaultWorkspaceSection);
    _lastPersistedSection = _selectedSection;
    _lastVaultId = app.currentVaultId;
    _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
    _lastRepairCandidateFingerprint = _repairCandidateFingerprint();
    _selectedRepairRecordId = app.defaultSectionConflictRetainedRecordId;
  }

  @override
  void didUpdateWidget(covariant VaultSyncedPreferencesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final persistedSection = _validSection(app.defaultWorkspaceSection);
    if (app.currentVaultId != _lastVaultId ||
        app.vaultSelectionGeneration != _lastVaultSelectionGeneration) {
      _selectedSection = persistedSection;
      _lastPersistedSection = persistedSection;
      _lastVaultId = app.currentVaultId;
      _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
      _lastRepairCandidateFingerprint = _repairCandidateFingerprint();
      _selectedRepairRecordId = app.defaultSectionConflictRetainedRecordId;
      return;
    }
    final candidateFingerprint = _repairCandidateFingerprint();
    if (candidateFingerprint != _lastRepairCandidateFingerprint) {
      _lastRepairCandidateFingerprint = candidateFingerprint;
      _selectedRepairRecordId = app.defaultSectionConflictRetainedRecordId;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }
    if (_repairOutcomeMessage &&
        !_saveSucceeded &&
        _message == _repairRetryMessage &&
        _hasVerifiedSingletonRecovery) {
      // A later full sync can safely clear the conflict latch after an
      // earlier repair call reported a transient failure. Reflect that
      // verified singleton recovery in the UI, without claiming which record
      // won unless the repair call itself confirmed the selected record.
      _message = _repairRecoveredMessage;
      _saveSucceeded = true;
    }
    if (_saving) return;
    if (persistedSection != _lastPersistedSection &&
        (_selectedSection == _lastPersistedSection ||
            _selectedSection == persistedSection)) {
      _selectedSection = persistedSection;
      _lastPersistedSection = persistedSection;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }
  }

  Future<void> _save() async {
    if (_saving ||
        !_isDirty ||
        app.activeVault?.canWrite != true ||
        app.preferenceError != null) {
      return;
    }
    final section = _selectedSection;
    final startingVaultId = app.currentVaultId;
    final startingVaultName = app.currentVaultName;
    final startingVaultGeneration = app.vaultSelectionGeneration;
    setState(() {
      _saving = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });

    try {
      final outcome = await app.saveWorkspaceDefaultSection(section);
      if (!mounted) return;
      final sameVaultContext =
          app.currentVaultId == startingVaultId &&
          app.vaultSelectionGeneration == startingVaultGeneration;
      if (!sameVaultContext ||
          outcome != WorkspacePreferenceSaveOutcome.savedToActiveVault) {
        setState(() {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            final currentSection = _validSection(app.defaultWorkspaceSection);
            _selectedSection = currentSection;
            _lastPersistedSection = currentSection;
          }
          _message = context.l10n.vaultChangedWhileSavingTheEncrypted(
            startingVaultName,
          );
          _saveSucceeded = false;
        });
        return;
      }
      setState(() {
        _lastPersistedSection = section;
        _message = context.l10n.savedAsItemThisPreferenceIs(
          _vaultWorkspaceSectionLabel(context.l10n, section),
        );
        _saveSucceeded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        final sameVaultContext =
            app.currentVaultId == startingVaultId &&
            app.vaultSelectionGeneration == startingVaultGeneration;
        if (!sameVaultContext) {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            final currentSection = _validSection(app.defaultWorkspaceSection);
            _selectedSection = currentSection;
            _lastPersistedSection = currentSection;
          }
          _message = context.l10n.vaultChangedWhileSavingCheckThe(
            startingVaultName,
          );
          _saveSucceeded = false;
          return;
        }
        final committed = _validSection(app.defaultWorkspaceSection) == section;
        if (committed) _lastPersistedSection = section;
        _message = committed
            ? context.l10n.savedAsItemThisPreferenceIs(
                _vaultWorkspaceSectionLabel(context.l10n, section),
              )
            : context.l10n.couldNotSaveThisPreferenceCheck;
        _saveSucceeded = committed;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _repairConflict(String recordId) async {
    if (_repairing ||
        app.activeVault?.canWrite != true ||
        !app.defaultSectionConflictCandidates.any(
          (candidate) => candidate.id == recordId,
        )) {
      return;
    }
    final startingVaultId = app.currentVaultId;
    final startingVaultGeneration = app.vaultSelectionGeneration;
    setState(() {
      _repairing = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });
    try {
      await app.repairDefaultWorkspaceSectionConflict(
        retainedRecordId: recordId,
      );
      if (!mounted) return;
      if (app.currentVaultId != startingVaultId ||
          app.vaultSelectionGeneration != startingVaultGeneration) {
        return;
      }
      setState(() {
        _message = context.l10n.theSelectedDefaultPreferenceWasConfirmed;
        _saveSucceeded = true;
        _repairOutcomeMessage = true;
      });
    } catch (_) {
      if (!mounted) return;
      if (app.currentVaultId != startingVaultId ||
          app.vaultSelectionGeneration != startingVaultGeneration) {
        return;
      }
      final verifiedSingletonRecovery = _hasVerifiedSingletonRecovery;
      setState(() {
        _message = verifiedSingletonRecovery
            ? _repairRecoveredMessage
            : _repairRetryMessage;
        _saveSucceeded = verifiedSingletonRecovery;
        _repairOutcomeMessage = true;
      });
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final vault = app.activeVault;
    final canWrite = vault?.canWrite == true && vault?.status == 'active';
    final preferenceError = app.preferenceError;
    final canEdit = canWrite && preferenceError == null;
    final value = _validSection(app.defaultWorkspaceSection);
    final repairCandidates = app.defaultSectionConflictCandidates;
    final selectedRepairCandidate = repairCandidates
        .where((candidate) => candidate.id == _selectedRepairRecordId)
        .firstOrNull;
    final retainedRepairId = app.defaultSectionConflictRetainedRecordId;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.vaultSyncedPreferences,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            DetailLine(
              label: context.l10n.currentVault2,
              value: app.currentVaultName,
              mono: false,
            ),
            const SizedBox(height: 8),
            if (app.hasDefaultSectionPreferenceConflict) ...[
              Container(
                key: const ValueKey('vault_preference_conflict_repair'),
                decoration: BoxDecoration(
                  color: context.palette.tinted(
                    context.palette.orange,
                    base: workspaceBlockFill(context),
                  ),
                  borderRadius: BorderRadius.circular(
                    AppDensity.of(context).radiusMd,
                  ),
                ),
                padding: const EdgeInsets.all(12),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.chooseTheDefaultPreferenceRecordTo,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        context.l10n.compareEachValueAndRecordId,
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 12,
                        ),
                      ),
                      if (retainedRepairId != null) ...[
                        const SizedBox(height: 5),
                        Text(
                          context.l10n
                              .aPreviousRepairAlreadySelectedRetainedrepairid(
                                retainedRepairId,
                              ),
                          style: TextStyle(
                            color: context.palette.orange,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      RadioGroup<String>(
                        groupValue: _selectedRepairRecordId,
                        onChanged: (recordId) {
                          if (recordId == null) return;
                          setState(() {
                            _selectedRepairRecordId = recordId;
                            _message = null;
                            _saveSucceeded = false;
                            _repairOutcomeMessage = false;
                          });
                        },
                        child: Column(
                          children: [
                            for (final candidate in repairCandidates)
                              Builder(
                                builder: (context) {
                                  final sectionLabel =
                                      _vaultWorkspaceSectionLabel(
                                        context.l10n,
                                        candidate.value,
                                      );
                                  final revisionLabel =
                                      candidate.revisionId ??
                                      context.l10n.unverified;
                                  return RadioListTile<String>(
                                    key: ValueKey(
                                      'preference-repair-${candidate.id}',
                                    ),
                                    contentPadding: EdgeInsets.zero,
                                    value: candidate.id,
                                    enabled:
                                        canWrite &&
                                        !_repairing &&
                                        (retainedRepairId == null ||
                                            retainedRepairId == candidate.id),
                                    title: Semantics(
                                      label: context.l10n
                                          .defaultSectionSectionlabelRecordIdId(
                                            sectionLabel,
                                            candidate.id,
                                            revisionLabel,
                                          ),
                                      excludeSemantics: true,
                                      child: Text(sectionLabel),
                                    ),
                                    subtitle: ExcludeSemantics(
                                      child: Text(
                                        context.l10n
                                            .recordIdIdRevisionRevisionlabel(
                                              candidate.id,
                                              revisionLabel,
                                            ),
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                      if (repairCandidates.isEmpty)
                        Text(
                          context.l10n.noVerifiedCandidateIsAvailableRetry3,
                          style: TextStyle(
                            color: context.palette.orange,
                            fontSize: 12,
                          ),
                        ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        key: const ValueKey('repair_vault_preference_conflict'),
                        onPressed:
                            canWrite &&
                                !_repairing &&
                                selectedRepairCandidate != null
                            ? () => _repairConflict(selectedRepairCandidate.id)
                            : null,
                        icon: _repairing || app.defaultSectionConflictRepairBusy
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check_circle_outline),
                        label: Text(
                          retainedRepairId == null
                              ? context
                                    .l10n
                                    .keepSelectedRecordAndRemoveDuplicates
                              : context.l10n.retryAndVerifyRepair,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            KeyedSubtree(
              key: const ValueKey('vault_default_workspace_section'),
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                label: context.l10n.defaultWorkspaceSection,
                value: _vaultWorkspaceSectionLabel(
                  context.l10n,
                  _selectedSection,
                ),
                child: DropdownButtonFormField<String>(
                  borderRadius: dropdownRadius(context),
                  key: ValueKey('vault-section-$_selectedSection'),
                  isExpanded: true,
                  initialValue: _selectedSection,
                  decoration: InputDecoration(
                    labelText: context.l10n.defaultWorkspaceSection,
                  ),
                  items: _vaultWorkspaceSectionKeys
                      .map(
                        (key) => DropdownMenuItem<String>(
                          value: key,
                          child: Text(
                            _vaultWorkspaceSectionLabel(context.l10n, key),
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: canEdit && !_saving
                      ? (section) {
                          if (section == null) return;
                          setState(() {
                            _selectedSection = section;
                            _message = null;
                            _saveSucceeded = false;
                            _repairOutcomeMessage = false;
                          });
                        }
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: canEdit && !_saving && _selectedSection != value
                  ? _save
                  : null,
              icon: _saving
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_sync_outlined),
              label: Text(context.l10n.saveSyncedPreference),
            ),
            if (preferenceError case final error?) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  key: const ValueKey('vault_preference_error'),
                  style: TextStyle(color: context.palette.orange, fontSize: 12),
                ),
              ),
            ] else if (!canWrite) ...[
              const SizedBox(height: 8),
              Text(
                vault == null
                    ? context.l10n.openAVaultToReadOr
                    : context.l10n.thisVaultIsReadOnlyYou,
                style: TextStyle(color: context.palette.orange, fontSize: 12),
              ),
            ],
            if (_message case final message?) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  key: const ValueKey('vault_synced_preference_status'),
                  style: TextStyle(
                    color: _saveSucceeded
                        ? context.palette.teal
                        : context.palette.orange,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
